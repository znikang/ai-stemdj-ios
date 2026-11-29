import AVFoundation

/// Owns the C++ StemEngine and feeds it to the speaker through an
/// AVAudioSourceNode. Handles the audio session: playback category (keeps
/// playing in the background / silent switch), interruptions (calls), route
/// changes (headphones, AirPlay) and sample-rate changes.
final class AudioEngine {
    let handle: OpaquePointer
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private(set) var sampleRate: Double = 48_000

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setPreferredIOBufferDuration(0.005)  // ~5 ms for the jog wheel
        try? session.setActive(true)
        sampleRate = session.sampleRate > 0 ? session.sampleRate : 48_000
        handle = sdj_create(sampleRate)!
        sdj_set_master_gain(handle, 0.9)
        attachSource()
        start()

        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.start()
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restartIfRateChanged()
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restartIfRateChanged()
        }
    }

    deinit {
        engine.stop()
        sdj_destroy(handle)
    }

    private func attachSource() {
        let h = handle
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        // Real-time thread: only pointer work and the C++ render (no allocation, no locks).
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard buffers.count >= 2,
                  let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            sdj_render(h, l, r, Int32(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        source = node
    }

    func start() {
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { try? engine.start() }
    }

    /// Output rate changed (e.g. Bluetooth at 44.1 kHz): rebuild the graph at the new rate.
    private func restartIfRateChanged() {
        let sr = AVAudioSession.sharedInstance().sampleRate
        if sr > 0 && abs(sr - sampleRate) > 1 {
            engine.stop()
            if let s = source { engine.detach(s) }
            sampleRate = sr
            sdj_set_output_rate(handle, sr)  // render is stopped here
            attachSource()
        }
        start()
    }
}
