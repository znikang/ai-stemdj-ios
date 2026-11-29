import AVFoundation
import Foundation
import WhisperKit

/// Word-timed lyrics on the iPhone, the same steps as the Mac app:
///   1. title (file name) -> LRCLIB
///   2. WhisperKit on the separated vocals -> what is sung, word timestamps
///   3. LRCLIB text aligned to what was heard ("aligned"): live or edited
///      versions line up because the timing comes from this recording
///   4. nothing found / wrong song: search Genius with heard lines -> LRCLIB
///   5. still nothing: the recognised text itself ("whisper")
final class LyricsService: @unchecked Sendable {
    /// large-v3 turbo, ~630 MB: the size argmax recommends for recent iPhones
    /// (the Mac uses the full large-v3). Downloaded on first use.
    static let model = "openai_whisper-large-v3-v20240930_turbo_632MB"
    private var whisper: WhisperKit?
    private let lock = NSLock()

    static var modelDir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whisper", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// `audio`: the vocals stem (best) or the full mix.
    func makeLyrics(title: String, audio: URL, status: @escaping (String) -> Void) async -> SongLyrics? {
        let samples: [Float]
        do { samples = try Self.mono16k(audio) } catch { status("讀不了音檔：\(error.localizedDescription)"); return nil }
        let tags = SongTags.fromFileTitle(title, duration: Double(samples.count) / 16_000)
        status("找歌詞（LRCLIB）…")
        var hit = await LrcLib.find(tags)

        let heard: [(text: String, words: [HeardWord])]
        do {
            heard = try await transcribe(samples, language: hit.map { Self.language(of: lyricsText($0)) } ?? nil, status: status)
        } catch {
            status("Whisper 失敗：\(error.localizedDescription)")
            heard = []
        }
        let heardText = heard.map(\.text).joined(separator: " ")
        if let h = hit, !heard.isEmpty, LyricsAligner.similarity(lyricsText(h), heardText) < 0.2 { hit = nil }
        if hit == nil, !heard.isEmpty {
            status("用聽到的歌詞反查歌名…")
            hit = await reverseLookup(heard: heard, heardText: heardText, duration: tags.duration)
        }
        return Self.combine(hit: hit, heard: heard, tags: tags)
    }

    /// LRCLIB text + what Whisper heard -> the best lyrics we can make.
    static func combine(hit: LrcHit?, heard: [(text: String, words: [HeardWord])], tags: SongTags) -> SongLyrics? {
        if let h = hit {
            let synced = h.synced.map(parseLRC) ?? []
            let lines = synced.isEmpty
                ? (h.plain ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                : synced.map(\.1)
            let times = synced.isEmpty ? nil : synced.map(\.0)
            if !heard.isEmpty {
                let r = LyricsAligner.align(lines: lines, lrcTimes: times, heard: heard.flatMap(\.words))
                if r.matched >= 0.3 {
                    return SongLyrics(source: "aligned", trackName: h.trackName, artistName: h.artistName, matched: r.matched,
                                      lines: r.lines, aligner: "iphone")
                }
            }
            if let times {
                return SongLyrics(source: "lrclib", trackName: h.trackName, artistName: h.artistName,
                                  lines: zip(times, lines).map { LyricLine(t: $0.0, text: $0.1) })
            }
        }
        guard !heard.isEmpty else { return nil }
        return SongLyrics(source: "whisper", trackName: tags.title, artistName: tags.artist,
                          lines: LyricsAligner.linesFromWhisper(heard), aligner: "iphone")
    }

    /// Aligns given lyrics (e.g. picked by hand) to the audio.
    func align(_ l: SongLyrics, audio: URL, status: @escaping (String) -> Void) async -> SongLyrics? {
        guard let samples = try? Self.mono16k(audio),
              let heard = try? await transcribe(samples, language: Self.language(of: l.lines.map(\.text).joined()), status: status),
              !heard.isEmpty else { return nil }
        let times = l.lines.allSatisfy { $0.t == 0 } ? nil : l.lines.map(\.t)  // plain lyrics: no times
        let r = LyricsAligner.align(lines: l.lines.map(\.text), lrcTimes: times, heard: heard.flatMap(\.words))
        guard r.matched >= 0.3 else { return nil }
        return SongLyrics(source: "aligned", trackName: l.trackName, artistName: l.artistName, matched: r.matched,
                          lines: r.lines, aligner: "iphone")
    }

    // MARK: - Whisper

    /// Main language of a lyrics text: kana -> ja, hangul -> ko, han -> zh, else en.
    /// nil when there is nothing to go by (Whisper then detects it).
    static func language(of text: String) -> String? {
        var kana = 0, hangul = 0, han = 0, latin = 0
        for u in text.unicodeScalars {
            switch u.value {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
        let cjk = kana + hangul + han
        if cjk == 0 { return latin > 0 ? "en" : nil }
        if kana * 10 >= cjk { return "ja" }   // Japanese mixes in lots of kanji
        if hangul > han { return "ko" }
        return cjk * 3 >= latin ? "zh" : "en"
    }

    private func transcribe(_ audio: [Float], language: String?, status: @escaping (String) -> Void) async throws -> [(text: String, words: [HeardWord])] {
        lock.lock()
        let loaded = whisper
        lock.unlock()
        let w: WhisperKit
        if let loaded { w = loaded } else {
            status("第一次使用：下載 Whisper 模型（約 630 MB）…")
            w = try await WhisperKit(WhisperKitConfig(model: Self.model, downloadBase: Self.modelDir))
            lock.lock(); whisper = w; lock.unlock()
        }
        status("聽寫人聲（Whisper）…")
        let options = DecodingOptions(language: language, detectLanguage: language == nil,
                                      wordTimestamps: true, chunkingStrategy: .vad)
        let results = try await w.transcribe(audioArray: audio, decodeOptions: options)
        let special = try NSRegularExpression(pattern: "<\\|[^|]*\\|>")
        func clean(_ s: String) -> String {
            special.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var out: [(text: String, words: [HeardWord])] = []
        for r in results {
            for seg in r.segments {
                let words = (seg.words ?? []).map { HeardWord(text: clean($0.word), start: Double($0.start), end: Double($0.end)) }
                    .filter { !$0.text.isEmpty }
                let text = clean(seg.text)
                if !text.isEmpty && !words.isEmpty { out.append((text, words)) }
            }
        }
        return out.sorted { ($0.words.first?.start ?? 0) < ($1.words.first?.start ?? 0) }
    }

    /// Any audio file -> 16 kHz mono float (what Whisper takes).
    static func mono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFmt = file.processingFormat
        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw LocalSeparator.SepError.message("不支援的格式") }
        var out = [Float]()
        out.reserveCapacity(Int(Double(file.length) * 16_000 / inFmt.sampleRate) + 1024)
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 65_536)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 65_536)!
        var done = false
        while true {
            var err: NSError?
            let st = conv.convert(to: outBuf, error: &err) { _, s in
                if done { s.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf) } catch { done = true; s.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { done = true; s.pointee = .endOfStream; return nil }
                s.pointee = .haveData
                return inBuf
            }
            if let err { throw err }
            let n = Int(outBuf.frameLength)
            if n > 0 { out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: n)) }
            if st == .endOfStream || st == .error || (n == 0 && done) { break }
        }
        return out
    }

    // MARK: - reverse lookup

    func lyricsText(_ h: LrcHit) -> String {
        if let s = h.synced { return parseLRC(s).map(\.1).joined(separator: " ") }
        return h.plain ?? ""
    }

    func reverseLookup(heard: [(text: String, words: [HeardWord])], heardText: String, duration: Double) async -> LrcHit? {
        // A distinctive snippet: a few lines from the first third, skipping very short ones.
        let lines = heard.map(\.text).filter { $0.count >= 4 }
        let start = min(lines.count / 3, max(0, lines.count - 3))
        let snippets = [lines.dropFirst(start).prefix(2).joined(separator: " "), lines.prefix(2).joined(separator: " ")]
            .filter { !$0.isEmpty }
        var candidates: [LrcHit] = []
        var tried = Set<String>()
        for s in snippets {
            for (title, artist) in await geniusSearch(String(s.prefix(60))).prefix(4) where tried.insert("\(title)|\(artist)").inserted {
                candidates += await LrcLib.search(title: title, artist: artist)
            }
        }
        // Keep the candidate whose lyrics best contain what was heard.
        let scored = LrcLib.rank(candidates, duration: duration)
            .map { ($0, LyricsAligner.similarity(heardText, lyricsText($0))) }
            .sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 0.35 else { return nil }
        return best.0
    }

    /// Genius search matches lyric snippets; only title and artist are used.
    /// With a token: the official API. Without: the lyric search genius.com's
    /// own site uses (no key, unofficial, may change).
    func geniusSearch(_ q: String) async -> [(String, String)] {
        let token = UserDefaults.standard.string(forKey: "geniusToken") ?? ""
        var c = URLComponents(string: token.isEmpty ? "https://genius.com/api/search/lyric" : "https://api.genius.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        var req = URLRequest(url: c.url!, timeoutInterval: 15)
        if !token.isEmpty { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.setValue("StemDJ-iOS (https://github.com/znikang/ai-stemdj-ios)", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req),
              let o = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let resp = o["response"] as? [String: Any] else { return [] }
        let hits = (resp["hits"] as? [[String: Any]])
            ?? (resp["sections"] as? [[String: Any]])?.flatMap { ($0["hits"] as? [[String: Any]]) ?? [] } ?? []
        return hits.compactMap { h in
            guard let r = h["result"] as? [String: Any], let title = r["title"] as? String else { return nil }
            let artist = (r["primary_artist"] as? [String: Any])?["name"] as? String ?? ""
            return (title, artist)
        }
    }
}
