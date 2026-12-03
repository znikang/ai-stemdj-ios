import AVFoundation
import Foundation

/// Word-timed lyrics on the iPhone:
///   - lyrics already on the phone (e.g. from the paired Mac) are aligned to
///     what SenseVoice hears in the separated vocals, word by word
///   - with none, the recognised text itself ("whisper": the transcript)
/// App Store build: no lyrics are looked up on the internet (only the
/// recognizer's model is downloaded once).
final class LyricsService: @unchecked Sendable {
    private let senseVoice = SenseVoice()

    /// `audio`: the vocals stem (best) or the full mix. No lyrics to go by:
    /// writes down what is sung.
    func makeLyrics(title: String, audio: URL, status: @escaping (String) -> Void) async -> SongLyrics? {
        let samples: [Float]
        do { samples = try Self.mono16k(audio) } catch { status("讀不了音檔：\(error.localizedDescription)"); return nil }
        let tags = SongTags.fromFileTitle(title, duration: Double(samples.count) / 16_000)
        let heard: [(text: String, words: [HeardWord])]
        do {
            heard = try await transcribe(samples, language: nil, status: status)
        } catch {
            status("SenseVoice 失敗：\(error.localizedDescription)")
            heard = []
        }
        return Self.combine(hit: nil, heard: heard, tags: tags)
    }

    /// LRCLIB text + what was heard -> the best lyrics we can make.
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
        let lines = l.lines.map(\.text)
        let times = l.lines.allSatisfy { $0.t == 0 } ? nil : l.lines.map(\.t)  // plain lyrics: no times
        guard let samples = try? Self.mono16k(audio),
              var heard = try? await transcribe(samples, language: Self.language(of: lines.joined(separator: " ")), status: status),
              !heard.isEmpty else { return nil }
        // English lines among Japanese (...) ones: heard again in English for those.
        if let en = Self.englishLines(lines, times: times), let times {
            status("歌詞有英文段落：再用英文聽一次…")
            if let english = try? await transcribe(samples, language: "en", status: status), !english.isEmpty {
                heard = Self.mergeByLine(main: heard, english: english, times: times, englishLines: en)
            }
        }
        let r = LyricsAligner.align(lines: l.lines.map(\.text), lrcTimes: times, heard: heard.flatMap(\.words))
        guard r.matched >= 0.3 else { return nil }
        return SongLyrics(source: "aligned", trackName: l.trackName, artistName: l.artistName, matched: r.matched,
                          lines: r.lines, aligner: "iphone")
    }

    // MARK: - songs mixing languages

    /// Lyrics in one language with English lines among them (a Japanese song with an
    /// English chorus...): which lines are English, or nil (one language, or no LRC
    /// times to tell where each line is sung). Forced to the main language the English
    /// comes out as katakana and matches nothing, so those lines are heard again in English.
    static func englishLines(_ lines: [String], times: [Int]?) -> [Bool]? {
        guard let times, times.count == lines.count,
              let main = language(of: lines.joined(separator: " ")), main != "en" else { return nil }
        let en = lines.map { language(of: $0) == "en" }
        guard en.filter({ $0 }).count >= 2, en.filter({ !$0 }).count >= 2 else { return nil }
        return en
    }

    /// Each LRC line takes the words heard in its own language: `main` (the lyrics'
    /// language) or `english`.
    static func mergeByLine(main: [(text: String, words: [HeardWord])], english: [(text: String, words: [HeardWord])],
                            times: [Int], englishLines: [Bool]) -> [(text: String, words: [HeardWord])] {
        func englishAt(_ t: Double) -> Bool {
            // The line that started last (a little early counts).
            guard let i = times.lastIndex(where: { Double($0) / 1000 <= t + 0.3 }) else { return false }
            return englishLines[i]
        }
        func keep(_ segs: [(text: String, words: [HeardWord])], _ en: Bool) -> [(text: String, words: [HeardWord])] {
            segs.compactMap { seg in
                let w = seg.words.filter { englishAt($0.start) == en }
                if w.isEmpty { return nil }
                return (w.count == seg.words.count ? seg.text : w.map(\.text).joined(separator: " "), w)
            }
        }
        return (keep(main, false) + keep(english, true)).sorted { ($0.words.first?.start ?? 0) < ($1.words.first?.start ?? 0) }
    }

    // MARK: - SenseVoice

    /// Main language of a lyrics text: kana -> ja, hangul -> ko, han -> zh, else en.
    /// nil when there is nothing to go by (the recognizer then detects it).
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
        if !SenseVoice.ready {
            status("第一次使用：下載 SenseVoice 模型（約 \(SenseVoice.downloadMB) MB）…")
            try await SenseVoice.download { p in status("下載 SenseVoice 模型 \(Int(p * 100))%") }
        }
        status("聽寫人聲（SenseVoice）…")
        let sv = senseVoice
        defer { sv.release() }  // give the memory back (iOS limits each app)
        return try await Task.detached(priority: .userInitiated) {
            try sv.transcribe(audio, language: language) { p in status("聽寫人聲（SenseVoice）\(p)%") }
        }.value
    }

    /// Any audio file -> 16 kHz mono float (what the recognizer takes).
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

    func lyricsText(_ h: LrcHit) -> String {
        if let s = h.synced { return parseLRC(s).map(\.1).joined(separator: " ") }
        return h.plain ?? ""
    }
}
