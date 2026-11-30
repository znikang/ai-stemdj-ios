import SwiftUI

/// Lyrics of one deck: all lines (tap = jump there, hold = "this line starts
/// now"), earlier / later, iPhone word timing (Whisper), and search.
struct LyricsSheet: View {
    @EnvironmentObject var dj: DJModel
    @Environment(\.dismiss) private var dismiss
    let deck: Int
    @State private var title = ""
    @State private var artist = ""
    @State private var line = ""
    @State private var hits: [LrcHit]?
    @State private var searching = false
    /// 「換一個版本」: the search instead of the lyrics (like Android).
    @State private var searchMode = false

    var body: some View {
        let d = dj.decks[deck]
        NavigationStack {
            List {
                if let l = d.lyrics, !searchMode {
                    Section {
                        LabeledContent("來源", value: l.sourceLabel)
                        if !l.trackName.isEmpty { LabeledContent("歌曲", value: "\(l.trackName) · \(l.artistName)") }
                        Button {
                            hits = nil
                            searchMode = true
                        } label: {
                            Label("換一個版本（搜尋其他歌詞）", systemImage: "magnifyingglass")
                        }
                        HStack {
                            Text(String(format: "時間微調 %+.1f 秒", Double(l.offsetMs ?? 0) / 1000)).monospacedDigit()
                            Spacer()
                            Button("早 0.1") { dj.shiftLyrics(deck, -100) }.buttonStyle(.bordered)
                            Button("晚 0.1") { dj.shiftLyrics(deck, 100) }.buttonStyle(.bordered)
                        }
                        if l.anchors?.isEmpty == false || (l.offsetMs ?? 0) != 0 {
                            Button("清除對準點和微調", role: .destructive) { dj.clearAnchors(deck) }
                        }
                        timingButton(d)
                    } footer: {
                        Text("點一行跳到那裡；長按一行選「這行從現在開始」，可以標好幾個點，中間會自動拉伸（演唱會版好用）。")
                    }
                    Section("歌詞") {
                        let now = Int(d.position * 1000)
                        let cur = l.lineAt(now)
                        let pinned = Set((l.anchors ?? []).compactMap { $0.first })
                        ForEach(Array(l.lines.enumerated()), id: \.offset) { i, ln in
                            HStack(alignment: .firstTextBaseline) {
                                Text(fmt(Double(l.time(of: i)) / 1000)).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                                (i == cur && !ln.text.isEmpty
                                    ? karaokeText(l.sungPieces(i, ms: now), rest: Theme.text, sung: Theme.deck[deck])
                                    : Text(ln.text.isEmpty ? "♪" : ln.text).foregroundColor(Theme.text))
                                    .fontWeight(i == cur ? .bold : .regular)
                                Spacer()
                                if pinned.contains(i) { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.cue) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { dj.seek(deck, fraction: d.duration > 0 ? Double(l.time(of: i)) / 1000 / d.duration : 0) }
                            .contextMenu {
                                Button { dj.anchorLyric(deck, i) } label: { Label("這行從現在開始", systemImage: "pin") }
                            }
                        }
                    }
                } else if d.lyrics == nil {
                    Section {
                        Text(d.lyricsStatus.isEmpty ? "還沒有歌詞" : d.lyricsStatus).foregroundStyle(Theme.dim)
                        timingButton(d)
                    }
                }
                if searchMode || d.lyrics == nil {
                Section("搜尋歌詞（LRCLIB）") {
                    if d.lyrics != nil {
                        Button { searchMode = false } label: { Label("回到目前的歌詞", systemImage: "chevron.left") }
                    }
                    TextField("歌名", text: $title)
                    TextField("歌手（可以空白）", text: $artist)
                    Button(searching ? "搜尋中…" : "搜尋") {
                        run { await dj.searchLyrics(title: title, artist: artist, duration: d.duration) }
                    }.disabled(title.isEmpty || searching)
                    TextField("不知道歌名？打一句聽到的歌詞", text: $line)
                    Button("用歌詞找歌") {
                        run { await dj.searchLyrics(line: line, duration: d.duration) }
                    }.disabled(line.isEmpty || searching)
                    if let hits {
                        if hits.isEmpty { Text("沒找到。試試只填歌名，或換成原文歌名。").foregroundStyle(Theme.dim) }
                        ForEach(hits, id: \.id) { h in
                            Button {
                                dj.pickLyrics(deck, h)
                                searchMode = false
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(h.trackName) · \(h.artistName)").foregroundStyle(Theme.text)
                                    Text(fmt(h.duration) + (d.duration > 0 ? "（這首 \(fmt(d.duration))）" : "")
                                         + (h.synced != nil ? " · 有時間軸" : " · 純文字（會用人聲對時間）"))
                                        .font(.caption).foregroundStyle(Theme.dim)
                                }
                            }
                        }
                    }
                }
                }
            }
            .navigationTitle("歌詞 · \(deck == 0 ? "A" : "B")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .onAppear {
                let t = SongTags.fromFileTitle(d.title, duration: d.duration)
                title = d.lyrics?.trackName.isEmpty == false ? d.lyrics!.trackName : t.title
                artist = d.lyrics?.artistName.isEmpty == false ? d.lyrics!.artistName : t.artist
            }
        }
    }

    @ViewBuilder
    private func timingButton(_ d: DeckState) -> some View {
        if dj.isTimingLyrics(d.key) {
            HStack { ProgressView(); Text(d.lyricsStatus.isEmpty ? "iPhone 對時間中…" : d.lyricsStatus).font(.caption) }
        } else if let key = d.key, dj.vocalsOrMix(key) != nil {
            Button {
                dj.timeLyrics(key: key, title: d.title)
            } label: {
                Label(d.mixOnly ? "用原曲聽寫對時間（分軌後更準）" : "iPhone 自動對時間（Whisper 聽人聲）", systemImage: "waveform")
            }
        }
    }

    private func run(_ f: @escaping () async -> [LrcHit]) {
        searching = true
        Task {
            hits = await f()
            searching = false
        }
    }
}
