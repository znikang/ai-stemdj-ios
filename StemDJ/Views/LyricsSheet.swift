import SwiftUI

/// Lyrics of one deck: all lines (tap = jump there, hold = "this line starts
/// now"), earlier / later, and iPhone transcription / word timing (SenseVoice).
/// App Store build: no lyrics lookup on the internet.
struct LyricsSheet: View {
    @EnvironmentObject var dj: DJModel
    @Environment(\.dismiss) private var dismiss
    let deck: Int

    var body: some View {
        let d = dj.decks[deck]
        NavigationStack {
            List {
                if let l = d.lyrics {
                    Section {
                        LabeledContent("來源", value: l.sourceLabel)
                        if !l.trackName.isEmpty { LabeledContent("歌曲", value: "\(l.trackName) · \(l.artistName)") }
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
                        Text(d.lyricsStatus.isEmpty ? "還沒有歌詞。可以讓 iPhone 聽人聲寫出歌詞，或連 Mac 分軌（Mac 會找歌詞）。" : d.lyricsStatus).foregroundStyle(Theme.dim)
                        timingButton(d)
                    }
                }
            }
            .navigationTitle("歌詞 · \(deck == 0 ? "A" : "B")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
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
                Label(d.lyrics == nil ? (d.mixOnly ? "iPhone 聽寫歌詞（分軌後更準）" : "iPhone 聽寫歌詞（SenseVoice 聽人聲）")
                      : (d.mixOnly ? "用原曲聽寫對時間（分軌後更準）" : "iPhone 自動對時間（SenseVoice 聽人聲）"), systemImage: "waveform")
            }
        }
    }
}
