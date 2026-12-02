import Foundation

/// SenseVoice-Small (sherpa-onnx's int8 export; our own fbank + CTC in
/// Engine/sensevoice.cpp, the same as the Android apps): what listens to the vocals
/// for the lyrics timing. Chinese / English / Japanese / Korean / Cantonese. In the
/// Mac's model comparisons it was the most accurate on average and several times
/// faster than Whisper, which it replaced here.
final class SenseVoice: @unchecked Sendable {
    /// model.int8.onnx + tokens.txt from sherpa-onnx's archive, as plain files in this
    /// repo's release (.github/workflows/sensevoice-model.yml): no .tar.bz2 on the phone.
    static let base = URL(string: "https://github.com/znikang/ai-stemdj-ios/releases/download/sensevoice-2024-07-17/")!
    static let downloadMB = 230

    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sensevoice", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var modelFile: URL { dir.appendingPathComponent("model.int8.onnx") }
    static var tokensFile: URL { dir.appendingPathComponent("tokens.txt") }

    static var ready: Bool {
        func size(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int) ?? 0 }
        return size(modelFile) > 100_000_000 && size(tokensFile) > 100_000
    }

    /// Frees the WhisperKit model this app used before (~630 MB).
    static func removeWhisper() {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: d.appendingPathComponent("whisper", isDirectory: true))
    }

    /// Both files, first use only. `progress` 0...1 over the model (the tokens are small).
    static func download(progress: @escaping (Double) -> Void) async throws {
        for (name, dest, weight) in [("tokens.txt", tokensFile, false), ("model.int8.onnx", modelFile, true)] {
            let tmp = try await Downloader().fetch(base.appendingPathComponent(name)) { p in if weight { progress(p) } }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
        guard ready else { throw LocalSeparator.SepError.message("SenseVoice 檔案不完整") }
    }

    private var handle: OpaquePointer?
    private let lock = NSLock()

    /// 16 kHz mono -> heard segments with timed words. Blocking: not on the main thread.
    /// `progress` 0...100 about once a second.
    func transcribe(_ audio: [Float], language: String?, progress: @escaping (Int) -> Void) throws -> [(text: String, words: [HeardWord])] {
        try lock.withLock {
            if handle == nil {
                let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount)))
                handle = sdj_sv_create(Self.modelFile.path, Self.tokensFile.path, threads)
                guard handle != nil else { throw LocalSeparator.SepError.message("SenseVoice 模型載入失敗") }
            }
        }
        // SenseVoice knows these; anything else: let it detect the language.
        let lang = language.flatMap { ["zh", "en", "ja", "ko", "yue"].contains($0) ? $0 : nil } ?? ""
        let running = Atomic(true)
        let ticker = Thread {
            var last = -1
            while running.value {
                let p = Int(sdj_sv_progress())
                if p != last, (0...100).contains(p) { last = p; progress(p) }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        ticker.start()
        defer { running.value = false }
        let json: String? = audio.withUnsafeBufferPointer { buf in
            guard let c = sdj_sv_transcribe(handle, buf.baseAddress, Int64(buf.count), lang) else { return nil }
            defer { sdj_sv_free_string(c) }
            return String(cString: c)
        }
        guard let json else { throw LocalSeparator.SepError.message("SenseVoice 聽寫失敗") }
        return Self.parse(json)
    }

    func cancel() { sdj_sv_cancel() }

    /// Frees the model (a few hundred MB).
    func release() {
        lock.withLock {
            if let h = handle { sdj_sv_free(h) }
            handle = nil
        }
    }

    /// The JSON -> segments: a token starting with a space starts a new Latin word,
    /// other Latin tokens join the previous one, each CJK character stays on its own.
    static func parse(_ json: String) -> [(text: String, words: [HeardWord])] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let special = try! NSRegularExpression(pattern: "<\\|[^|]*\\|>")
        func clean(_ s: String) -> String {
            special.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        func isCJK(_ c: Character?) -> Bool {
            guard let v = c?.unicodeScalars.first?.value else { return false }
            return (0x3040...0x30FF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) ||
                (0xF900...0xFAFF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0xFF66...0xFF9D).contains(v)
        }
        var out: [(text: String, words: [HeardWord])] = []
        for seg in arr {
            var words: [HeardWord] = []
            for w in seg["words"] as? [[String: Any]] ?? [] {
                let raw = clean(w["w"] as? String ?? "")
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                let s = w["s"] as? Double ?? 0, e = w["e"] as? Double ?? s
                if let prev = words.last, !raw.hasPrefix(" "), !isCJK(trimmed.first), !isCJK(prev.text.last) {
                    words[words.count - 1] = HeardWord(text: prev.text + trimmed, start: prev.start, end: e)
                } else {
                    words.append(HeardWord(text: trimmed, start: s, end: e))
                }
            }
            let text = clean(seg["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && !words.isEmpty { out.append((text, words)) }
        }
        return out
    }
}

/// A flag shared with the progress thread.
private final class Atomic<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

/// One file download with progress (URLSession's async download has none).
private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var cont: CheckedContinuation<URL, Error>?
    private var onProgress: ((Double) -> Void)?

    func fetch(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        onProgress = progress
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in
            cont = c
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is deleted when this returns: move it somewhere of ours first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            guard status == 200 else { throw LocalSeparator.SepError.message("下載 SenseVoice 失敗（HTTP \(status)）") }
            try FileManager.default.moveItem(at: location, to: keep)
            cont?.resume(returning: keep)
        } catch {
            cont?.resume(throwing: error)
        }
        cont = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont?.resume(throwing: error); cont = nil }
    }
}
