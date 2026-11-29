import MediaPlayer

/// Lock screen / Control Center / Dynamic Island "now playing": the deck the
/// audience hears, with play / pause from there.
@MainActor
final class NowPlaying {
    private weak var dj: DJModel?
    private var shown: (title: String, playing: Bool, second: Int)?

    init(_ dj: DJModel) {
        self.dj = dj
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.command { $0.setPlaying($1, true) } ?? .commandFailed }
        c.pauseCommand.addTarget { [weak self] _ in self?.command { $0.setPlaying($1, false) } ?? .commandFailed }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.command { $0.togglePlay($1) } ?? .commandFailed }
        for cmd in [c.nextTrackCommand, c.previousTrackCommand, c.skipForwardCommand, c.skipBackwardCommand] { cmd.isEnabled = false }
    }

    private func command(_ f: (DJModel, Int) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let dj, let d = dj.onAirDeck ?? (0..<2).first(where: { dj.decks[$0].status == .ready }) else { return .noActionableNowPlayingItem }
        f(dj, d)
        return .success
    }

    /// Called from the playback poll; only pushes changes (about once a second).
    func update() {
        guard let dj else { return }
        guard let d = dj.onAirDeck else {
            if shown != nil { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; shown = nil }
            return
        }
        let s = dj.decks[d]
        let sec = Int(s.position)
        if let sh = shown, sh.title == s.title, sh.playing == s.playing, abs(sh.second - sec) < 5 { return }
        shown = (s.title, s.playing, sec)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title,
            MPMediaItemPropertyArtist: "StemDJ · Deck \(d == 0 ? "A" : "B")",
            MPMediaItemPropertyPlaybackDuration: s.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: s.position,
            MPNowPlayingInfoPropertyPlaybackRate: s.playing ? Double(s.tempo) : 0.0,
        ]
        if let l = s.lyrics, !l.artistName.isEmpty { info[MPMediaItemPropertyArtist] = l.artistName }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = s.playing ? .playing : .paused
    }
}
