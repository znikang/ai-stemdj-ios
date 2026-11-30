import SwiftUI
import UIKit

/// Stem icons drawn on a 24×24 grid (same drawings as the Android app):
/// drums, bass clef, notes, mic, guitar, piano.
struct StemIcon: View {
    let stem: Int
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let u = min(size.width, size.height) / 24
            ctx.translateBy(x: (size.width - 24 * u) / 2, y: (size.height - 24 * u) / 2)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * u, y: y * u) }
            let w = 1.8 * u
            func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ lw: CGFloat = 1.8) {
                var path = Path(); path.move(to: p(x1, y1)); path.addLine(to: p(x2, y2))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lw * u, lineCap: .round))
            }
            func oval(_ l: CGFloat, _ t: CGFloat, _ r: CGFloat, _ b: CGFloat, fill: Bool = false) {
                let path = Path(ellipseIn: CGRect(x: l * u, y: t * u, width: (r - l) * u, height: (b - t) * u))
                if fill { ctx.fill(path, with: .color(color)) } else { ctx.stroke(path, with: .color(color), lineWidth: w) }
            }
            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, fill: Bool = false) { oval(x - r, y - r, x + r, y + r, fill: fill) }
            func curve(_ pts: [(CGFloat, CGFloat)]) {  // move + cubic segments of 3 points
                var path = Path(); path.move(to: p(pts[0].0, pts[0].1))
                var i = 1
                while i + 2 < pts.count {
                    path.addCurve(to: p(pts[i + 2].0, pts[i + 2].1), control1: p(pts[i].0, pts[i].1), control2: p(pts[i + 1].0, pts[i + 1].1))
                    i += 3
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
            switch stem {
            case 0:  // snare + sticks
                oval(4, 10, 20, 14); line(4, 12, 4, 18); line(20, 12, 20, 18)
                curve([(4, 18), (4, 21), (20, 21), (20, 18)])
                line(7, 9, 14, 2.5); line(17, 9, 10, 2.5)
            case 1:  // bass clef
                circle(6.5, 8.5, 1.8, fill: true)
                curve([(5, 8.5), (5, 3.5), (16, 2.5), (16, 9), (16, 14.5), (11, 18.5), (5, 21)])
                circle(19.5, 6.5, 1.3, fill: true); circle(19.5, 11.5, 1.3, fill: true)
            case 2:  // beamed notes
                oval(4, 15.5, 9.5, 19.5, fill: true); oval(14, 13.5, 19.5, 17.5, fill: true)
                line(9.2, 17.5, 9.2, 5); line(19.2, 15.5, 19.2, 3); line(9.2, 5, 19.2, 3, 2.6)
            case 3:  // mic
                ctx.stroke(Path(roundedRect: CGRect(x: 9 * u, y: 2 * u, width: 6 * u, height: 11 * u), cornerRadius: 3 * u),
                           with: .color(color), lineWidth: w)
                curve([(6, 10), (6, 18), (18, 18), (18, 10)])
                line(12, 16, 12, 20.5); line(8.5, 20.5, 15.5, 20.5)
            case 4:  // guitar
                circle(9.5, 16, 5); circle(13, 11, 3.4); circle(10.6, 14.6, 1.3, fill: true)
                line(15.2, 8.8, 20.5, 3.5, 2.2); line(19.5, 2.5, 21.5, 4.5, 2.4)
            default:  // piano
                ctx.stroke(Path(roundedRect: CGRect(x: 3 * u, y: 5 * u, width: 18 * u, height: 14 * u), cornerRadius: 1.5 * u),
                           with: .color(color), lineWidth: w)
                for x: CGFloat in [7.5, 12, 16.5] {
                    line(x, 13, x, 19, 1.4)
                    ctx.fill(Path(CGRect(x: (x - 1.3) * u, y: 5 * u, width: 2.6 * u, height: 8 * u)), with: .color(color))
                }
            }
        }
        .accessibilityLabel(kStemLabels[min(stem, 5)])
    }
}

/// Stem pad: tap = mute / unmute, long-press = solo (white frame + S badge).
struct StemPad: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int
    let stem: Int

    var body: some View {
        let d = dj.decks[deck]
        let on = !d.muted[stem]
        let solo = d.solo[stem]
        let color = Theme.stems[stem]
        RoundedRectangle(cornerRadius: 12)
            .fill(on ? color : color.opacity(0.18))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(solo ? .white : color.opacity(on ? 0 : 0.7), lineWidth: solo ? 3 : 1))
            .overlay(StemIcon(stem: stem, color: on ? Theme.ink : color).frame(width: 26, height: 26))
            .overlay(alignment: .topTrailing) {
                if solo {
                    Text("S").font(.caption2.bold()).foregroundStyle(Theme.ink)
                        .frame(width: 16, height: 16).background(Circle().fill(.white)).padding(3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { dj.toggleMute(deck, stem) }
            .onLongPressGesture(minimumDuration: 0.35) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                dj.toggleSolo(deck, stem)
            }
    }
}

/// Progress bar you tap or drag along; bar lines from the beat grid, CUE in orange.
struct SeekBar: View {
    let d: DeckState
    let accent: Color
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let f = d.duration > 0 ? min(1, max(0, d.position / d.duration)) : 0
                let barH = size.height * 0.45
                let top = (size.height - barH) / 2
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: top, width: size.width, height: barH), cornerRadius: barH / 2), with: .color(Theme.raised))
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: top, width: size.width * f, height: barH), cornerRadius: barH / 2), with: .color(accent.opacity(0.8)))
                if d.duration > 0 {
                    var k = d.downbeat
                    while k < d.beats.count {
                        let x = size.width * d.beats[k] / d.duration
                        let phrase = ((k - d.downbeat) / 4) % 4 == 0
                        ctx.fill(Path(CGRect(x: x, y: top - 2, width: phrase ? 1.5 : 0.75, height: barH + 4)),
                                 with: .color(.white.opacity(phrase ? 0.35 : 0.12)))
                        k += 4
                    }
                    if d.cue > 0 {
                        let x = size.width * d.cue / d.duration
                        ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.cue))
                    }
                }
                if d.duration > 0, d.loopStart >= 0, d.loopEnd > d.loopStart {  // loop region
                    let x0 = size.width * d.loopStart / d.duration, x1 = size.width * d.loopEnd / d.duration
                    let green = Color(red: 0.19, green: 0.64, blue: 0.42)
                    ctx.fill(Path(CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height)), with: .color(green.opacity(0.35)))
                    ctx.fill(Path(CGRect(x: x0, y: 0, width: 2, height: size.height)), with: .color(green))
                    ctx.fill(Path(CGRect(x: x1 - 2, y: 0, width: 2, height: size.height)), with: .color(green))
                }
                ctx.fill(Path(CGRect(x: size.width * f - 1.5, y: 0, width: 3, height: size.height)), with: .color(.white))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                onSeek(min(1, max(0, g.location.x / max(1, geo.size.width))))
            })
        }
        .accessibilityLabel("播放位置")
    }
}

/// LOOP: 1 beat … 16 bars from the beat nearest the playhead, on the beat grid.
/// Another size resizes the loop; the lit one again (or ✕) exits.
struct LoopRow: View {
    @EnvironmentObject var dj: DJModel
    let deck: Int
    private static let sizes: [(Int, String)] = [(1, "1拍"), (2, "½"), (4, "1"), (8, "2"), (16, "4"), (32, "8"), (64, "16")]

    var body: some View {
        let d = dj.decks[deck]
        let on = d.loopStart >= 0
        HStack(spacing: 5) {
            VStack(spacing: 0) {
                Text("LOOP").font(.caption2.bold()).foregroundStyle(on ? Theme.deck[deck] : Theme.dim)
                Text("小節").font(.caption2).foregroundStyle(Theme.dim)
            }
            .frame(width: 34)
            ForEach(Self.sizes, id: \.0) { beats, label in
                ToggleBox(label: label, on: on && d.loopBeats == beats, accent: Theme.deck[deck]) { dj.loop(deck, beats: beats) }
            }
            if on {
                ToggleBox(label: "✕", on: false) { dj.exitLoop(deck) }.frame(width: 40)
            }
        }
    }
}

/// Big on/off button (44 pt tall).
struct ToggleBox: View {
    let label: String
    let on: Bool
    var accent: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(on ? (accent != nil ? Theme.ink : Theme.text) : Theme.dim)
                .background(RoundedRectangle(cornerRadius: 12).fill(on ? (accent ?? Theme.raised) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? .clear : Theme.outline))
        }
        .buttonStyle(.plain)
    }
}
