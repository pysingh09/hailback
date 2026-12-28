import AVFoundation
import Speech

/// Turns speech into text while you hold the talk key. The microphone is open only between start and stop, and the
/// sound is never written to disk by the live recogniser.
@MainActor
protocol SpeechListener: AnyObject {
    func start(hints: [String], partial: @escaping (String) -> Void) async throws
    func stop() async -> String
    func cancel()
}

enum SpeechProblem: LocalizedError {
    case noMicrophone, cantRecord
    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "Hailback can't use the microphone. Allow it in System Settings, Privacy & Security, Microphone."
        case .cantRecord: return "Couldn't start the microphone."
        }
    }
}

@MainActor
enum LiveSpeech {
    /// How loud it is at the microphone right now, 0...1, for the moving bars. Never kept.
    nonisolated(unsafe) static var level: Float = 0
    /// Apple's live recogniser when this Mac has it (macOS 26+, with its language model); otherwise the server's Whisper.
    static func make() async -> SpeechListener {
        if #available(macOS 26, *), let l = await AppleListener.make() { return l }
        return WhisperListener()
    }
    static func microphoneAllowed() async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["HAILBACK_VOICE_WAV"] != nil { return true }
        #endif
        return await AVCaptureDevice.requestAccess(for: .audio)
    }
}

@available(macOS 26, *)
@MainActor
final class AppleListener: SpeechListener {
    private let transcriber: SpeechTranscriber, format: AVAudioFormat
    private var analyzer: SpeechAnalyzer?, engine: AVAudioEngine?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<String, Never>?
    private static var fetching = false
    private let tape = Tape()
    /// What this turn sounded like, in memory only, until it's written down. Filled from the audio thread.
    private final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data(), heard = 0
        func add(_ b: AVAudioPCMBuffer) {
            let n = Int(b.frameLength); guard n > 0 else { return }
            var s = [Int16](repeating: 0, count: n)
            if let i = b.int16ChannelData?[0] { for k in 0..<n { s[k] = i[k * b.stride] } }
            else if let f = b.floatChannelData?[0] { for k in 0..<n { s[k] = Int16(max(-1, min(1, f[k * b.stride])) * 32767) } } else { return }
            lock.withLock { s.withUnsafeBytes { data.append(contentsOf: $0) } }
        }
        func mark() { lock.withLock { heard = data.count } }  // words came: up to here someone spoke
        func clear() { lock.withLock { data = Data(); heard = 0 } }
        /// A WAV up to a moment after the last words: from silence Whisper makes up words.
        func wav(_ rate: Int) -> Data? {
            let d = lock.withLock { data.prefix(min(data.count, heard + rate * 2 * 3 / 2)) }
            guard d.count > rate else { return nil }
            func n(_ v: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
            var w = Data("RIFF".utf8)
            w += n(36 + d.count, 4); w += Data("WAVEfmt ".utf8)
            for (v, bytes) in [(16, 4), (1, 2), (1, 2), (rate, 4), (rate * 2, 4), (2, 2), (16, 2)] { w += n(v, bytes) }
            w += Data("data".utf8); w += n(d.count, 4); w += d
            return w
        }
    }

    private init(_ t: SpeechTranscriber, _ f: AVAudioFormat) { transcriber = t; format = f }

    static func make() async -> AppleListener? {
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")) else { return nil }
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let need = try? await AssetInventory.assetInstallationRequest(supporting: [t]) {  // not on this Mac yet: fetch it for next time
            if !fetching { fetching = true; Task { try? await need.downloadAndInstall(); fetching = false } }
            return nil
        }
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { return nil }
        return AppleListener(t, f)
    }

    func start(hints: [String], partial: @escaping (String) -> Void) async throws {
        let an = SpeechAnalyzer(modules: [transcriber]); analyzer = an
        let ctx = AnalysisContext(); ctx.contextualStrings[.general] = hints
        try? await an.setContext(ctx)
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(); self.feed = feed
        let t = transcriber
        let tape = self.tape
        Task { _ = try? await HailbackAPI.shared.post("api/voice/warm", ["only": "speech"]) }
        reader = Task { @MainActor in
            var done = "", live = ""
            do {
                for try await r in t.results {
                    let s = String(r.text.characters)
                    if r.isFinal { done += s; live = "" } else { live = s }
                    tape.mark()
                    partial((done + live).trimmingCharacters(in: .whitespaces))
                }
            } catch {}
            return (done + live).trimmingCharacters(in: .whitespaces)
        }
        #if DEBUG  // checks without a microphone: HAILBACK_VOICE_WAV names a file that holds the path of the clip to hear next
        if let list = ProcessInfo.processInfo.environment["HAILBACK_VOICE_WAV"] {
            try await an.start(inputSequence: stream)
            if let q = Self.silence(0.3, format) { feed.yield(AnalyzerInput(buffer: q)) }
            let path = try String(contentsOfFile: list, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return }
            let f = try AVAudioFile(forReading: URL(fileURLWithPath: path)), c = AVAudioConverter(from: f.processingFormat, to: format)!
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
            try f.read(into: b)
            let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / b.format.sampleRate) + 64)!
            var used = false
            c.convert(to: o, error: nil) { _, st in if used { st.pointee = .endOfStream; return nil }; used = true; st.pointee = .haveData; return b }
            feed.yield(AnalyzerInput(buffer: o)); tape.add(o)
            return
        }
        #endif
        await LiveAudio.shared.settled()
        if LiveAudio.shared.ready, let push = Self.pusher(from: LiveAudio.shared.format, to: format, feed, tape) {  // in a conversation: without Hailback's own voice
            if let q = Self.silence(0.3, format) { feed.yield(AnalyzerInput(buffer: q)) }
            shared = true; LiveAudio.shared.listen(push)
            try await an.start(inputSequence: stream)
            return
        }
        let e = AVAudioEngine(), from = e.inputNode.outputFormat(forBus: 0), to = format
        guard from.sampleRate > 0, let push = Self.pusher(from: from, to: to, feed, tape) else { throw SpeechProblem.cantRecord }
        if let q = Self.silence(0.3, to) { feed.yield(AnalyzerInput(buffer: q)) }  // one-word commands are missed without it
        e.inputNode.installTap(onBus: 0, bufferSize: 2048, format: from) { b, _ in
            if let c = b.floatChannelData?[0], b.frameLength > 0 {
                var sum: Float = 0
                for i in 0..<Int(b.frameLength) { sum += c[i] * c[i] }
                LiveSpeech.level = max(0, min(1, (20 * log10(max(1e-6, (sum / Float(b.frameLength)).squareRoot())) + 50) / 35))
            }
            push(b)
        }
        try e.start(); engine = e
        try await an.start(inputSequence: stream)
    }

    /// Hands sound to the recogniser in the format it wants.
    private static func pusher(from: AVAudioFormat, to: AVAudioFormat, _ feed: AsyncStream<AnalyzerInput>.Continuation, _ tape: Tape) -> ((AVAudioPCMBuffer) -> Void)? {
        guard let conv = AVAudioConverter(from: from, to: to) else { return nil }
        return { b in
            guard let o = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * to.sampleRate / from.sampleRate) + 64) else { return }
            var used = false
            conv.convert(to: o, error: nil) { _, st in
                if used { st.pointee = .noDataNow; return nil }
                used = true; st.pointee = .haveData; return b
            }
            feed.yield(AnalyzerInput(buffer: o)); tape.add(o)
        }
    }

    private static func silence(_ sec: Double, _ f: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = AVAudioFrameCount(sec * f.sampleRate)
        guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n) else { return nil }
        b.frameLength = n
        for x in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) { if let d = x.mData { memset(d, 0, Int(x.mDataByteSize)) } }
        return b
    }

    private var shared = false  // it listens through LiveAudio
    private func closeMic() { if shared { shared = false; LiveAudio.shared.listen(nil) }; engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil; LiveSpeech.level = 0 }

    func stop() async -> String {
        closeMic()
        if let q = Self.silence(0.6, format) { feed?.yield(AnalyzerInput(buffer: q)) }
        feed?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        let live = await reader?.value ?? "", sound = tape.wav(Int(format.sampleRate))
        tape.clear()
        guard HeardTwice.worthIt(live), let sound else { return live }
        return HeardTwice.better(live: live, whole: await Self.whisper(sound))
    }
    /// Once more by the server's Whisper. Not there, or slow: the live words are used.
    private static func whisper(_ wav: Data) async -> String? {
        await withTaskGroup(of: String?.self) { g in
            g.addTask { try? await HailbackAPI.shared.transcribe(wav) }
            g.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
            let first = await g.next() ?? nil; g.cancelAll(); return first
        }
    }

    func cancel() {
        closeMic(); feed?.finish(); reader?.cancel(); tape.clear()
        let a = analyzer; Task { await a?.cancelAndFinishNow() }
    }
}

/// Older Macs: records, then asks the server's Whisper. The recording is deleted as soon as it's read.
@MainActor
final class WhisperListener: SpeechListener {
    private var recorder: AVAudioRecorder?
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("hailback-voice-\(UUID().uuidString).m4a")

    func start(hints: [String], partial: @escaping (String) -> Void) async throws {
        let set: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1]
        guard let r = try? AVAudioRecorder(url: file, settings: set), r.record() else { throw SpeechProblem.cantRecord }
        recorder = r
    }
    func stop() async -> String {
        recorder?.stop(); recorder = nil
        let data = try? Data(contentsOf: file)
        try? FileManager.default.removeItem(at: file)
        guard let data else { return "" }
        return ((try? await HailbackAPI.shared.transcribe(data)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func cancel() { recorder?.stop(); recorder = nil; try? FileManager.default.removeItem(at: file) }
}
