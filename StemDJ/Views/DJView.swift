import SwiftUI
import UniformTypeIdentifiers

/// iPhone portrait: Deck A and Deck B stacked, crossfader at the bottom.
/// Landscape: side by side like the unfolded Android app (DJLandscape).
struct DJView: View {
    @EnvironmentObject var dj: DJModel
    @Environment(\.verticalSizeClass) private var vsc

    var body: some View {
        Group {
            if vsc == .compact {
                DJLandscape()
            } else {
                portrait
            }
        }
        // Landscape is the performance view: the whole screen for the decks
        // (turn the phone upright for the other tabs).
        .toolbar(vsc == .compact ? .hidden : .visible, for: .tabBar)
    }

    private var portrait: some View {
        VStack(spacing: 8) {
            LyricsStrip()
            ScrollView {
                VStack(spacing: 10) {
                    DeckCard(deck: 0, onImport: { dj.pick(.deck(0, separate: $0)) })
                    DeckCard(deck: 1, onImport: { dj.pick(.deck(1, separate: $0)) })
                }
                .padding(.horizontal, 12)
            }
            Crossfader()
        }
        .background(Theme.bg)
    }
}

/// Lyrics of the deck you hear, the sung part of the line filling in with colour.
struct LyricsStrip: View {
    @EnvironmentObject var dj: DJModel
    @State private var sheetDeck: Int?

    var body: some View {
        HStack(spacing: 8) {
            if let d = dj.onAirDeck {
                let s = dj.decks[d]
                Text(d == 0 ? "A" : "B").font(.headline).foregroundStyle(Theme.deck[d])
                if let l = s.lyrics {
                    let ms = Int(s.position * 1000)
                    let i = l.lineAt(ms)
                    VStack(alignment: .leading, spacing: 2) {
                        (i >= 0 && !l.lines[i].text.isEmpty
                            ? karaokeText(l.sungPieces(i, ms: ms), rest: Theme.dim, sung: Theme.deck[d])
                            : Text("♪"))
                            .font(.headline).lineLimit(2)
                        if i + 1 < l.lines.count {
                            Text(l.lines[i + 1].text).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                    }
                } else {
                    Text(s.lyricsStatus.isEmpty ? "沒有歌詞（點這裡搜尋）" : s.lyricsStatus).font(.caption).foregroundStyle(Theme.dim)
                }
            } else {
                Text("StemDJ").font(.headline).foregroundStyle(Theme.dim)
            }
            Spacer()
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture { if let d = dj.onAirDeck { sheetDeck = d } }
        .sheet(isPresented: Binding(get: { sheetDeck != nil }, set: { if !$0 { sheetDeck = nil } })) {
            if let d = sheetDeck { LyricsSheet(deck: d).environmentObject(dj) }
        }
    }
}

/// The current line with the sung part filling in, character by character (blended mid-character).
func karaokeText(_ pieces: [(String, Double)], rest: Color, sung: Color) -> Text {
    let a = UIColor(rest), b = UIColor(sung)
    var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
    var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
    a.getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
    b.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
    var out = AttributedString()
    for (c, p) in pieces {
        var s = AttributedString(c)
        let t = CGFloat(p)
        s.foregroundColor = Color(red: r0 + (r1 - r0) * t, green: g0 + (g1 - g0) * t, blue: b0 + (b1 - b0) * t)
        out.append(s)
    }
    return Text(out)
}

struct DeckCard: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int
    /// true = separate after loading, false = just play the original.
    let onImport: (Bool) -> Void
    @State private var range: Float = 0.08

    var body: some View {
        let d = dj.decks[deck]
        let accent = Theme.deck[deck]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(deck == 0 ? "A" : "B").font(.title2.bold()).foregroundStyle(accent)
                Text(d.title.isEmpty ? "（空）" : d.title).font(.headline).lineLimit(1)
                Spacer()
                if d.status == .ready {
                    Text("-" + fmt(d.duration - d.position)).font(.title3.monospacedDigit())
                }
                Menu {
                    Button { onImport(false) } label: { Label("只播原曲（不分軌）", systemImage: "play") }
                    Button { onImport(true) } label: {
                        Label(dj.useMac ? "匯入並分軌（Mac 6 軌）" : "匯入並分軌（iPhone 4 軌）", systemImage: "square.stack.3d.up")
                    }
                } label: {
                    Text("匯入")
                }
                .buttonStyle(.bordered).frame(minHeight: 44)
            }
            switch d.status {
            case .empty:
                Text(dj.useMac ? "按「匯入」選一首歌（送到 Mac 分 6 軌），或到「曲庫」挑" : "按「匯入」選一首歌（在 iPhone 上分 4 軌），或到「曲庫」挑")
                    .font(.callout).foregroundStyle(Theme.dim)
            case .loading:
                if let j = dj.jobs.first(where: { $0.id == d.key }), !j.done {
                    HStack {
                        ProgressView(value: j.progress) { Text("\(j.stage) \(Int(j.progress * 100))%").font(.caption) }
                        Button("停止") { dj.stopSeparation(deck: deck) }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView("載入分軌…").font(.caption)
                }
            case .error(let m):
                Text("錯誤：\(m)").font(.callout).foregroundStyle(.red)
            case .ready:
                ready(d, accent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
    }

    @ViewBuilder
    private func ready(_ d: DeckState, _ accent: Color) -> some View {
        SeekBar(d: d, accent: accent) { dj.seek(deck, fraction: $0) }.frame(height: 32)
        if d.mixOnly {
            MixOnlyBar(deck: deck)
        } else {
            HStack(spacing: 6) {
                ForEach(0..<d.stems, id: \.self) { s in StemPad(deck: deck, stem: s).frame(height: 52) }
            }
        }
        HStack(spacing: 10) {
            Button { dj.cue(deck) } label: {
                Text("CUE").font(.headline).foregroundStyle(Theme.cue).frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.outline))
            }
            Button { dj.togglePlay(deck) } label: {
                Text(d.playing ? "暫停" : "播放").font(.headline).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 14).fill(accent))
            }
        }
        .buttonStyle(.plain)
        HStack(spacing: 8) {
            Button { dj.setTempo(deck, 1) } label: {
                VStack(spacing: 0) {
                    Text(d.bpm > 0 ? String(format: "%.1f", d.bpm) : "—").font(.headline.monospacedDigit())
                    Text(String(format: "%+.1f%%", (d.tempo - 1) * 100)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.dim)
                }
                .frame(width: 64, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHint("點一下速度歸零")
            ToggleBox(label: "Keylock", on: d.keylock) { dj.setKeylock(deck, !d.keylock) }
            ToggleBox(label: d.beats.isEmpty ? "SYNC…" : "SYNC", on: d.sync, accent: accent) {
                if !d.beats.isEmpty { dj.setSync(deck, !d.sync) }
            }
            Button("±\(Int(range * 100))%") {
                range = range == 0.08 ? 0.16 : range == 0.16 ? 0.5 : 0.08
                let c = min(1 + range, max(1 - range, d.tempo))
                if c != d.tempo { dj.setTempo(deck, c) }
            }
            .buttonStyle(.bordered).frame(minHeight: 44)
        }
        LoopRow(deck: deck)
        HStack(spacing: 8) {
            Image(systemName: "metronome").foregroundStyle(Theme.dim)
            Slider(value: Binding(get: { min(1 + range, max(1 - range, d.tempo)) }, set: { dj.setTempo(deck, $0) }),
                   in: (1 - range)...(1 + range))
            Image(systemName: "speaker.wave.2").foregroundStyle(Theme.dim)
            Slider(value: Binding(get: { d.volume }, set: { dj.setVolume(deck, $0) }), in: 0...1).frame(width: 90)
        }
    }
}

/// In place of the stem pads while the deck plays the original file.
struct MixOnlyBar: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int

    var body: some View {
        let d = dj.decks[deck]
        let job = dj.jobs.first { $0.id == d.key && !$0.done && $0.error == nil }
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("原曲（還沒分軌）").font(.subheadline.weight(.semibold))
                if d.stemsReady {
                    Text("分軌好了").font(.caption).foregroundStyle(Theme.dim)
                } else if let job {
                    Text("\(job.stage) \(Int(job.progress * 100))%").font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    ProgressView(value: job.progress).tint(Theme.deck[deck])
                } else if let e = d.sepError {
                    Text("分軌失敗：\(e)").font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text("可以直接放；要用分軌鍵再按「分軌」").font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Spacer()
            if d.stemsReady {
                Button("切換到分軌") { dj.switchToStems(deck) }
                    .buttonStyle(.borderedProminent).tint(Theme.deck[deck]).foregroundStyle(Theme.ink)
            } else if job == nil {
                Button("分軌") { dj.separateDeck(deck) }.buttonStyle(.bordered)
            } else {
                Button("停止") { dj.stopSeparation(deck: deck) }.buttonStyle(.bordered)
            }
        }
        .padding(10)
        .frame(minHeight: 52)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.outline))
    }
}

struct Crossfader: View {
    @EnvironmentObject var dj: DJModel

    var body: some View {
        HStack(spacing: 10) {
            Text("A").font(.headline).foregroundStyle(Theme.deck[0])
            Slider(value: Binding(get: { dj.crossfader }, set: { dj.setCrossfader($0) }), in: 0...1)
            Text("B").font(.headline).foregroundStyle(Theme.deck[1])
            Button("置中") { dj.setCrossfader(0.5) }.buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.card)
    }
}
