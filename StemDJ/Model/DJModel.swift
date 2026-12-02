import Foundation
import SwiftUI
import UIKit

enum DeckStatus: Equatable { case empty, loading, ready, error(String) }

struct DeckState: Equatable {
    var status: DeckStatus = .empty
    var key: String?
    var title = ""
    var position: Double = 0
    var duration: Double = 0
    var playing = false
    var peak: Float = 0
    var muted = [Bool](repeating: false, count: 6)
    var solo = [Bool](repeating: false, count: 6)
    var volume: Float = 1
    var tempo: Float = 1
    var keylock = true
    var cue: Double = 0
    var beats: [Double] = []
    var downbeat = 0
    var bpm: Float = 0
    var sync = false
    var loopStart: Double = -1   // loop playing now (s), -1 = none
    var loopEnd: Double = -1
    var loopBeats = 0            // size chosen in the LOOP row (beats)
    var lyrics: SongLyrics?
    var lyricsStatus = ""
    var stems = 6
    /// Playing the original file until the stems exist.
    var mixOnly = false
    var stemsReady = false   // separated while the original played: tap to switch
    var sepError: String?
    var source: URL?         // the imported file (for 「分軌」 later)
}

/// A song on its way through the Mac.
struct MacJob: Identifiable, Equatable {
    var id: String  // file name while uploading, then the song key
    var title: String
    var stage: String
    var progress: Double
    var done = false
    var error: String?
}

/// App state: two decks on the shared C++ engine, the library and the Mac link.
@MainActor
final class DJModel: ObservableObject {
    @Published var decks = [DeckState(), DeckState()]
    @Published var crossfader: Float = 0.5
    @Published private(set) var songs: [Song] = []
    @Published private(set) var jobs: [MacJob] = []

    let audio = AudioEngine()
    let store = SongStore()
    let mac = MacClient()
    let local = LocalSeparator()
    let lyricsService = LyricsService()
    /// After separating on the iPhone, time the lyrics to the vocals (SenseVoice).
    @Published var autoLyrics: Bool = UserDefaults.standard.object(forKey: "autoLyrics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoLyrics, forKey: "autoLyrics") }
    }
    /// Where new songs are separated: Mac (6 stems) or this iPhone (4 stems).
    @Published var useMac: Bool = UserDefaults.standard.object(forKey: "useMac") as? Bool ?? false {
        didSet { UserDefaults.standard.set(useMac, forKey: "useMac") }
    }
    /// Separate as soon as a song is imported (it plays as-is meanwhile).
    @Published var autoSeparate: Bool = UserDefaults.standard.object(forKey: "autoSeparate") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSeparate, forKey: "autoSeparate") }
    }
    @Published var useCoreML: Bool = UserDefaults.standard.object(forKey: "useCoreML") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useCoreML, forKey: "useCoreML") }
    }
    private var h: OpaquePointer { audio.handle }
    private var timer: Timer?
    private lazy var nowPlaying = NowPlaying(self)
    private var tick = 0

    init() {
        for d in 0..<2 { sdj_set_keylock(h, Int32(d), true) }
        songs = store.list()
        mac.startDiscovery()
        compressOldSongs()
        // Playback state ~30x/s.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func poll() {
        var buf = [Float](repeating: 0, count: 9)
        tick += 1
        for d in 0..<2 {
            sdj_deck_state(h, Int32(d), &buf)
            var s = decks[d]
            s.position = Double(buf[0])
            s.duration = Double(buf[1])
            s.playing = buf[2] > 0.5
            s.peak = buf[3]
            s.bpm = buf[5]
            s.loopStart = Double(buf[7])
            s.loopEnd = Double(buf[8])
            if s.loopStart < 0 { s.loopBeats = 0 }
            // SYNC moved the speed: show it on the tempo fader.
            if tick % 15 == 0 && s.sync && abs(buf[6] - 1) > 0.004 {
                s.tempo = min(1.5, max(0.5, s.tempo * buf[6]))
                sdj_set_rate(h, Int32(d), s.tempo)
            }
            if s != decks[d] { decks[d] = s }
        }
        // Screen stays on while a deck plays (no auto-lock mid-set). Audio keeps
        // playing in the background anyway (audio background mode).
        let anyPlaying = decks.contains { $0.playing }
        if UIApplication.shared.isIdleTimerDisabled != anyPlaying { UIApplication.shared.isIdleTimerDisabled = anyPlaying }
        if tick % 10 == 0 { nowPlaying.update() }
        if tick % 30 == 0 { sdj_collect_garbage(h) }
    }

    // MARK: - library

    func refreshLibrary() { songs = store.list() }

    /// Songs from before compressed storage (WAVs): encoded to AAC one by one in the
    /// background, a little after start; songs being separated are left alone.
    private func compressOldSongs() {
        let store = self.store
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            let busy = Set(localQueue.map(\.1) + Array(macTasks.keys) + [localCurrent].compactMap { $0 })
            let keys = store.keysWithWavs().filter { !busy.contains($0) }
            guard !keys.isEmpty else { return }
            await Task.detached(priority: .background) {
                for k in keys { store.compress(k) }
            }.value
            refreshLibrary()
            flash("已把 \(keys.count) 首歌改存成壓縮檔（省空間）")
        }
    }

    /// Decodes [files] (any format) one at a time into an engine track; the drums'
    /// (or the original's) beats are worked out on the way if not known yet.
    /// Blocking: call off the main thread. Returns the track, or throws.
    nonisolated static func decodeTrack(_ files: [URL], store: SongStore, key: String, mix: Bool) throws -> (OpaquePointer, BeatFile?) {
        guard let t = sdj_track_new(Int32(files.count), 44_100) else { throw LocalSeparator.SepError.message("記憶體不足") }
        var beats = store.cachedBeats(key, mix: mix)
        do {
            for (i, url) in files.enumerated() {
                let a = try LocalSeparator.decode(url)
                if i == 0 && beats == nil { beats = store.analyzeBeats(key, mix: mix, a) }
                a.left.withUnsafeBufferPointer { l in
                    a.right.withUnsafeBufferPointer { r in
                        sdj_track_set(t, Int32(i), l.baseAddress, r.baseAddress, Int64(min(l.count, r.count)))
                    }
                }
            }
        } catch {
            sdj_track_free(t)
            throw error
        }
        return (t, beats)
    }

    func delete(_ song: Song) {
        for d in 0..<2 where decks[d].key == song.key {
            sdj_set_playing(h, Int32(d), false)
            decks[d] = DeckState()
        }
        store.delete(song.key)
        refreshLibrary()
    }

    /// A picked audio file: already separated -> load it; else send it to the Mac.
    func importFile(_ url: URL, toDeck deck: Int?, separate wantStems: Bool? = nil) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Copy into tmp: the picked file may vanish (iCloud, other apps).
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let local = tmp.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: local) } catch {
            flash("讀不了這個檔案：\(error.localizedDescription)")
            return
        }
        let title = url.deletingPathExtension().lastPathComponent
        guard let key = SongStore.fileKey(local) else { return }
        store.keepSource(local, key)  // kept compressed as picked: plays before the stems exist
        if store.hasStems(key), let song = songs.first(where: { $0.key == key }) {
            if let deck { load(song, to: deck) }
            return
        }
        guard let deck else {  // from the library: just separate
            separate(file: local, key: key, title: title, deck: nil)
            return
        }
        // Play the original right away; separate in the background (or on 「分軌」).
        playMix(deck: deck, file: local, key: key, title: title)
        if wantStems ?? autoSeparate { separate(file: local, key: key, title: title, deck: deck) }
    }

    private func separate(file: URL, key: String, title: String, deck: Int?) {
        if useMac {
            separateOnMac(file: file, key: key, title: title, deck: deck)
        } else {
            separateHere(file: file, key: key, title: title, deck: deck)
        }
    }

    /// htdemucs on this iPhone (4 stems). One song at a time.
    private var localBusy = false
    private var localQueue: [(URL, String, String, Int?)] = []
    private var localCurrent: String?        // key being separated on the iPhone
    private var stopping: Set<String> = []   // keys the user stopped (their errors are not failures)
    /// Mac separations started from here: key -> task, and the Mac's job id once uploaded.
    private var macTasks: [String: Task<Void, Never>] = [:]
    private var macJobIds: [String: String] = [:]

    private func separateHere(file: URL, key: String, title: String, deck: Int?) {
        setJob(MacJob(id: key, title: title, stage: localBusy ? "排隊中" : "準備", progress: 0))
        if let deck, !(decks[deck].key == key && decks[deck].mixOnly) {
            sdj_set_playing(h, Int32(deck), false)
            decks[deck] = DeckState(status: .loading, key: key, title: title)
        }
        localQueue.append((file, key, title, deck))
        runLocalQueue()
    }

    private func runLocalQueue() {
        guard !localBusy, !localQueue.isEmpty else { return }
        localBusy = true
        let (file, key, title, deck) = localQueue.removeFirst()
        localCurrent = key
        let sep = local
        let outDir = store.dir(key)
        let coreML = useCoreML
        Task {
            do {
                if !sep.modelReady {
                    try await sep.downloadModel { p in
                        Task { @MainActor in self.setJob(MacJob(id: key, title: title, stage: "第一次：下載分軌模型", progress: p)) }
                    }
                }
                let t0 = Date()
                try await Task.detached(priority: .userInitiated) {
                    try sep.separate(file: file, outDir: outDir, useCoreML: coreML) { stage, p in
                        Task { @MainActor in self.setJob(MacJob(id: key, title: title, stage: stage, progress: p)) }
                    }
                }.value
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                // Kept compressed: beats of the drums while it is a WAV, then the four stems -> AAC.
                setJob(MacJob(id: key, title: title, stage: "壓縮存檔", progress: 1))
                let songStore = self.store
                await Task.detached(priority: .userInitiated) {
                    _ = songStore.beats(key)
                    songStore.compress(key)
                }.value
                let song = Song(key: key, title: title, engine: "iphone")
                store.save(song)
                if localQueue.isEmpty {
                    // Give the memory back before SenseVoice (iOS limits each app).
                    await Task.detached { sep.unload() }.value
                }
                if autoLyrics { timeLyrics(key: key, title: title) }
                let secs = Int(Date().timeIntervalSince(t0))
                setJob(MacJob(id: key, title: title, stage: "完成（\(secs / 60):\(String(format: "%02d", secs % 60))），已加入曲庫", progress: 1, done: true))
                refreshLibrary()
                if let deck { stemsArrived(deck, song) }
            } catch {
                if stopping.remove(key) != nil {
                    stopped(key, title: title)
                } else {
                    setJob(MacJob(id: key, title: title, stage: "失敗", progress: 0, error: error.localizedDescription))
                    if let deck { separationFailed(deck, key, error.localizedDescription) }
                }
            }
            localCurrent = nil
            localBusy = false
            runLocalQueue()
        }
    }

    /// Stops a song's separation: out of the queue if it is waiting, cancelled if it runs
    /// (here or on the Mac). A deck playing its original keeps playing.
    func stopSeparation(key: String) {
        let title = jobs.first { $0.id == key }?.title ?? ""
        if let i = localQueue.firstIndex(where: { $0.1 == key }) {
            localQueue.remove(at: i)
            stopped(key, title: title)
        } else if localCurrent == key {
            stopping.insert(key)
            local.cancel()
        } else if let t = macTasks.removeValue(forKey: key) {
            t.cancel()
            if let id = macJobIds.removeValue(forKey: key) { Task { try? await mac.cancelJob(id: id) } }
            stopped(key, title: title)
        }
    }

    func stopSeparation(deck: Int) {
        if let key = decks[deck].key { stopSeparation(key: key) }
    }

    /// Stops everything: the running song, the queue and the Mac jobs started from here.
    func stopAllSeparations() {
        for key in localQueue.map(\.1) + Array(macTasks.keys) { stopSeparation(key: key) }
        if let k = localCurrent { stopSeparation(key: k) }
    }

    private func stopped(_ key: String, title: String) {
        setJob(MacJob(id: key, title: title, stage: "已停止", progress: 0, done: true))
        for d in 0..<2 where decks[d].key == key {
            if decks[d].mixOnly { decks[d].sepError = nil }
            else if case .loading = decks[d].status { sdj_set_playing(h, Int32(d), false); decks[d] = DeckState() }
        }
    }

    /// Stops a song in the Mac's queue (or the one it is separating).
    func stopMacSong(_ s: MacSong) {
        Task {
            try? await mac.cancelJob(id: s.id)
            refreshMacSongs()
        }
    }

    private func separateOnMac(file: URL, key: String, title: String, deck: Int?) {
        setJob(MacJob(id: key, title: title, stage: "準備上傳", progress: 0))
        if let deck, !(decks[deck].key == key && decks[deck].mixOnly) {
            sdj_set_playing(h, Int32(deck), false)
            decks[deck] = DeckState(status: .loading, key: key, title: title)
        }
        macTasks[key]?.cancel()
        macTasks[key] = Task {
            defer { if !Task.isCancelled { macTasks[key] = nil; macJobIds[key] = nil } }
            do {
                let macId = try await mac.separate(file: file, title: title, outDir: store.dir(key),
                                                   onJobId: { self.macJobIds[key] = $0 }) { stage, p in
                    guard self.macTasks[key] != nil else { return }  // stopped
                    self.setJob(MacJob(id: key, title: title, stage: stage, progress: p))
                }
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                let songStore = self.store
                await Task.detached(priority: .userInitiated) { songStore.compress(key) }.value  // only an older Mac sends WAVs
                var song = Song(key: key, title: title, engine: "mac")
                song.macId = macId
                store.save(song)
                setJob(MacJob(id: key, title: title, stage: "完成，已加入曲庫", progress: 1, done: true))
                refreshLibrary()
                if let deck { stemsArrived(deck, song) }
                pollMacLyrics(key: key, macId: macId)
            } catch {
                if Task.isCancelled { return }  // stopped: stopSeparation already tidied up
                setJob(MacJob(id: key, title: title, stage: "失敗", progress: 0, error: error.localizedDescription))
                if let deck, decks[deck].key == key { separationFailed(deck, key, error.localizedDescription) }
            }
        }
    }

    // MARK: - original first

    /// Decodes the picked file (kept as source.<ext>) and puts it on the deck as one track.
    private func playMix(deck: Int, file: URL, key: String, title: String) {
        let d = Int32(deck)
        sdj_set_playing(h, d, false)
        var s = DeckState(status: .loading, key: key, title: title)
        s.keylock = decks[deck].keylock
        s.source = file
        decks[deck] = s
        let original = self.store.originalURL(key) ?? file
        let store = self.store
        let handle = h
        Task.detached(priority: .userInitiated) {
            var err: String?
            var found: BeatFile?
            do {
                let (track, b) = try DJModel.decodeTrack([original], store: store, key: key, mix: true)
                found = b
                err = sdj_track_load(handle, d, track).map { String(cString: $0) }
            } catch {
                err = error.localizedDescription
            }
            let loadError = err  // immutable copies for the main actor
            let beats = loadError == nil ? found : nil
            await MainActor.run { [weak self] in
                guard let self, self.decks[deck].key == key else { return }
                if let loadError { self.decks[deck].status = .error(loadError); return }
                for st in 0..<6 {
                    sdj_set_stem_mute(handle, d, Int32(st), false)
                    sdj_set_stem_solo(handle, d, Int32(st), false)
                }
                sdj_set_rate(handle, d, 1)
                sdj_set_sync(handle, d, false)
                sdj_set_keylock(handle, d, self.decks[deck].keylock)
                if let b = beats { b.beats.withUnsafeBufferPointer { sdj_set_beat_grid(handle, d, $0.baseAddress, Int32($0.count), Int32(b.downbeat)) } }
                self.decks[deck].status = .ready
                self.decks[deck].mixOnly = true
                self.decks[deck].stems = 1
                self.decks[deck].beats = beats?.beats ?? []
                self.decks[deck].downbeat = beats?.downbeat ?? 0
            }
        }
    }

    /// 「分軌」 on a deck playing the original.
    func separateDeck(_ deck: Int) {
        let s = decks[deck]
        guard let key = s.key, let file = s.source else { return }
        decks[deck].sepError = nil
        separate(file: file, key: key, title: s.title, deck: deck)
    }

    private func stemsArrived(_ deck: Int, _ song: Song) {
        guard decks[deck].key == song.key else { return }
        if !decks[deck].mixOnly { load(song, to: deck); return }
        if decks[deck].playing { decks[deck].stemsReady = true }
        else { load(song, to: deck, resumeAt: decks[deck].position, resume: false) }
    }

    private func separationFailed(_ deck: Int, _ key: String, _ message: String) {
        guard decks[deck].key == key else { return }
        if decks[deck].mixOnly { decks[deck].sepError = message } else { decks[deck].status = .error(message) }
    }

    /// Swap the original for the stems at the same place.
    func switchToStems(_ deck: Int) {
        guard let key = decks[deck].key, let song = songs.first(where: { $0.key == key }) else { return }
        load(song, to: deck, resumeAt: decks[deck].position, resume: decks[deck].playing)
    }

    private func setJob(_ j: MacJob) {
        if let i = jobs.firstIndex(where: { $0.id == j.id }) { jobs[i] = j } else { jobs.insert(j, at: 0) }
    }

    // MARK: - the Mac's library (download without uploading)

    @Published private(set) var macSongs: [MacSong] = []
    @Published private(set) var macSongsStatus = ""

    /// Mac ids of songs already on this iPhone.
    var onPhone: Set<String> { Set(songs.compactMap { $0.macId }) }

    func refreshMacSongs() {
        macSongsStatus = "讀取 Mac 曲庫…"
        Task {
            do {
                macSongs = try await mac.listSongs()
                macSongsStatus = macSongs.isEmpty ? "Mac 的曲庫是空的（把歌拖進 Mac 版 StemDJ）" : ""
            } catch {
                macSongsStatus = "讀不到 Mac 曲庫：\(error.localizedDescription)"
            }
        }
    }

    func downloadFromMac(_ s: MacSong) {
        // Same key as the Mac (it's the file hash): a song is never in the library twice.
        let key = s.id
        setJob(MacJob(id: key, title: s.title, stage: "準備下載", progress: 0))
        Task {
            do {
                try await mac.download(id: s.id, outDir: store.dir(key)) { stage, p in
                    self.setJob(MacJob(id: key, title: s.title, stage: stage, progress: p))
                }
                let songStore = self.store
                await Task.detached(priority: .userInitiated) { songStore.compress(key) }.value  // only an older Mac sends WAVs
                var song = Song(key: key, title: s.title, engine: "mac")
                song.bpm = s.bpm
                song.macId = s.id
                store.save(song)
                setJob(MacJob(id: key, title: s.title, stage: "已下載到 iPhone 曲庫", progress: 1, done: true))
                refreshLibrary()
                pollMacLyrics(key: key, macId: s.id)
            } catch {
                setJob(MacJob(id: key, title: s.title, stage: "失敗", progress: 0, error: error.localizedDescription))
            }
        }
    }

    func requestMacSeparate(_ s: MacSong) {
        Task {
            try? await mac.requestSeparate(id: s.id)
            refreshMacSongs()
        }
    }

    /// Where the file picker's result goes. One picker for the whole app:
    /// SwiftUI only presents one .fileImporter per window (a second one, e.g. in
    /// another tab, silently does nothing).
    /// `separate`: split after loading (false = just play the original; 「分軌」 later).
    enum ImportTarget: Equatable { case deck(Int, separate: Bool), library }
    /// Kept apart from `showPicker`: SwiftUI may clear isPresented before it
    /// calls the completion handler.
    private(set) var importing: ImportTarget?
    @Published var showPicker = false

    func pick(_ target: ImportTarget) {
        importing = target
        showPicker = true
    }

    func handlePicked(_ urls: [URL]) {
        guard let target = importing else { return }
        importing = nil
        switch target {
        case .deck(let d, let sep): if let u = urls.first { importFile(u, toDeck: d, separate: sep) }
        case .library: for u in urls { importFile(u, toDeck: nil) }
        }
    }

    @Published var message: String?
    func flash(_ m: String) { message = m }

    // MARK: - decks

    func load(_ song: Song, to deck: Int, resumeAt: Double? = nil, resume: Bool = false) {
        let d = Int32(deck)
        let keepTempo: Float = resumeAt != nil ? decks[deck].tempo : 1
        let keepLyrics = resumeAt != nil ? decks[deck].lyrics : nil
        // Switching the original for the stems mid-loop: keep looping.
        let keepLoop = resumeAt != nil && decks[deck].loopStart >= 0 ? (decks[deck].loopStart, decks[deck].loopEnd) : nil
        let t0 = Date()
        if resumeAt == nil {
            sdj_set_playing(h, d, false)
            var s = DeckState(status: .loading, key: song.key, title: song.title)
            s.keylock = decks[deck].keylock
            s.stems = song.stems
            decks[deck] = s
        }
        let files = store.stemURLs(song.key)
        let store = self.store
        let handle = h
        Task.detached(priority: .userInitiated) {
            // Decode (stems are kept compressed: ~2–3 s for 6) and beats off the main thread.
            var loadError: String?
            var found: BeatFile?
            do {
                let (track, b) = try DJModel.decodeTrack(files, store: store, key: song.key, mix: false)
                found = b
                loadError = sdj_track_load(handle, d, track).map { String(cString: $0) }
            } catch {
                loadError = error.localizedDescription
            }
            let err = loadError
            let beats = err == nil ? found : nil
            let lyrics = (try? Data(contentsOf: store.dir(song.key).appendingPathComponent("lyrics.json")))
                .flatMap { try? JSONDecoder().decode(SongLyrics.self, from: $0) }
            await MainActor.run { [weak self] in
                guard let self, self.decks[deck].key == song.key else { return }
                if let err { self.decks[deck].status = .error(err); return }
                for st in 0..<6 {
                    sdj_set_stem_mute(handle, d, Int32(st), false)
                    sdj_set_stem_solo(handle, d, Int32(st), false)
                }
                sdj_set_rate(handle, d, keepTempo)
                sdj_set_sync(handle, d, false)
                sdj_set_keylock(handle, d, self.decks[deck].keylock)
                if let b = beats { b.beats.withUnsafeBufferPointer { sdj_set_beat_grid(handle, d, $0.baseAddress, Int32($0.count), Int32(b.downbeat)) } }
                if let at = resumeAt {
                    // Where the original would be by now (the load took a moment).
                    let elapsed = resume ? Date().timeIntervalSince(t0) * Double(keepTempo) : 0
                    sdj_seek(handle, d, at + elapsed)
                    if let lp = keepLoop { sdj_set_loop(handle, d, lp.0, lp.1) }
                    if resume { sdj_set_playing(handle, d, true) }
                }
                self.decks[deck].status = .ready
                self.decks[deck].mixOnly = false
                self.decks[deck].stemsReady = false
                self.decks[deck].stems = song.stems
                self.decks[deck].tempo = keepTempo
                self.decks[deck].sync = false
                self.decks[deck].muted = [Bool](repeating: false, count: 6)
                self.decks[deck].solo = [Bool](repeating: false, count: 6)
                self.decks[deck].beats = beats?.beats ?? []
                self.decks[deck].downbeat = beats?.downbeat ?? 0
                self.decks[deck].lyrics = lyrics ?? keepLyrics
                if let bpm = beats?.bpm, var song2 = self.songs.first(where: { $0.key == song.key }), song2.bpm == nil {
                    song2.bpm = bpm
                    self.store.save(song2)
                    self.refreshLibrary()
                }
            }
        }
    }

    func togglePlay(_ deck: Int) { sdj_set_playing(h, Int32(deck), !decks[deck].playing) }

    func setPlaying(_ deck: Int, _ on: Bool) { sdj_set_playing(h, Int32(deck), on) }

    /// CDJ-style: paused -> set the cue here; playing -> back to the cue and pause.
    func cue(_ deck: Int) {
        if decks[deck].playing {
            sdj_set_playing(h, Int32(deck), false)
            sdj_seek(h, Int32(deck), decks[deck].cue)
        } else {
            decks[deck].cue = decks[deck].position
        }
    }

    func seek(_ deck: Int, fraction: Double) {
        sdj_seek(h, Int32(deck), fraction * decks[deck].duration)
    }

    func toggleMute(_ deck: Int, _ stem: Int) {
        decks[deck].muted[stem].toggle()
        sdj_set_stem_mute(h, Int32(deck), Int32(stem), decks[deck].muted[stem])
    }

    func toggleSolo(_ deck: Int, _ stem: Int) {
        decks[deck].solo[stem].toggle()
        sdj_set_stem_solo(h, Int32(deck), Int32(stem), decks[deck].solo[stem])
    }

    func setVolume(_ deck: Int, _ v: Float) {
        decks[deck].volume = v
        sdj_set_deck_gain(h, Int32(deck), v)
    }

    /// Hand on the tempo fader: SYNC goes off.
    func setTempo(_ deck: Int, _ t: Float) {
        if decks[deck].sync { setSync(deck, false) }
        decks[deck].tempo = t
        sdj_set_rate(h, Int32(deck), t)
    }

    func setKeylock(_ deck: Int, _ on: Bool) {
        decks[deck].keylock = on
        sdj_set_keylock(h, Int32(deck), on)
    }

    /// One deck follows at a time.
    /// LOOP: `beats` beats from the beat nearest the playhead, on the beat grid.
    /// Another size resizes it from the same start; the lit size again exits.
    func loop(_ deck: Int, beats: Int) {
        if decks[deck].loopStart >= 0 && decks[deck].loopBeats == beats { exitLoop(deck); return }
        if sdj_loop_beats(h, Int32(deck), Double(beats)) { decks[deck].loopBeats = beats }
        else { flash("這首的節拍還沒分析好，等一下再按 LOOP") }
    }

    func exitLoop(_ deck: Int) {
        sdj_clear_loop(h, Int32(deck))
        decks[deck].loopBeats = 0
        decks[deck].loopStart = -1
        decks[deck].loopEnd = -1
    }

    func setSync(_ deck: Int, _ on: Bool) {
        if on {
            decks[1 - deck].sync = false
            sdj_set_sync(h, Int32(1 - deck), false)
        }
        decks[deck].sync = on
        sdj_set_sync(h, Int32(deck), on)
    }

    // Jog wheel: scratch (the record follows the hand) or nudge (bend the tempo a little).
    func scratchStart(_ deck: Int) {
        sdj_set_scratch_velocity(h, Int32(deck), 0)
        sdj_set_scratch(h, Int32(deck), true)
    }

    func scratchVelocity(_ deck: Int, _ v: Float) { sdj_set_scratch_velocity(h, Int32(deck), v) }

    func scratchEnd(_ deck: Int) { sdj_set_scratch(h, Int32(deck), false) }

    func bend(_ deck: Int, _ b: Float) { sdj_set_bend(h, Int32(deck), b) }

    func setCrossfader(_ x: Float) {
        crossfader = x
        sdj_set_crossfader(h, x)
    }

    /// The deck the audience hears (for the lyrics line).
    var onAirDeck: Int? {
        let ready = (0..<2).filter { decks[$0].status == .ready }
        let playing = ready.filter { decks[$0].playing }
        if playing.count == 1 { return playing[0] }
        if playing.count == 2 { return crossfader <= 0.5 ? 0 : 1 }
        return ready.first
    }

    // MARK: - lyrics

    // App Store build: the iPhone does not look lyrics up on the internet.
    // They come from SenseVoice on the iPhone, or from the paired Mac.

    // MARK: - lyrics on the iPhone (SenseVoice) and by hand

    @Published private(set) var lyricsBusy = Set<String>()

    func vocalsOrMix(_ key: String) -> URL? {
        store.stemFile(key, "vocals") ?? store.originalURL(key)
    }

    private func setLyricsStatus(_ key: String, _ s: String) {
        for d in 0..<2 where decks[d].key == key { decks[d].lyricsStatus = s }
    }

    func saveLyrics(_ key: String, _ l: SongLyrics) {
        try? JSONEncoder().encode(l).write(to: store.dir(key).appendingPathComponent("lyrics.json"))
        for d in 0..<2 where decks[d].key == key {
            decks[d].lyrics = l
            decks[d].lyricsStatus = ""
        }
    }

    /// Word timing from this recording: aligns the current lyrics (or, with none,
    /// writes down what is sung) with SenseVoice on the vocals stem (the mix if not
    /// separated yet).
    func timeLyrics(key: String, title: String) {
        guard !lyricsBusy.contains(key), let audio = vocalsOrMix(key) else { return }
        lyricsBusy.insert(key)
        let current = decks.first { $0.key == key }?.lyrics
            ?? (try? Data(contentsOf: store.dir(key).appendingPathComponent("lyrics.json"))).flatMap { try? JSONDecoder().decode(SongLyrics.self, from: $0) }
        let service = lyricsService
        setLyricsStatus(key, "iPhone 對歌詞時間中…")
        Task {
            let status: (String) -> Void = { s in Task { @MainActor in self.setLyricsStatus(key, s) } }
            var result: SongLyrics?
            if let c = current, c.source == "lrclib" || (c.source != "aligned" && !c.hasWords) {
                // Keep the lyrics the user has (maybe picked by hand), just time them.
                result = await Task.detached { await service.align(c, audio: audio, status: status) }.value
            }
            if result == nil {
                result = await Task.detached { await service.makeLyrics(title: title, audio: audio, status: status) }.value
            }
            lyricsBusy.remove(key)
            if let r = result { saveLyrics(key, r) } else { setLyricsStatus(key, current == nil ? "人聲聽不出字" : "") }
        }
    }

    func isTimingLyrics(_ key: String?) -> Bool { key.map { lyricsBusy.contains($0) } ?? false }

    func shiftLyrics(_ deck: Int, _ ms: Int) {
        guard let key = decks[deck].key, var l = decks[deck].lyrics else { return }
        l.offsetMs = (l.offsetMs ?? 0) + ms
        saveLyrics(key, l)
    }

    /// "This line starts now".
    func anchorLyric(_ deck: Int, _ index: Int) {
        guard let key = decks[deck].key, let l = decks[deck].lyrics, l.lines.indices.contains(index) else { return }
        saveLyrics(key, l.withAnchor(index, at: Int(decks[deck].position * 1000)))
    }

    func clearAnchors(_ deck: Int) {
        guard let key = decks[deck].key, var l = decks[deck].lyrics else { return }
        l.anchors = nil
        l.offsetMs = nil
        saveLyrics(key, l)
    }

    /// Word-timed lyrics from the Mac (recognised from the vocals) replace the iPhone's.
    private func pollMacLyrics(key: String, macId: String) {
        Task {
            let deadline = Date().addingTimeInterval(20 * 60)
            while Date() < deadline {
                switch await mac.lyrics(macId) {
                case .ready(let data):
                    guard let l = try? JSONDecoder().decode(SongLyrics.self, from: data) else { return }
                    try? data.write(to: store.dir(key).appendingPathComponent("lyrics.json"))
                    for d in 0..<2 where decks[d].key == key {
                        decks[d].lyrics = l
                        decks[d].lyricsStatus = ""
                    }
                    return
                case .pending:
                    for d in 0..<2 where decks[d].key == key && decks[d].lyrics == nil {
                        decks[d].lyricsStatus = "Mac 正在用人聲對歌詞時間…"
                    }
                default:
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

private extension Array where Element == String {
    /// [String] -> NUL-terminated C strings for the duration of `body`.
    func withCStrings<R>(_ body: ([UnsafePointer<CChar>?]) -> R) -> R {
        let dup = map { strdup($0) }
        defer { dup.forEach { free($0) } }
        return body(dup.map { UnsafePointer($0) })
    }
}
