import Foundation
import Network
import Security
import UIKit

/// A Mac running StemDJ on the same Wi‑Fi (Bonjour `_stemdj._tcp`).
struct MacService: Identifiable, Equatable {
    var name: String
    var host: String
    var port: Int
    var id: String { name }
}

/// A song in the Mac's own library (GET /songs).
struct MacSong: Identifiable, Equatable {
    var id: String
    var title: String
    var status: String
    var progress: Double
    var duration: Double
    var bpm: Double?
    var lyrics: String
    var addedAt: Date
    var error: String?
    var done: Bool { status == "done" }
}

enum MacError: LocalizedError {
    case notPaired, server(String), http(Int), bad
    var errorDescription: String? {
        switch self {
        case .notPaired: return "還沒有配對 Mac（到「Mac」分頁配對）"
        case .server(let m): return m
        case .http(let c): return "Mac 回應 HTTP \(c)"
        case .bad: return "Mac 回應看不懂"
        }
    }
}

/// Talks to the Mac app's RemoteServer (same protocol as the Android app):
///   GET /info · POST /pair {code, device} -> {token, name}
///   POST /jobs?name= (audio) -> {id} · GET /jobs/<id> -> {status, progress, stems, lyrics}
///   GET /jobs/<id>/stems/<stem>.m4a (AAC; older Macs: /stems/<stem> WAV) · GET /jobs/<id>/lyrics (200 / 202 pending / 404)
@MainActor
final class MacClient: ObservableObject {
    @Published private(set) var found: [MacService] = []
    @Published private(set) var pairedName: String? = UserDefaults.standard.string(forKey: "macName")

    private var browser: NWBrowser?
    private var resolving: [String: NWConnection] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 60 * 60
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    // MARK: - pairing state (token in the Keychain)

    private var token: String? { Keychain.get("macToken") }

    func forget() {
        Keychain.set("macToken", nil)
        UserDefaults.standard.removeObject(forKey: "macName")
        UserDefaults.standard.removeObject(forKey: "macHost")
        UserDefaults.standard.removeObject(forKey: "macPort")
        pairedName = nil
    }

    /// The paired Mac's current address: from discovery, else the last one that worked.
    func pairedAddress() -> MacService? {
        guard let name = pairedName else { return nil }
        if let m = found.first(where: { $0.name == name }) { return m }
        guard let host = UserDefaults.standard.string(forKey: "macHost") else { return nil }
        return MacService(name: name, host: host, port: UserDefaults.standard.integer(forKey: "macPort"))
    }

    var pairedOnline: Bool { pairedName.map { n in found.contains { $0.name == n } } ?? false }

    // MARK: - discovery

    func startDiscovery() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_stemdj._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.browser = nil } }
        }
        b.start(queue: .main)
        browser = b
    }

    func stopDiscovery() {
        browser?.cancel()
        browser = nil
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var names = Set<String>()
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint else { continue }
            names.insert(name)
            if found.contains(where: { $0.name == name }) || resolving[name] != nil { continue }
            resolve(name: name, endpoint: r.endpoint)
        }
        found.removeAll { !names.contains($0.name) }
    }

    /// Bonjour name -> host:port, by opening a TCP connection and reading its remote end.
    private func resolve(name: String, endpoint: NWEndpoint) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: endpoint, using: params)
        resolving[name] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if case let .hostPort(host, port)? = c.currentPath?.remoteEndpoint {
                    var h = "\(host)"
                    if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }  // drop interface suffix
                    if h.contains(":") { h = "[\(h)]" }
                    let m = MacService(name: name, host: h, port: Int(port.rawValue))
                    Task { @MainActor in self?.add(m) }
                }
                c.cancel()
            case .failed, .cancelled:
                Task { @MainActor in self?.resolving[name] = nil }
            default: break
            }
        }
        c.start(queue: .main)
    }

    private func add(_ m: MacService) {
        found.removeAll { $0.name == m.name }
        found.append(m)
        if m.name == pairedName {
            UserDefaults.standard.set(m.host, forKey: "macHost")
            UserDefaults.standard.set(m.port, forKey: "macPort")
        }
    }

    // MARK: - calls

    /// Pairs with the 4-digit code shown on the Mac.
    func pair(_ mac: MacService, code: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "code": code.trimmingCharacters(in: .whitespaces),
            "device": "iPhone（\(UIDevice.current.name)）",
        ])
        let o = try await json(mac, "POST", "/pair", body: body, auth: false)
        guard let t = o["token"] as? String else { throw MacError.bad }
        Keychain.set("macToken", t)
        UserDefaults.standard.set(mac.name, forKey: "macName")
        UserDefaults.standard.set(mac.host, forKey: "macHost")
        UserDefaults.standard.set(mac.port, forKey: "macPort")
        pairedName = mac.name
    }

    /// Sends `file` to the Mac, waits for BS-RoFormer SW and downloads the six stems
    /// into `outDir`. Returns the job id (= song key) for the lyrics.
    func separate(file: URL, title: String, outDir: URL,
                  onJobId: @escaping @MainActor (String) -> Void = { _ in },
                  onStage: @escaping @MainActor (String, Double) -> Void) async throws -> String {
        guard let mac = pairedAddress() else { throw MacError.notPaired }
        onStage("上傳到 \(mac.name)", 0)
        var c = URLComponents(string: "http://\(mac.host):\(mac.port)/jobs")!
        c.queryItems = [URLQueryItem(name: "name", value: file.lastPathComponent)]
        var req = request(c.url!, "POST")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let progress = UploadProgress { p in Task { @MainActor in onStage("上傳到 \(mac.name)", p) } }
        let (data, resp) = try await session.upload(for: req, fromFile: file, delegate: progress)
        let up = try parse(data, resp)
        guard let id = up["id"] as? String else { throw MacError.bad }
        onJobId(id)

        var stems: [String] = []
        while true {
            let o = try await json(mac, "GET", "/jobs/\(id)")
            switch o["status"] as? String {
            case "done":
                stems = o["stems"] as? [String] ?? kStemNames
            case "failed":
                throw MacError.server("Mac 分軌失敗：" + (o["error"] as? String ?? ""))
            case "separating":
                onStage("Mac 分軌中", o["progress"] as? Double ?? 0)
            default:
                onStage("Mac 排隊中", 0)
            }
            if !stems.isEmpty { break }
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }

        try await downloadStems(mac, id: id, stems: stems, outDir: outDir, onStage: onStage)
        return id
    }

    /// The Mac's library: everything dragged into StemDJ for Mac (separated or not).
    func listSongs() async throws -> [MacSong] {
        guard let mac = pairedAddress() else { throw MacError.notPaired }
        let (d, resp) = try await session.data(for: request(URL(string: "http://\(mac.host):\(mac.port)/songs")!, "GET"))
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let a = try JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
            throw MacError.http((resp as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return a.compactMap { o in
            guard let id = o["id"] as? String else { return nil }
            return MacSong(id: id, title: o["title"] as? String ?? id, status: o["status"] as? String ?? "",
                           progress: o["progress"] as? Double ?? 0, duration: o["duration"] as? Double ?? 0,
                           bpm: o["bpm"] as? Double, lyrics: o["lyrics"] as? String ?? "",
                           addedAt: Date(timeIntervalSince1970: o["addedAt"] as? Double ?? 0), error: o["error"] as? String)
        }.sorted { $0.addedAt > $1.addedAt }
    }

    /// Downloads a song the Mac already separated (no upload).
    func download(id: String, outDir: URL, onStage: @escaping @MainActor (String, Double) -> Void) async throws {
        guard let mac = pairedAddress() else { throw MacError.notPaired }
        let o = try await json(mac, "GET", "/jobs/\(id)")
        guard o["status"] as? String == "done" else { throw MacError.server("Mac 還沒分完這首") }
        try await downloadStems(mac, id: id, stems: o["stems"] as? [String] ?? kStemNames, outDir: outDir, onStage: onStage)
    }

    /// Takes a job out of the Mac's queue, or stops it if it is separating.
    func cancelJob(id: String) async throws {
        guard let mac = pairedAddress() else { throw MacError.notPaired }
        _ = try await json(mac, "POST", "/jobs/\(id)/cancel", body: Data("{}".utf8))
    }

    func requestSeparate(id: String) async throws {
        guard let mac = pairedAddress() else { throw MacError.notPaired }
        _ = try await json(mac, "POST", "/songs/\(id)/separate", body: Data("{}".utf8))
    }

    private func downloadStems(_ mac: MacService, id: String, stems: [String], outDir: URL,
                               onStage: @escaping @MainActor (String, Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        // AAC (.m4a 256 kbps, a fifth of the WAV) when the Mac's StemDJ can make it; an older one: WAV.
        var ext = "m4a"
        for (i, name) in stems.enumerated() {
            onStage(i == 0 ? "下載分軌（Mac 轉 AAC）" : "下載分軌", Double(i) / Double(stems.count))
            var (tmp, r) = try await session.download(for: request(URL(string: "http://\(mac.host):\(mac.port)/jobs/\(id)/stems/\(name).\(ext)")!, "GET"))
            if i == 0, ext == "m4a", (r as? HTTPURLResponse)?.statusCode == 404 {
                ext = "wav"
                try? FileManager.default.removeItem(at: tmp)
                (tmp, r) = try await session.download(for: request(URL(string: "http://\(mac.host):\(mac.port)/jobs/\(id)/stems/\(name)")!, "GET"))
            }
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw MacError.server("下載 \(name) 失敗") }
            let dest = outDir.appendingPathComponent("\(name).\(ext)")
            for e in SongStore.stemExtensions { try? FileManager.default.removeItem(at: outDir.appendingPathComponent("\(name).\(e)")) }
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
        try? id.write(to: outDir.appendingPathComponent("mac_id"), atomically: true, encoding: .utf8)
        onStage("完成", 1)
    }

    enum LyricsResult { case ready(Data), pending, none, offline }

    func lyrics(_ id: String) async -> LyricsResult {
        guard let mac = pairedAddress(),
              let r = try? await session.data(for: request(URL(string: "http://\(mac.host):\(mac.port)/jobs/\(id)/lyrics")!, "GET")),
              let http = r.1 as? HTTPURLResponse else { return .offline }
        switch http.statusCode {
        case 200: return .ready(r.0)
        case 202: return .pending
        default: return .none
        }
    }

    // MARK: - HTTP

    private func request(_ url: URL, _ method: String, auth: Bool = true) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("close", forHTTPHeaderField: "Connection")  // the Mac serves one request per connection
        if auth, let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func json(_ mac: MacService, _ method: String, _ path: String, body: Data? = nil, auth: Bool = true) async throws -> [String: Any] {
        var r = request(URL(string: "http://\(mac.host):\(mac.port)\(path)")!, method, auth: auth)
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (d, resp) = try await session.data(for: r)
        return try parse(d, resp)
    }

    private func parse(_ d: Data, _ resp: URLResponse) throws -> [String: Any] {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        guard (200..<300).contains(code) else {
            if let m = o?["error"] as? String, !m.isEmpty { throw MacError.server(m) }
            throw MacError.http(code)
        }
        guard let o else { throw MacError.bad }
        return o
    }
}

/// Upload progress callback for URLSession.
private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    let onProgress: (Double) -> Void
    init(_ f: @escaping (Double) -> Void) { onProgress = f }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}

/// Tiny Keychain wrapper for the pairing token.
enum Keychain {
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value, let d = value.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = d
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
