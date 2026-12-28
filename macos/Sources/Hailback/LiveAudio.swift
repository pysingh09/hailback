import AVFoundation

/// One audio engine for a voice conversation: it plays Hailback's voice and hears yours with that voice taken out
/// (macOS echo cancellation), so you can talk while it speaks. Runs only during a conversation; nothing is recorded.
@MainActor
final class LiveAudio {
    static let shared = LiveAudio()
    private(set) var ready = false, playing = false
    private var engine: AVAudioEngine?, player: AVAudioPlayerNode?, watcher: NSObjectProtocol?
    private var starting: Task<Void, Never>?, stopSoon = false
    private var done: CheckedContinuation<Void, Never>?, plays = 0
    private var shape: [Float] = [], began = Date.distantPast, paused = false
    private let ear = Ear()
    static let voice = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!  // what the voice service sends
    /// Your voice, as it arrives: one channel.
    private(set) var format = LiveAudio.voice

    /// Called from the audio thread.
    private final class Ear: @unchecked Sendable {
        private let lock = NSLock()
        private var sink: ((AVAudioPCMBuffer) -> Void)?, loud = 0, watching = false
        func set(_ s: ((AVAudioPCMBuffer) -> Void)?) { lock.withLock { sink = s } }
        func watch(_ on: Bool) { lock.withLock { watching = on; loud = 0 } }
        func hear(_ b: AVAudioPCMBuffer, _ mono: AVAudioFormat) {
            guard let c = b.floatChannelData?[0], b.frameLength > 0 else { return }
            let (to, listening) = lock.withLock { (sink, watching) }
            guard to != nil else { return }  // nobody listens: it isn't even measured
            var sum: Float = 0
            for i in 0..<Int(b.frameLength) { sum += c[i] * c[i] }
            let db = 20 * log10(max(1e-6, (sum / Float(b.frameLength)).squareRoot()))
            LiveSpeech.level = max(0, min(1, (db + 50) / 35))
            // its own voice is left at about -80 dB, someone at the Mac is well over -45
            let start = lock.withLock { loud = db > -42 && listening ? loud + 1 : 0; return loud == 3 }
            if start { Task { @MainActor in VoiceControl.shared.voiceHeard() } }
            guard let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: b.frameLength), let out = m.floatChannelData?[0] else { return }
            m.frameLength = b.frameLength; memcpy(out, c, Int(b.frameLength) * MemoryLayout<Float>.size)
            to?(m)
        }
    }

    /// Takes about a second, so it's started while Claude thinks. Without it everything works, only not at the same time.
    func start() {
        stopSoon = false
        guard engine == nil, starting == nil else { return }
        starting = Task {
            let ear = self.ear
            let made = await Task.detached { Self.make(ear) }.value
            if let (e, p, f) = made {
                engine = e; player = p; format = f
                // cancelling makes macOS rebuild its audio, which stops the engine once: wait for that and go on
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !e.isRunning { await Task.detached { try? e.start() }.value }
                }
                if e.isRunning, !stopSoon {
                    ready = true
                    watcher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.stop() }  // other speakers or microphone: this turn goes on the plain way
                    }
                } else { stop() }
            } else { Store.log("voice: no echo cancellation here, so it can't be interrupted by talking") }
            starting = nil
        }
    }
    /// The microphone can't be opened twice while this is starting.
    func settled() async { await starting?.value }

    private nonisolated static func make(_ ear: Ear) -> (AVAudioEngine, AVAudioPlayerNode, AVAudioFormat)? {
        let e = AVAudioEngine(), p = AVAudioPlayerNode()
        do {
            try e.inputNode.setVoiceProcessingEnabled(true)
            e.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            let from = e.inputNode.outputFormat(forBus: 0)
            guard from.sampleRate > 0, let mono = AVAudioFormat(standardFormatWithSampleRate: from.sampleRate, channels: 1) else { return nil }
            e.attach(p); e.connect(p, to: e.mainMixerNode, format: voice)
            e.connect(e.mainMixerNode, to: e.outputNode, format: mono)  // one channel: with two the microphone stays silent
            e.inputNode.installTap(onBus: 0, bufferSize: 2048, format: from) { b, _ in ear.hear(b, mono) }
            e.prepare(); try e.start()
            return (e, p, mono)
        } catch { return nil }
    }

    func listen(_ sink: ((AVAudioPCMBuffer) -> Void)?) { ear.set(sink); if sink == nil { LiveSpeech.level = 0 } }

    /// Plays a WAV of the voice service, until it ends or is stopped. False: not possible here, play it another way.
    func play(_ wav: Data) async -> Bool {
        guard ready, let player, let b = Self.pcm(wav) else { return false }
        plays += 1
        let n = plays, step = Int(Self.voice.sampleRate / 20), c = b.floatChannelData![0]
        shape = stride(from: 0, to: Int(b.frameLength), by: step).map { i in
            var s: Float = 0; let end = min(i + step, Int(b.frameLength)); for k in i..<end { s += c[k] * c[k] }
            return (s / Float(end - i)).squareRoot()
        }
        began = Date(); paused = false; playing = true; ear.watch(true)
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            done = k
            player.scheduleBuffer(b, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in Task { @MainActor in self.ended(n) } }
            player.play()
        }
        return true
    }
    private func ended(_ n: Int) {
        guard n == plays, playing else { return }
        playing = false; ear.watch(false); done?.resume(); done = nil
        if stopSoon { stop() }
    }
    func stopPlaying() { guard playing else { return }; player?.stop(); ended(plays) }
    func pause() { if playing, !paused { paused = true; player?.pause() } }
    func resume() { if playing, paused { paused = false; ear.watch(true); player?.play() } }
    /// How loud its voice is now, 0...1.
    var level: Double? {
        guard playing, !shape.isEmpty else { return nil }
        if paused { return 0 }
        let i = Int(Date().timeIntervalSince(began) * 20)
        return i < shape.count ? max(0, min(1, (20 * log10(max(1e-6, Double(shape[i]))) + 45) / 38)) : 0
    }

    /// The conversation is over: it closes, after the sentence it is saying.
    func stopWhenQuiet() { stopSoon = true; if !playing, starting == nil { stop() } }
    private func stop() {
        ready = false; stopSoon = false; ear.set(nil); LiveSpeech.level = 0
        if let watcher { NotificationCenter.default.removeObserver(watcher) }; watcher = nil
        let e = engine; engine = nil; player = nil
        if playing { playing = false; plays += 1; done?.resume(); done = nil }
        VoiceControl.shared.deaf()
        e?.inputNode.removeTap(onBus: 0); e?.stop()
    }

    /// The samples of a 16-bit, one-channel, 24 kHz WAV; nil for anything else.
    static func pcm(_ d: Data) -> AVAudioPCMBuffer? {
        let b = [UInt8](d)
        func n(_ i: Int, _ len: Int) -> Int { (0..<len).reduce(0) { $0 | Int(b[i + $1]) << (8 * $1) } }
        guard b.count > 44, b[0..<4].elementsEqual("RIFF".utf8), b[8..<12].elementsEqual("WAVE".utf8) else { return nil }
        var i = 12, good = false
        while i + 8 <= b.count {
            let size = n(i + 4, 4), at = i + 8
            if b[i..<i + 4].elementsEqual("fmt ".utf8), at + 16 <= b.count { good = n(at, 2) == 1 && n(at + 2, 2) == 1 && n(at + 4, 4) == Int(voice.sampleRate) && n(at + 14, 2) == 16 }
            if b[i..<i + 4].elementsEqual("data".utf8) {
                let count = min(size, b.count - at) / 2
                guard good, count > 0, let out = AVAudioPCMBuffer(pcmFormat: voice, frameCapacity: AVAudioFrameCount(count)) else { return nil }
                out.frameLength = AVAudioFrameCount(count)
                for k in 0..<count { out.floatChannelData![0][k] = Float(Int16(bitPattern: UInt16(b[at + 2 * k]) | UInt16(b[at + 2 * k + 1]) << 8)) / 32768 }
                return out
            }
            i = at + size + size % 2
        }
        return nil
    }
}
