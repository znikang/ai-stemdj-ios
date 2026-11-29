// Lyrics lookup and alignment: the same code as the Mac app
// (ai-stemdj-mac Sources/StemCore/Lyrics.swift), used here for songs
// separated on the iPhone.
import AVFoundation
import Foundation

// MARK: - tags

struct SongTags {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    init(title: String, artist: String, album: String, duration: Double) {
        self.title = title; self.artist = artist; self.album = album; self.duration = duration
    }
}

/// Title / artist / album from the file's tags, else "Artist - Title" in the file name.
func readSongTags(_ url: URL) async -> SongTags {
    var title = "", artist = "", album = ""
    var duration = 0.0
    let asset = AVURLAsset(url: url)
    if let d = try? await asset.load(.duration) { duration = d.seconds.isFinite ? d.seconds : 0 }
    if let items = try? await asset.load(.commonMetadata) {
        for item in items {
            guard let key = item.commonKey, let v = try? await item.load(.stringValue) else { continue }
            switch key {
            case .commonKeyTitle: title = v
            case .commonKeyArtist: artist = v
            case .commonKeyAlbumName: album = v
            default: break
            }
        }
    }
    if title.trimmingCharacters(in: .whitespaces).isEmpty {
        var base = url.deletingPathExtension().lastPathComponent
        base = base.replacingOccurrences(of: #"^\d{1,3}[\s._-]+"#, with: "", options: .regularExpression)
        base = base.replacingOccurrences(of: #"\s*[(\[【][^)\]】]*(official|mv|lyric|audio|video|官方|歌詞)[^)\]】]*[)\]】]"#,
                                         with: "", options: [.regularExpression, .caseInsensitive])
        let parts = base.components(separatedBy: " - ")
        if parts.count >= 2 {
            if artist.isEmpty { artist = parts[0].trimmingCharacters(in: .whitespaces) }
            title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
        } else {
            title = base.trimmingCharacters(in: .whitespaces)
        }
    }
    return SongTags(title: title, artist: artist, album: album, duration: duration)
}

// MARK: - LRCLIB

struct LrcHit {
    var id: Int
    var trackName: String
    var artistName: String
    var duration: Double
    var synced: String?
    var plain: String?
    var instrumental: Bool
}

/// https://lrclib.net: free, open lyrics database (time-synced LRC), no key.
enum LrcLib {
    static let ua = "StemDJ-iOS (https://github.com/znikang/ai-stemdj-ios)"

    static func get(_ t: SongTags) async -> LrcHit? {
        guard !t.title.isEmpty, !t.artist.isEmpty else { return nil }
        var q = [URLQueryItem(name: "track_name", value: t.title), URLQueryItem(name: "artist_name", value: t.artist)]
        if !t.album.isEmpty { q.append(URLQueryItem(name: "album_name", value: t.album)) }
        if t.duration > 0 { q.append(URLQueryItem(name: "duration", value: String(Int(t.duration.rounded())))) }
        guard let data = await fetch("get", q), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return hit(o)
    }

    /// q = free text (title/artist; LRCLIB may also match lyric text).
    static func search(q: String) async -> [LrcHit] {
        guard let data = await fetch("search", [URLQueryItem(name: "q", value: q)]),
              let a = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return a.map(hit)
    }

    static func search(title: String, artist: String) async -> [LrcHit] {
        var q = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { q.append(URLQueryItem(name: "artist_name", value: artist)) }
        guard let data = await fetch("search", q),
              let a = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return a.map(hit)
    }

    /// Prefers synced lyrics and a length within 4 s of the song.
    static func rank(_ hits: [LrcHit], duration: Double) -> [LrcHit] {
        hits.filter { !$0.instrumental && ($0.synced != nil || $0.plain != nil) }
            .sorted { a, b in
                func key(_ h: LrcHit) -> (Int, Int, Double) {
                    let dd = duration > 0 ? abs(h.duration - duration) : 0
                    return (dd > 4 ? 1 : 0, h.synced == nil ? 1 : 0, dd)
                }
                return key(a) < key(b)
            }
    }

    static func find(_ t: SongTags) async -> LrcHit? {
        if let h = await get(t), h.synced != nil || h.plain != nil { return h }
        var hits = await search(title: t.title, artist: t.artist)
        if hits.isEmpty, !t.artist.isEmpty { hits = await search(q: "\(t.artist) \(t.title)") }
        return rank(hits, duration: t.duration).first
    }

    static func hit(_ o: [String: Any]) -> LrcHit {
        func str(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return LrcHit(id: o["id"] as? Int ?? 0, trackName: str("trackName") ?? "", artistName: str("artistName") ?? "",
                      duration: o["duration"] as? Double ?? Double(o["duration"] as? Int ?? 0),
                      synced: str("syncedLyrics"), plain: str("plainLyrics"), instrumental: o["instrumental"] as? Bool ?? false)
    }

    static func fetch(_ endpoint: String, _ q: [URLQueryItem]) async -> Data? {
        var c = URLComponents(string: "https://lrclib.net/api/\(endpoint)")!
        c.queryItems = q
        var req = URLRequest(url: c.url!, timeoutInterval: 15)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return result.0
    }
}

/// LRC "[mm:ss.xx]text" -> (ms, text), sorted.
func parseLRC(_ lrc: String) -> [(Int, String)] {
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

// MARK: - alignment

/// A word Whisper heard, seconds.
struct HeardWord {
    var text: String
    var start: Double
    var end: Double
    init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

enum LyricsAligner {
    /// Matching key: NFKC, lower case, katakana -> hiragana, traditional -> simplified.
    static func normalize(_ s: String) -> String {
        var t = s.precomposedStringWithCompatibilityMapping.lowercased()
        t = t.applyingTransform(StringTransform("Katakana-Hiragana"), reverse: false) ?? t
        t = t.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? t
        return t
    }

    static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0xFF66...0xFF9D).contains(v)
    }

    /// Units: each CJK character, each Latin/number word. Returns (display, key) pairs.
    static func units(_ text: String) -> [(String, String)] {
        var out: [(String, String)] = []
        var word = ""
        var memo: [String: String] = [:]  // ICU transforms are slow; songs repeat a lot
        func key(_ u: String) -> String {
            if let k = memo[u] { return k }
            let k = normalize(u)
            memo[u] = k
            return k
        }
        func flush() {
            if !word.isEmpty { out.append((word, key(word))); word = "" }
        }
        for c in text {
            if isCJK(c) {
                flush()
                out.append((String(c), key(String(c))))
            } else if c.isLetter || c.isNumber || c == "'" {
                word.append(c)
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    /// Aligns lyric lines to the words heard in the vocals (edit-distance DP over
    /// units) and returns lines with per-unit timing. `lrcTimes` (ms, one per line)
    /// fill in lines nothing was matched for. matched = share of units found.
    static func align(lines: [String], lrcTimes: [Int]?, heard: [HeardWord]) -> (lines: [LyricLine], matched: Double) {
        // lyric units, with the line they belong to
        var lu: [(disp: String, key: String, line: Int)] = []
        for (li, l) in lines.enumerated() { for u in units(l) { lu.append((u.0, u.1, li)) } }
        // heard units, each with a time slice of its word
        var heardUnits: [(key: String, t: Double, d: Double)] = []
        for w in heard {
            let us = units(w.text)
            guard !us.isEmpty else { continue }
            let step = max(0.01, (w.end - w.start) / Double(us.count))
            for (k, u) in us.enumerated() { heardUnits.append((u.1, w.start + Double(k) * step, step)) }
        }
        // Whisper sometimes stamps a run of words with (nearly) the same time: tokens
        // squeezed at the end of a segment. They carry no real timing; matching them
        // piles whole lines onto one instant. Leave them out.
        var keep = [Bool](repeating: true, count: heardUnits.count)
        var a = 0
        while a < heardUnits.count {
            var e = a
            while e + 1 < heardUnits.count && heardUnits[e + 1].t - heardUnits[e].t < 0.04 { e += 1 }
            if e - a + 1 >= 3 { for x in a...e { keep[x] = false } }
            a = e + 1
        }
        let hu = heardUnits.indices.filter { keep[$0] }.map { heardUnits[$0] }
        let n = lu.count, m = hu.count

        // Edit-distance alignment of lyric units to heard units. `allowed` (lyric
        // unit, heard time) limits where a unit may match.
        func match(_ allowed: ((Int, Double) -> Bool)?) -> (times: [Double?], durs: [Double?], count: Int) {
            var times = [Double?](repeating: nil, count: n)
            var durs = [Double?](repeating: nil, count: n)
            var count = 0
            guard n > 0 && m > 0 else { return (times, durs, 0) }
            func same(_ i: Int, _ j: Int) -> Bool { lu[i].key == hu[j].key && (allowed?(i, hu[j].t) ?? true) }
            let W = m + 1
            var cost = [Int32](repeating: 0, count: (n + 1) * W)
            var dir = [UInt8](repeating: 0, count: (n + 1) * W)  // 0 diag, 1 up (skip lyric), 2 left (skip heard)
            for i in 1...n { cost[i * W] = Int32(i); dir[i * W] = 1 }
            for j in 1...m { cost[j] = Int32(j); dir[j] = 2 }
            for i in 1...n {
                for j in 1...m {
                    let d = cost[(i - 1) * W + j - 1] + (same(i - 1, j - 1) ? 0 : 1)
                    let u = cost[(i - 1) * W + j] + 1
                    let l = cost[i * W + j - 1] + 1
                    // Ties go to skipping the lyric unit: a heard unit then matches the
                    // earliest lyric unit it can (not a later repeat of the same word).
                    if u <= d && u <= l { cost[i * W + j] = u; dir[i * W + j] = 1 }
                    else if d <= l { cost[i * W + j] = d; dir[i * W + j] = 0 }
                    else { cost[i * W + j] = l; dir[i * W + j] = 2 }
                }
            }
            var i = n, j = m
            while i > 0 && j > 0 {
                switch dir[i * W + j] {
                case 0:
                    if same(i - 1, j - 1) {
                        times[i - 1] = hu[j - 1].t
                        durs[i - 1] = hu[j - 1].d
                        count += 1
                    }
                    i -= 1; j -= 1
                case 1: i -= 1
                default: j -= 1
                }
            }
            return (times, durs, count)
        }

        var r = match(nil)
        // With LRC line times, match again with each unit kept near its line's slot:
        // repeated lyrics (a chorus) can otherwise match the wrong repeat. The slots
        // move by the song's offset between the LRC and this recording: the most
        // common one among the lines' first matches (a few wrong lines don't count).
        var lrcOffset = 0.0
        if let lt = lrcTimes, lt.count >= lines.count {
            let lineOff: [Double] = (0..<lines.count).compactMap { li in
                (0..<n).filter { lu[$0].line == li }.compactMap { r.times[$0] }.min().map { $0 - Double(lt[li]) / 1000 }
            }.filter { abs($0) < 15 }
            if !lineOff.isEmpty {
                let best = lineOff.max { c1, c2 in
                    lineOff.filter { abs($0 - c1) <= 1 }.count < lineOff.filter { abs($0 - c2) <= 1 }.count
                }!
                let near = lineOff.filter { abs($0 - best) <= 1 }.sorted()
                lrcOffset = near[near.count / 2]
            }
            let off = lrcOffset
            r = match { k, t in
                let li = lu[k].line
                let start = Double(lt[li]) / 1000 + off
                let end = (li + 1 < lt.count ? Double(lt[li + 1]) / 1000 : Double(lt[li]) / 1000 + 20) + off
                return t >= start - 4 && t <= end + 4
            }
        }
        var times = r.times
        let durs = r.durs
        let matchedCount = r.count

        // Fill unmatched units: a line with no match at all goes to its LRC time
        // (when there is one); otherwise interpolate between matched neighbours
        // (same line first), else spread evenly.
        let known = times.indices.filter { times[$0] != nil }
        let matchedLines = Set(known.map { lu[$0].line })
        for k in 0..<n where times[k] == nil {
            let prev = known.last(where: { $0 < k })
            let next = known.first(where: { $0 > k })
            if let lt = lrcTimes, lu[k].line < lt.count, !matchedLines.contains(lu[k].line) {
                // whole line unheard: its LRC time, kept between its neighbours
                let firstOfLine = lu.firstIndex(where: { $0.line == lu[k].line }) ?? k
                var t = Double(lt[lu[k].line]) / 1000 + lrcOffset + 0.25 * Double(k - firstOfLine)
                if let p = prev, let tp = times[p] { t = max(t, tp + 0.05) }
                if let q = next, let tq = times[q] { t = min(t, tq - 0.05) }
                times[k] = max(0, t)
            } else if let p = prev, let q = next, let tp = times[p], let tq = times[q] {
                let lerp = tp + (tq - tp) * Double(k - p) / Double(q - p)
                let sameP = lu[p].line == lu[k].line, sameQ = lu[q].line == lu[k].line
                // Across a pause between lines, stay next to the line's own sung part.
                if sameP && !sameQ { times[k] = min(lerp, tp + 0.3 * Double(k - p)) }
                else if sameQ && !sameP { times[k] = max(lerp, tq - 0.3 * Double(q - k)) }
                else { times[k] = lerp }
            } else if let lt = lrcTimes, lu[k].line < lt.count {
                let firstOfLine = lu.firstIndex(where: { $0.line == lu[k].line }) ?? k
                times[k] = Double(lt[lu[k].line]) / 1000 + 0.25 * Double(k - firstOfLine)
            } else if let p = prev, let tp = times[p] {
                times[k] = tp + 0.3 * Double(k - p)
            } else if let q = next, let tq = times[q] {
                times[k] = max(0, tq - 0.3 * Double(q - k))
            } else {
                times[k] = 0.3 * Double(k)
            }
        }
        // Keep time non-decreasing.
        for k in 1..<max(1, n) where (times[k] ?? 0) < (times[k - 1] ?? 0) { times[k] = times[k - 1] }

        var out: [LyricLine] = []
        for (li, text) in lines.enumerated() {
            let idx = lu.indices.filter { lu[$0].line == li }
            if idx.isEmpty {
                // no singable units (e.g. "♪"): place by LRC time or after the previous line
                let t = lrcTimes.flatMap { li < $0.count ? $0[li] : nil } ?? (out.last.map { $0.t + 2000 } ?? 0)
                out.append(LyricLine(t: t, text: text))
                continue
            }
            var words: [LyricWord] = []
            for (pos, k) in idx.enumerated() {
                let t = times[k] ?? 0
                let nextT = pos + 1 < idx.count ? (times[idx[pos + 1]] ?? t) : t + (durs[k] ?? 0.3)
                let d = min(max(0.05, nextT - t), max(0.05, durs[k] ?? 0.6) * 3)
                words.append(LyricWord(t: Int(t * 1000), d: Int(d * 1000), w: lu[k].disp))
            }
            out.append(LyricLine(t: words.first?.t ?? 0, text: text, words: words))
        }
        return (out, n > 0 ? Double(matchedCount) / Double(n) : 0)
    }

    /// Lines straight from what Whisper heard (no lyrics found anywhere).
    static func linesFromWhisper(_ segments: [(text: String, words: [HeardWord])]) -> [LyricLine] {
        segments.compactMap { seg in
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let first = seg.words.first else { return nil }
            let words = seg.words.map {
                LyricWord(t: Int($0.start * 1000), d: Int(max(0.05, $0.end - $0.start) * 1000),
                          w: $0.text.trimmingCharacters(in: .whitespaces))
            }
            return LyricLine(t: Int(first.start * 1000), text: text, words: words)
        }
    }

    /// 0…1: how much of `a` also appears, in order, in `b` (to check a lyrics guess).
    static func similarity(_ a: String, _ b: String) -> Double {
        let ua = units(a).map(\.1), ub = units(b).map(\.1)
        guard !ua.isEmpty, !ub.isEmpty else { return 0 }
        // LCS length
        var prev = [Int](repeating: 0, count: ub.count + 1)
        for x in ua {
            var cur = [Int](repeating: 0, count: ub.count + 1)
            for (j, y) in ub.enumerated() { cur[j + 1] = x == y ? prev[j] + 1 : max(prev[j + 1], cur[j]) }
            prev = cur
        }
        return Double(prev[ub.count]) / Double(ua.count)
    }
}

extension LrcLib {
    /// "Artist - Title" (file name) -> LRCLIB lyrics (line timing), or nil.
    static func find(fileTitle: String, duration: Double) async -> SongLyrics? {
        guard let h = await find(SongTags.fromFileTitle(fileTitle, duration: duration)) else { return nil }
        return h.lyrics
    }
}

extension LrcHit {
    /// As line-timed lyrics (nil without synced lyrics).
    var lyrics: SongLyrics? {
        guard let s = synced else { return nil }
        let lines = parseLRC(s).map { LyricLine(t: $0.0, text: $0.1) }
        return lines.isEmpty ? nil : SongLyrics(source: "lrclib", trackName: trackName, artistName: artistName, lines: lines)
    }
}

extension SongTags {
    /// "Artist - Title (Official Video)" -> title / artist.
    static func fromFileTitle(_ name: String, duration: Double) -> SongTags {
        var base = name.replacingOccurrences(of: #"^\d{1,3}[\s._-]+"#, with: "", options: .regularExpression)
        base = base.replacingOccurrences(of: #"\s*[(\[【][^)\]】]*(official|mv|lyric|audio|video|官方|歌詞)[^)\]】]*[)\]】]"#,
                                         with: "", options: [.regularExpression, .caseInsensitive])
        let parts = base.components(separatedBy: " - ")
        if parts.count >= 2 {
            return SongTags(title: parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces),
                            artist: parts[0].trimmingCharacters(in: .whitespaces), album: "", duration: duration)
        }
        return SongTags(title: base.trimmingCharacters(in: .whitespaces), artist: "", album: "", duration: duration)
    }
}
