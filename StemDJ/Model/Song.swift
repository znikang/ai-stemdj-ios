import AVFoundation
import CryptoKit
import Foundation

let kStemNames = ["drums", "bass", "other", "vocals", "guitar", "piano"]
let kStemLabels = ["鼓", "貝斯", "其他", "人聲", "吉他", "鋼琴"]

/// A separated song in the library: Documents/Songs/<key>/{song.json, <stem>.m4a, beats.json, lyrics.json}.
/// Stems are kept as AAC (.m4a): as the Mac sends them, or encoded here; MP3 / WAV
/// from earlier builds are still read (WAVs are compressed at start).
/// The key is the same as the Mac's job id (SHA-256 of the first MB + size),
/// so the same file always maps to the same entry on both sides.
struct Song: Codable, Identifiable, Equatable {
    var key: String
    var title: String
    var addedAt: Date = Date()
    var bpm: Double?
    /// "mac" (BS-RoFormer, 6 stems) or "iphone" (htdemucs, 4 stems). nil = mac.
    var engine: String?
    /// Job id on the Mac (for lyrics / "already on this iPhone").
    var macId: String?
    var id: String { key }
    var stems: Int { engine == "iphone" ? 4 : 6 }
    var engineLabel: String { engine == "iphone" ? "iPhone · 4 軌" : "Mac · 6 軌" }
}

struct BeatFile: Codable {
    var bpm: Double
    var downbeat: Int
    var beats: [Double]
}

/// Songs on disk.
final class SongStore {
    let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Songs", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func dir(_ key: String) -> URL { root.appendingPathComponent(key, isDirectory: true) }

    static let stemExtensions = ["m4a", "mp3", "wav"]

    /// The file of one stem: AAC (.m4a, from the Mac or made here), or an MP3 / WAV from an earlier build.
    func stemFile(_ key: String, _ name: String) -> URL? {
        for ext in Self.stemExtensions {
            let u = dir(key).appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// The stems this song has, in engine order (4 for iPhone songs, 6 for Mac ones).
    func stemURLs(_ key: String) -> [URL] {
        var out: [URL] = []
        for name in kStemNames {
            guard let u = stemFile(key, name) else { break }
            out.append(u)
        }
        return out
    }

    /// The song as picked, kept compressed (source.<ext>): what plays before the stems exist.
    func sourceURL(_ key: String) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir(key), includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix("source.") && !$0.lastPathComponent.contains(".part") }
    }

    /// Keeps a copy of the picked file (once).
    func keepSource(_ file: URL, _ key: String) {
        guard sourceURL(key) == nil else { return }
        try? FileManager.default.createDirectory(at: dir(key), withIntermediateDirectories: true)
        let ext = file.pathExtension.isEmpty ? "mp3" : file.pathExtension.lowercased()
        try? FileManager.default.copyItem(at: file, to: dir(key).appendingPathComponent("source.\(ext)"))
    }

    /// The original to play: the kept source, or an older version's mix.wav.
    func originalURL(_ key: String) -> URL? {
        if let s = sourceURL(key) { return s }
        let m = mixURL(key)
        return FileManager.default.fileExists(atPath: m.path) ? m : nil
    }
    func hasStems(_ key: String) -> Bool { stemURLs(key).count >= 4 }

    func list() -> [Song] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("song.json")),
                  let s = try? JSONDecoder().decode(Song.self, from: data), hasStems(s.key) else { return nil }
            return s
        }.sorted { $0.addedAt > $1.addedAt }
    }

    func save(_ s: Song) {
        try? FileManager.default.createDirectory(at: dir(s.key), withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: dir(s.key).appendingPathComponent("song.json"))
    }

    func delete(_ key: String) { try? FileManager.default.removeItem(at: dir(key)) }

    // MARK: beats

    private func beatsURL(_ key: String, mix: Bool) -> URL {
        dir(key).appendingPathComponent(mix ? "beats_mix.json" : "beats.json")
    }

    /// Beats worked out before (beats.json of the drums, beats_mix.json of the original).
    func cachedBeats(_ key: String, mix: Bool) -> BeatFile? {
        guard let d = try? Data(contentsOf: beatsURL(key, mix: mix)) else { return nil }
        return try? JSONDecoder().decode(BeatFile.self, from: d)
    }

    /// Beats of decoded audio (the drums, or the original), saved for next time.
    func analyzeBeats(_ key: String, mix: Bool, _ a: LocalSeparator.Stereo) -> BeatFile? {
        let cap = 8192
        var buf = [Double](repeating: 0, count: cap)
        var bpm = 0.0
        var downbeat: Int32 = 0
        let n = a.left.withUnsafeBufferPointer { l in
            a.right.withUnsafeBufferPointer { r in
                Int(sdj_analyze_beats_pcm(l.baseAddress, r.baseAddress, Int64(min(l.count, r.count)), 44_100, &buf, Int32(cap), &bpm, &downbeat))
            }
        }
        guard n >= 4, bpm > 0 else { return nil }
        let b = BeatFile(bpm: bpm, downbeat: Int(downbeat), beats: Array(buf.prefix(min(n, cap))))
        try? JSONEncoder().encode(b).write(to: beatsURL(key, mix: mix))
        return b
    }

    /// Beats of the drums stem while it is still a WAV (right after separating here).
    func beats(_ key: String, source: URL? = nil) -> BeatFile? {
        let url = beatsURL(key, mix: source != nil)
        if let d = try? Data(contentsOf: url), let b = try? JSONDecoder().decode(BeatFile.self, from: d) { return b }
        // Not analysed yet: the drums stem (same tracker as Android, ~1 s).
        guard let drums = source?.path ?? stemURLs(key).first?.path, drums.hasSuffix(".wav") else { return nil }
        let cap = 8192
        var buf = [Double](repeating: 0, count: cap)
        var bpm = 0.0
        var downbeat: Int32 = 0
        let n = Int(sdj_analyze_beats(drums, &buf, Int32(cap), &bpm, &downbeat))
        guard n >= 4, bpm > 0 else { return nil }
        let b = BeatFile(bpm: bpm, downbeat: Int(downbeat), beats: Array(buf.prefix(min(n, cap))))
        try? JSONEncoder().encode(b).write(to: url)
        return b
    }

    /// Older versions' decoded original (16-bit WAV); now the picked file is kept instead (source.<ext>).
    func mixURL(_ key: String) -> URL { dir(key).appendingPathComponent("mix.wav") }

    // MARK: compressed storage

    /// A WAV -> AAC (.m4a, 256 kbps) next to it; the WAV is deleted. Blocking (seconds).
    @discardableResult
    static func compressWav(_ wav: URL, to dest: URL? = nil) throws -> URL {
        let out = dest ?? wav.deletingPathExtension().appendingPathExtension("m4a")
        let tmp = out.deletingLastPathComponent().appendingPathComponent(".\(out.deletingPathExtension().lastPathComponent)-part.m4a")
        try? FileManager.default.removeItem(at: tmp)
        do {
            let input = try AVAudioFile(forReading: wav)
            let fmt = input.processingFormat
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: fmt.sampleRate,
                AVNumberOfChannelsKey: fmt.channelCount,
                AVEncoderBitRateKey: 256_000,
            ]
            let output = try AVAudioFile(forWriting: tmp, settings: settings, commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65_536) else {
                throw LocalSeparator.SepError.message("記憶體不足")
            }
            while input.framePosition < input.length {
                try input.read(into: buf)
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
            }
        }  // both files close here
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: tmp, to: out)
        try FileManager.default.removeItem(at: wav)
        return out
    }

    /// Every WAV of a song compressed: stems -> .m4a; an older mix.wav dropped when
    /// the song has its source or stems, else kept as source.m4a.
    func compress(_ key: String) {
        for name in kStemNames {
            let wav = dir(key).appendingPathComponent("\(name).wav")
            guard FileManager.default.fileExists(atPath: wav.path) else { continue }
            if stemFile(key, name) != wav { try? FileManager.default.removeItem(at: wav); continue }  // a compressed one exists
            try? Self.compressWav(wav)
        }
        let mix = mixURL(key)
        if FileManager.default.fileExists(atPath: mix.path) {
            if sourceURL(key) != nil || hasStems(key) { try? FileManager.default.removeItem(at: mix) }
            else { try? Self.compressWav(mix, to: dir(key).appendingPathComponent("source.m4a")) }
        }
    }

    /// Song folders that still have WAVs (older versions, or an interrupted separation).
    func keysWithWavs() -> [String] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.filter { d in
            ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).contains { $0.hasSuffix(".wav") }
        }.map(\.lastPathComponent)
    }

    static func writeWav(left: [Float], right: [Float], sampleRate: Int, to url: URL) throws {
        let n = min(left.count, right.count)
        var data = Data(capacity: 44 + n * 4)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 4))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(2)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 4)); u16(4); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 4))
        var pcm = [Int16](repeating: 0, count: n * 2)
        for i in 0..<n {
            pcm[2 * i] = Int16(max(-1, min(1, left[i])) * 32767)
            pcm[2 * i + 1] = Int16(max(-1, min(1, right[i])) * 32767)
        }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    // MARK: ids

    /// SHA-256 of the first 1 MB + the size, 10 bytes hex (= the Mac's Library.fileID).
    static func fileKey(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 1 << 20)) ?? Data()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        var hasher = SHA256()
        hasher.update(data: head)
        hasher.update(data: withUnsafeBytes(of: size) { Data($0) })
        return hasher.finalize().prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}
