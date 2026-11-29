import Foundation

/// Same format the Mac writes (lyrics.json) and serves at /jobs/<id>/lyrics.
struct LyricWord: Codable, Equatable { var t: Int; var d: Int; var w: String }
struct LyricLine: Codable, Equatable { var t: Int; var text: String; var words: [LyricWord] = [] }

struct SongLyrics: Codable, Equatable {
    /// "aligned" (LRCLIB text, timing from the vocals), "lrclib", "whisper"
    var source: String
    var trackName: String = ""
    var artistName: String = ""
    var matched: Double? = nil
    var lines: [LyricLine]
    /// User shift, ms (+ = later).
    var offsetMs: Int? = nil

    var sourceLabel: String {
        switch source {
        case "aligned": return "Mac 對齊"
        case "whisper": return "Mac 聽寫"
        default: return "LRCLIB"
        }
    }

    /// Index of the line sung at `ms` (track time), -1 before the first.
    func lineAt(_ ms: Int) -> Int {
        let t = ms - (offsetMs ?? 0)
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].t <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }
}

/// https://lrclib.net: open lyrics database with time-synced LRC, no key.
enum LrcLib {
    static let ua = "StemDJ-iOS (https://github.com/znikang/ai-stemdj-ios)"

    /// "Artist - Title" (file name) -> line-timed lyrics, or nil.
    static func find(fileTitle: String, duration: Double) async -> SongLyrics? {
        let parts = fileTitle.components(separatedBy: " - ")
        let artist = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : ""
        var title = parts.count >= 2 ? parts.dropFirst().joined(separator: " - ") : fileTitle
        title = title.replacingOccurrences(of: #"\s*[(\[【][^)\]】]*(official|mv|lyric|audio|video|官方|歌詞)[^)\]】]*[)\]】]"#,
                                           with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        guard let hits = await search(items) else { return nil }
        let ranked = hits.filter { ($0["syncedLyrics"] as? String)?.isEmpty == false }
            .sorted { abs(($0["duration"] as? Double ?? 0) - duration) < abs(($1["duration"] as? Double ?? 0) - duration) }
        guard let h = ranked.first, let lrc = h["syncedLyrics"] as? String else { return nil }
        let lines = parseLRC(lrc).map { LyricLine(t: $0.0, text: $0.1) }
        guard !lines.isEmpty else { return nil }
        return SongLyrics(source: "lrclib", trackName: h["trackName"] as? String ?? title,
                          artistName: h["artistName"] as? String ?? artist, lines: lines)
    }

    private static func search(_ items: [URLQueryItem]) async -> [[String: Any]]? {
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = items
        var req = URLRequest(url: c.url!, timeoutInterval: 15)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: r.0) as? [[String: Any]]
    }

    static func parseLRC(_ lrc: String) -> [(Int, String)] {
        let tag = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#)
        var out: [(Int, String)] = []
        for line in lrc.components(separatedBy: .newlines) {
            let ns = line as NSString
            let ms = tag.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = ms.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in ms {
                let mi = Int(ns.substring(with: m.range(at: 1))) ?? 0
                let s = Int(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0
                if m.range(at: 3).location != NSNotFound {
                    let f = ns.substring(with: m.range(at: 3))
                    frac = f.count == 1 ? (Int(f) ?? 0) * 100 : f.count == 2 ? (Int(f) ?? 0) * 10 : Int(f.prefix(3)) ?? 0
                }
                out.append((mi * 60_000 + s * 1000 + frac, text))
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }
}
