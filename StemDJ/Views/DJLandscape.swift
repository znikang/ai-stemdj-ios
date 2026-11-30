import SwiftUI

/// Landscape, like the unfolded Android app: Deck A on the left, Deck B on the
/// right (mirrored), mixer in the middle. Tempo faders and CUE sit on the outer
/// edges, under the thumbs holding the phone.
struct DJLandscape: View {
    @EnvironmentObject var dj: DJModel

    var body: some View {
        HStack(spacing: 8) {
            LandscapeDeck(deck: 0, mirrored: false) { dj.pick(.deck(0, separate: $0)) }
            MixerPanel().frame(width: 118)
            LandscapeDeck(deck: 1, mirrored: true) { dj.pick(.deck(1, separate: $0)) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(Theme.bg)
    }
}

/// One deck in landscape (~310 × 360 pt on an iPhone Pro): header, position,
/// tempo fader + jog + switches, stem pads, LOOP, CUE / PLAY.
struct LandscapeDeck: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int
    let mirrored: Bool
    let onImport: (Bool) -> Void
    @State private var range: Float = 0.08
    @State private var scratchMode = true

    var body: some View {
        let d = dj.decks[deck]
        VStack(spacing: 6) {
            header(d)
            switch d.status {
            case .empty:
                Spacer()
                Text("按「匯入」選一首歌，或到「曲庫」挑（直向時）").font(.callout).foregroundStyle(Theme.dim)
                Spacer()
            case .loading:
                Spacer()
                if let j = dj.jobs.first(where: { $0.id == d.key }), !j.done {
                    ProgressView(value: j.progress) { Text("\(j.stage) \(Int(j.progress * 100))%").font(.caption) }
                    Button("停止") { dj.stopSeparation(deck: deck) }.buttonStyle(.bordered)
                } else {
                    ProgressView("載入分軌…").font(.caption)
                }
                Spacer()
            case .error(let m):
                Spacer()
                Text("錯誤：\(m)").font(.callout).foregroundStyle(.red)
                Spacer()
            case .ready:
                ready(d)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
    }

    /// a, b, c left to right; right to left on the mirrored deck.
    @ViewBuilder
    private func row<A: View, B: View, C: View>(spacing: CGFloat, @ViewBuilder _ a: () -> A, @ViewBuilder _ b: () -> B,
                                                @ViewBuilder _ c: () -> C) -> some View {
        if mirrored {
            HStack(spacing: spacing) { c(); b(); a() }
        } else {
            HStack(spacing: spacing) { a(); b(); c() }
        }
    }

    private func header(_ d: DeckState) -> some View {
        let accent = Theme.deck[deck]
        return row(spacing: 6) {
            Text(deck == 0 ? "A" : "B").font(.title3.bold()).foregroundStyle(accent)
        } _: {
            Text(d.title.isEmpty ? "（空）" : d.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
        } _: {
            HStack(spacing: 6) {
                if d.status == .ready {
                    Text("-" + fmt(d.duration - d.position)).font(.subheadline.monospacedDigit())
                }
                Menu {
                    Button { onImport(false) } label: { Label("只播原曲（不分軌）", systemImage: "play") }
                    Button { onImport(true) } label: {
                        Label(dj.useMac ? "匯入並分軌（Mac 6 軌）" : "匯入並分軌（iPhone 4 軌）", systemImage: "square.stack.3d.up")
                    }
                } label: {
                    Text("匯入").font(.subheadline)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(height: 34)
    }

    @ViewBuilder
    private func ready(_ d: DeckState) -> some View {
        let accent = Theme.deck[deck]
        SeekBar(d: d, accent: accent) { dj.seek(deck, fraction: $0) }.frame(height: 22)
        row(spacing: 6) {
            // Tempo on the outer edge. Tap the readout to go back to 0 %; towards you = faster (CDJ).
            VStack(spacing: 4) {
                Button { dj.setTempo(deck, 1) } label: {
                    VStack(spacing: 0) {
                        Text(d.bpm > 0 ? String(format: "%.1f", d.bpm) : "—").font(.caption.bold().monospacedDigit())
                        Text(String(format: "%+.1f%%", (d.tempo - 1) * 100)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.dim)
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.plain)
                VerticalFader(value: min(1 + range, max(1 - range, d.tempo)), range: (1 - range)...(1 + range),
                              topIsMax: false, centerMark: true) { dj.setTempo(deck, $0) }
                    .accessibilityLabel("Deck \(deck == 0 ? "A" : "B") 速度")
                Button("±\(Int(range * 100))%") {
                    range = range == 0.08 ? 0.16 : range == 0.16 ? 0.5 : 0.08
                    let c = min(1 + range, max(1 - range, d.tempo))
                    if c != d.tempo { dj.setTempo(deck, c) }
                }
                .font(.caption2)
                .buttonStyle(.bordered)
                .frame(height: 30)
            }
            .frame(width: 54)
        } _: {
            JogWheel(deck: deck, scratchMode: scratchMode)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } _: {
            VStack(spacing: 6) {
                ToggleBox(label: scratchMode ? "刮盤" : "微調", on: scratchMode) { scratchMode.toggle() }
                ToggleBox(label: "Keylock", on: d.keylock) { dj.setKeylock(deck, !d.keylock) }
                ToggleBox(label: d.beats.isEmpty ? "SYNC…" : "SYNC", on: d.sync, accent: accent) {
                    if !d.beats.isEmpty { dj.setSync(deck, !d.sync) }
                }
            }
            .frame(width: 74)
        }
        .frame(maxHeight: .infinity)
        if d.mixOnly {
            MixOnlyBar(deck: deck)
        } else {
            HStack(spacing: 5) {
                ForEach(0..<d.stems, id: \.self) { s in StemPad(deck: deck, stem: s).frame(height: 44) }
            }
        }
        LoopRow(deck: deck)
        row(spacing: 8) {
            Button { dj.cue(deck) } label: {
                Text("CUE").font(.headline).foregroundStyle(Theme.cue).frame(maxWidth: .infinity, minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.outline))
            }
        } _: {
            EmptyView()
        } _: {
            Button { dj.togglePlay(deck) } label: {
                Text(d.playing ? "暫停" : "播放").font(.headline).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 14).fill(accent))
            }
        }
        .buttonStyle(.plain)
    }
}

/// Volume faders with level meters, the crossfader, and the lyric of the deck heard.
struct MixerPanel: View {
    @EnvironmentObject var dj: DJModel
    @State private var sheetDeck: Int?

    var body: some View {
        VStack(spacing: 6) {
            lyric
            HStack(spacing: 10) {
                ForEach(0..<2, id: \.self) { i in
                    VStack(spacing: 4) {
                        HStack(spacing: 3) {
                            LevelMeter(peak: dj.decks[i].peak).frame(width: 5)
                            VerticalFader(value: dj.decks[i].volume, range: 0...1, topIsMax: true) { dj.setVolume(i, $0) }
                                .frame(width: 30)
                                .accessibilityLabel("Deck \(i == 0 ? "A" : "B") 音量")
                        }
                        Text(i == 0 ? "A" : "B").font(.caption.bold()).foregroundStyle(Theme.deck[i])
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Slider(value: Binding(get: { dj.crossfader }, set: { dj.setCrossfader($0) }), in: 0...1)
            Button("置中") { dj.setCrossfader(0.5) }.font(.caption).buttonStyle(.bordered)
        }
        .padding(8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
        .sheet(isPresented: Binding(get: { sheetDeck != nil }, set: { if !$0 { sheetDeck = nil } })) {
            if let d = sheetDeck { LyricsSheet(deck: d).environmentObject(dj) }
        }
    }

    /// The line being sung (tap: all the lyrics).
    @ViewBuilder
    private var lyric: some View {
        if let d = dj.onAirDeck, let l = dj.decks[d].lyrics {
            let ms = Int(dj.decks[d].position * 1000)
            let i = l.lineAt(ms)
            (i >= 0 && !l.lines[i].text.isEmpty
                ? karaokeText(l.sungPieces(i, ms: ms), rest: Theme.dim, sung: Theme.deck[d])
                : Text("♪").foregroundColor(Theme.dim))
                .font(.caption.bold())
                .lineLimit(3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(Rectangle())
                .onTapGesture { sheetDeck = d }
        } else {
            Text("混音").font(.caption).foregroundStyle(Theme.dim).frame(minHeight: 20)
        }
    }
}

struct LevelMeter: View {
    let peak: Float

    var body: some View {
        GeometryReader { g in
            let h = g.size.height * CGFloat(min(1, max(0, peak)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(Theme.ink)
                RoundedRectangle(cornerRadius: 3).fill(peak > 0.95 ? Color.red : Theme.stems[2]).frame(height: h)
            }
        }
    }
}

/// Vertical fader: drag or tap. `topIsMax` = false puts the maximum at the bottom (CDJ pitch fader).
struct VerticalFader: View {
    let value: Float
    let range: ClosedRange<Float>
    let topIsMax: Bool
    var centerMark = false
    let onChange: (Float) -> Void

    var body: some View {
        GeometryReader { g in
            let h = max(1, g.size.height)
            let span = range.upperBound - range.lowerBound
            let t = span > 0 ? CGFloat((value - range.lowerBound) / span) : 0.5
            let frac = topIsMax ? 1 - t : t
            let thumb = min(40, h / 3)
            let y = min(max(frac * h, thumb / 2), h - thumb / 2)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 12).fill(Theme.ink)
                Rectangle().fill(Theme.raised).frame(width: 3, height: max(0, h - 24)).offset(y: 12)
                if centerMark {
                    Rectangle().fill(Theme.outline).frame(height: 2).padding(.horizontal, 6).offset(y: h / 2 - 1)
                }
                RoundedRectangle(cornerRadius: 10).fill(Theme.text).frame(height: thumb).padding(.horizontal, 3)
                    .offset(y: y - thumb / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { e in
                let f = min(1, max(0, e.location.y / h))
                let tt = topIsMax ? 1 - f : f
                onChange(range.lowerBound + Float(tt) * span)
            })
        }
    }
}

/// The platter. Scratch: the record follows the hand (finger resting = standing
/// still); 微調: turning bends the tempo a little to nudge the beat.
struct JogWheel: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int
    let scratchMode: Bool
    @State private var touching = false
    @State private var lastAngle: Double = 0
    @State private var lastTime = Date()
    @State private var velocity: Double = 0
    /// One turn = 1.8 s of audio (33 1/3 rpm), like a real record.
    private static let secondsPerTurn = 1.8
    private static let idle = Timer.publish(every: 0.04, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let accent = Theme.deck[deck]
            let angle = (dj.decks[deck].position / Self.secondsPerTurn * 360).truncatingRemainder(dividingBy: 360)
            Canvas { ctx, _ in
                let r = side / 2
                func disc(_ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius)) }
                ctx.fill(disc(r), with: .color(Theme.raised))
                if touching { ctx.stroke(disc(r - 2), with: .color(accent), lineWidth: 4) }
                let platter = r * 0.9
                ctx.fill(disc(platter), with: .color(Theme.ink))
                var groove = platter * 0.95
                while groove > platter * 0.4 {
                    ctx.stroke(disc(groove), with: .color(Color.white.opacity(0.06)), lineWidth: 1)
                    groove -= platter * 0.08
                }
                var m = ctx
                m.translateBy(x: c.x, y: c.y)
                m.rotate(by: .degrees(angle))
                m.fill(Path(roundedRect: CGRect(x: -2.5, y: -platter + 5, width: 5, height: platter * 0.22), cornerRadius: 2.5),
                       with: .color(Theme.text))
                ctx.fill(disc(platter * 0.32), with: .color(accent))
                ctx.fill(disc(platter * 0.04), with: .color(Theme.ink))
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { e in
                    let a = atan2(e.location.y - c.y, e.location.x - c.x)
                    let now = Date()
                    guard touching else {
                        touching = true
                        lastAngle = a
                        lastTime = now
                        velocity = 0
                        if scratchMode { dj.scratchStart(deck) }
                        return
                    }
                    var da = a - lastAngle
                    if da > .pi { da -= 2 * .pi }
                    if da < -.pi { da += 2 * .pi }
                    let dt = max(0.001, now.timeIntervalSince(lastTime))
                    // clockwise = forwards; one turn = secondsPerTurn of audio
                    velocity = 0.5 * velocity + 0.5 * (da / (2 * .pi) * Self.secondsPerTurn / dt)
                    if scratchMode { dj.scratchVelocity(deck, Float(velocity)) }
                    else { dj.bend(deck, Float(1 + min(0.15, max(-0.15, velocity * 0.05)))) }
                    lastAngle = a
                    lastTime = now
                }
                .onEnded { _ in
                    touching = false
                    if scratchMode { dj.scratchEnd(deck) } else { dj.bend(deck, 1) }
                })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Deck \(deck == 0 ? "A" : "B") 轉盤")
        .onReceive(Self.idle) { now in
            // finger resting: the record stands still / no nudge
            guard touching, now.timeIntervalSince(lastTime) > 0.04 else { return }
            velocity = 0
            if scratchMode { dj.scratchVelocity(deck, 0) } else { dj.bend(deck, 1) }
        }
    }
}
