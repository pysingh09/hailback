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
        reader = Task { @MainActor in
            var done = "", live = ""
            do {
                for try await r in t.results {
                    let s = String(r.text.characters)
                    if r.isFinal { done += s; live = "" } else { live = s }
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
            feed.yield(AnalyzerInput(buffer: o))
            return
        }
        #endif
        await LiveAudio.shared.settled()
        if LiveAudio.shared.ready, let push = Self.pusher(from: LiveAudio.shared.format, to: format, feed) {  // in a conversation: without Hailback's own voice
            if let q = Self.silence(0.3, format) { feed.yield(AnalyzerInput(buffer: q)) }
            shared = true; LiveAudio.shared.listen(push)
            try await an.start(inputSequence: stream)
            return
        }
        let e = AVAudioEngine(), from = e.inputNode.outputFormat(forBus: 0), to = format
        guard from.sampleRate > 0, let push = Self.pusher(from: from, to: to, feed) else { throw SpeechProblem.cantRecord }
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
    private static func pusher(from: AVAudioFormat, to: AVAudioFormat, _ feed: AsyncStream<AnalyzerInput>.Continuation) -> ((AVAudioPCMBuffer) -> Void)? {
        guard let conv = AVAudioConverter(from: from, to: to) else { return nil }
        return { b in
            guard let o = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * to.sampleRate / from.sampleRate) + 64) else { return }
            var used = false
            conv.convert(to: o, error: nil) { _, st in
                if used { st.pointee = .noDataNow; return nil }
                used = true; st.pointee = .haveData; return b
            }
            feed.yield(AnalyzerInput(buffer: o))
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
        return await reader?.value ?? ""
    }

    func cancel() {
        closeMic(); feed?.finish(); reader?.cancel()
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
