import AVFoundation
import Foundation
import os

/// Separation on the iPhone itself: htdemucs (4 stems: drums, bass, other,
/// vocals) through the same C++ code as the Android app, with ONNX Runtime's
/// Core ML provider on the Neural Engine / GPU. The model (split ONNX, from the
/// Android repo's "models" release) is downloaded on first use.
final class LocalSeparator: @unchecked Sendable {
    static let release = "https://github.com/znikang/ai-stemdj/releases/download/models/"
    static let manifestName = "htdemucs_parts.txt"

    let modelDir: URL
    private let cacheDir: URL
    private var sep: OpaquePointer?
    private let lock = NSLock()
    private(set) var report = ""

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        modelDir = support.appendingPathComponent("models/htdemucs", isDirectory: true)
        cacheDir = support.appendingPathComponent("models/cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    var manifestURL: URL { modelDir.appendingPathComponent(Self.manifestName) }

    /// Part files the manifest lists ("part <file>" lines).
    private func parts() -> [String] {
        guard let text = try? String(contentsOf: manifestURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let w = line.split(separator: " ")
            return w.count >= 2 && w[0] == "part" ? String(w[1]) : nil
        }
    }

    var modelReady: Bool {
        let p = parts()
        return !p.isEmpty && p.allSatisfy { FileManager.default.fileExists(atPath: modelDir.appendingPathComponent($0).path) }
    }

    /// Downloads the manifest and the parts that are missing.
    func downloadModel(progress: @escaping (Double) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: manifestURL.path) {
            try await fetch(Self.manifestName)
        }
        let p = parts()
        guard !p.isEmpty else { throw SepError.message("模型清單是空的") }
        for (i, name) in p.enumerated() where !FileManager.default.fileExists(atPath: modelDir.appendingPathComponent(name).path) {
            progress(Double(i) / Double(p.count))
            try await fetch(name)
        }
        progress(1)
    }

    private func fetch(_ name: String) async throws {
        let (tmp, resp) = try await URLSession.shared.download(from: URL(string: Self.release + name)!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw SepError.message("下載 \(name) 失敗") }
        let dest = modelDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    enum SepError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    /// Blocking: decode `file`, separate, write the 4 WAVs into `outDir`.
    /// Call from a background thread. `onProgress` gets 0…1 (decode = first 3 %).
    func separate(file: URL, outDir: URL, useCoreML: Bool, onProgress: @escaping (String, Double) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        if sep == nil {
            onProgress("第一次：準備模型（Core ML 編譯，約 1 分鐘）", 0)
            var err: UnsafePointer<CChar>?
            sep = sdj_separator_load(manifestURL.path, cacheDir.path, useCoreML, &err)
            guard let s = sep else { throw SepError.message(err.map { String(cString: $0) } ?? "模型載入失敗") }
            report = String(cString: sdj_separator_report(s))
                + String(format: "可用記憶體：%.1f GB", Double(os_proc_available_memory()) / 1e9)
        }
        guard let s = sep else { return }
        onProgress("解碼音檔", 0)
        let audio = try Self.decode(file)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Poll the C++ progress while it runs.
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var v = true
            var value: Bool { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
        }
        let running = Flag()
        let poller = Thread {
            while running.value {
                onProgress("iPhone 分軌中", 0.03 + 0.97 * Double(sdj_separator_progress(s)))
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        poller.start()
        let err = audio.left.withUnsafeBufferPointer { l in
            audio.right.withUnsafeBufferPointer { r in
                sdj_separate(s, l.baseAddress, r.baseAddress, Int64(l.count), outDir.path)
            }
        }
        running.value = false
        if let err { throw SepError.message(String(cString: err)) }
        onProgress("完成", 1)
    }

    /// Frees the model (~1–2 GB) when no song is waiting, e.g. before SenseVoice runs.
    func unload() {
        lock.lock()
        defer { lock.unlock() }
        if let s = sep { sdj_separator_free(s) }
        sep = nil
    }

    func cancel() {
        if let s = sep { sdj_separator_cancel(s) }
    }

    // MARK: - decoding (any format AVFoundation reads -> 44.1 kHz stereo float)

    struct Stereo { var left: [Float]; var right: [Float] }

    static func decode(_ url: URL) throws -> Stereo {
        let file = try AVAudioFile(forReading: url)
        let inFmt = file.processingFormat
        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw SepError.message("不支援的格式") }
        if inFmt.channelCount == 1 { conv.channelMap = [0, 0] }
        var left = [Float](), right = [Float]()
        let estimate = Int(Double(file.length) * 44_100 / inFmt.sampleRate) + 4096
        left.reserveCapacity(estimate)
        right.reserveCapacity(estimate)
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 65_536)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 65_536 * 2)!
        var done = false
        while true {
            var err: NSError?
            let status = conv.convert(to: outBuf, error: &err) { _, st in
                if done { st.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf) } catch { done = true; st.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { done = true; st.pointee = .endOfStream; return nil }
                st.pointee = .haveData
                return inBuf
            }
            if let err { throw SepError.message(err.localizedDescription) }
            let n = Int(outBuf.frameLength)
            if n > 0 {
                left.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: n))
                right.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![1], count: n))
            }
            if status == .endOfStream || status == .error || (n == 0 && done) { break }
        }
        guard !left.isEmpty else { throw SepError.message("讀不到聲音") }
        return Stereo(left: left, right: right)
    }
}
