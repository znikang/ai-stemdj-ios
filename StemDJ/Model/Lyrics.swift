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
    /// "This line starts now" marks: [line index, ms in this recording]. Between
    /// marks the timing is stretched linearly (live / edited versions).
    var anchors: [[Int]]? = nil
    /// Where it came from: "mac" (Mac's Whisper) or "iphone" (this phone's).
    var aligner: String? = nil

    var sourceLabel: String {
        let who = aligner == "iphone" ? "iPhone" : "Mac"
        switch source {
        case "aligned": return "\(who) 對齊（逐字）"
        case "whisper": return "\(who) 聽寫"
        default: return "LRCLIB（逐行）"
        }
    }

    var hasWords: Bool { lines.contains { !$0.words.isEmpty } }

    /// Original time (ms) -> time in this recording (marks + offset).
    func warp(_ t: Int) -> Int {
        var r = t
        let pts = (anchors ?? []).compactMap { a -> (Int, Int)? in
            guard a.count == 2, lines.indices.contains(a[0]) else { return nil }
            return (lines[a[0]].t, a[1])
        }.sorted { $0.0 < $1.0 }
        if let first = pts.first, let last = pts.last {
            if t <= first.0 { r = t + (first.1 - first.0) }
            else if t >= last.0 { r = t + (last.1 - last.0) }
            else if let k = pts.lastIndex(where: { $0.0 <= t }), k + 1 < pts.count {
                let (o0, n0) = pts[k], (o1, n1) = pts[k + 1]
                r = o1 == o0 ? n0 : n0 + (t - o0) * (n1 - n0) / (o1 - o0)
            }
        }
        return r + (offsetMs ?? 0)
    }

    func time(of i: Int) -> Int { warp(lines[i].t) }

    /// Words of line `i` with times in this recording.
    func words(of i: Int) -> [LyricWord] {
        lines[i].words.map { LyricWord(t: warp($0.t), d: $0.d, w: $0.w) }
    }

    /// Line `i` split into characters, each with how far it has been sung at `ms`
    /// (0...1) — a karaoke sweep. Uses the word timing when the line has it;
    /// otherwise the line is swept evenly from its start towards the next line.
    func sungPieces(_ i: Int, ms: Int) -> [(String, Double)] {
        guard lines.indices.contains(i) else { return [] }
        func frac(_ t0: Int, _ len: Int) -> Double { min(1, max(0, Double(ms - t0) / Double(max(len, 1)))) }
        var out: [(String, Double)] = []
        let ws = words(of: i)
        if !ws.isEmpty {
            for (k, w) in ws.enumerated() {
                let cs = w.w.map(String.init)
                let step = max(w.d, 1) / max(cs.count, 1)
                for (j, c) in cs.enumerated() { out.append((c, frac(w.t + j * step, step))) }
                let latin = (w.w.unicodeScalars.first?.value ?? 0) < 0x2E80
                if latin && k < ws.count - 1 { out.append((" ", out.last?.1 ?? 0)) }
            }
            return out
        }
        let cs = lines[i].text.map(String.init)
        guard !cs.isEmpty else { return out }
        let start = time(of: i)
        let next = i + 1 < lines.count ? time(of: i + 1) : start + cs.count * 400
        // Leave a short gap before the next line; don't crawl through long instrumental gaps.
        let dur = max(300, min(next - start - 150, cs.count * 450 + 800))
        let step = dur / cs.count
        for (j, c) in cs.enumerated() { out.append((c, frac(start + j * step, step))) }
        return out
    }

    /// Index of the line sung at `ms` (track time), -1 before the first.
    func lineAt(_ ms: Int) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if time(of: mid) <= ms { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// Marks line `index` as starting at `ms`; drops marks now out of order.
    func withAnchor(_ index: Int, at ms: Int) -> SongLyrics {
        var l = self
        let at = ms - (offsetMs ?? 0)
        let kept = (anchors ?? []).filter { a in
            guard a.count == 2, a[0] != index else { return false }
            return a[0] < index ? a[1] < at : a[1] > at
        }
        l.anchors = (kept + [[index, at]]).sorted { $0[0] < $1[0] }
        return l
    }
}

