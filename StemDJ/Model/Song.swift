import CryptoKit
import Foundation

let kStemNames = ["drums", "bass", "other", "vocals", "guitar", "piano"]
let kStemLabels = ["鼓", "貝斯", "其他", "人聲", "吉他", "鋼琴"]

/// A separated song in the library: Documents/Songs/<key>/{song.json, <stem>.wav, beats.json, lyrics.json}.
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
    /// The stem WAVs this song has, in engine order (4 for iPhone songs, 6 for Mac ones).
    func stemURLs(_ key: String) -> [URL] {
        kStemNames.map { dir(key).appendingPathComponent("\($0).wav") }
            .prefix { FileManager.default.fileExists(atPath: $0.path) }
            .map { $0 }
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

    /// Beats of the drums stem, or of `source` (the original, before separation).
    func beats(_ key: String, source: URL? = nil) -> BeatFile? {
        let url = dir(key).appendingPathComponent(source == nil ? "beats.json" : "beats_mix.json")
        if let d = try? Data(contentsOf: url), let b = try? JSONDecoder().decode(BeatFile.self, from: d) { return b }
        // Not analysed yet: the drums stem (same tracker as Android, ~1 s).
        guard let drums = source?.path ?? stemURLs(key).first?.path else { return nil }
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

    /// The decoded original (16-bit WAV) for playing before the stems exist.
    func mixURL(_ key: String) -> URL { dir(key).appendingPathComponent("mix.wav") }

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
