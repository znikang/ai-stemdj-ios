import SwiftUI

/// A small "now playing" bar above the tab bar on the other tabs (like a music
/// player): both decks' title, progress and play / pause; tap to go to DJ.
struct MiniPlayer: View {
    @EnvironmentObject var dj: DJModel
    let open: () -> Void

    var body: some View {
        let ready = (0..<2).filter { dj.decks[$0].status == .ready }
        if !ready.isEmpty {
            VStack(spacing: 6) {
                ForEach(ready, id: \.self) { d in row(d) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.outline.opacity(0.6)))
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
        }
    }

    private func row(_ d: Int) -> some View {
        let s = dj.decks[d]
        let f = s.duration > 0 ? min(1, max(0, s.position / s.duration)) : 0
        return HStack(spacing: 10) {
            Text(d == 0 ? "A" : "B").font(.headline).foregroundStyle(Theme.deck[d]).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.title).font(.subheadline).lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.raised)
                        Capsule().fill(Theme.deck[d]).frame(width: g.size.width * f)
                    }
                }
                .frame(height: 3)
            }
            Text("-" + fmt(s.duration - s.position)).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
            Button { dj.togglePlay(d) } label: {
                Image(systemName: s.playing ? "pause.fill" : "play.fill")
                    .font(.title3).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
        }
    }
}

extension View {
    /// Mini player above the tab bar (not on the DJ tab itself).
    func miniPlayer(open: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom) { MiniPlayer(open: open) }
    }
}
