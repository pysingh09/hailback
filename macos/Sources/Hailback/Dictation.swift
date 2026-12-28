import AVFoundation
import SwiftUI

/// Dictation (⇧⌘D, or the Chats menu): records, turns it into text with the server's Whisper, and types it into the open chat
/// without Enter, so it works with any agent (Codex, a shell, ...) and you can check it before sending.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()
    enum Phase { case idle, recording, transcribing }
    @Published var phase = Phase.idle { didSet { Self.busy = phase != .idle } }
    /// Recording or transcribing somewhere: replies aren't read aloud meanwhile.
    @MainActor static var busy = false
    private var recorder: AVAudioRecorder?
    private var file: URL?

    func toggle(_ store: Store) {
        switch phase {
        case .idle: start(store)
        case .recording: stop(store)
        case .transcribing: break
        }
    }

    private func start(_ store: Store) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            Task { @MainActor in
                guard ok else { store.status = "Hailback can't use the microphone: allow it in System Settings → Privacy & Security → Microphone"; return }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("hailback-dictation-\(UUID().uuidString).m4a")
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                               AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue]
                guard let r = try? AVAudioRecorder(url: url, settings: settings), r.record() else {
                    store.status = "Couldn't start recording"; return
                }
                self.recorder = r; self.file = url; self.phase = .recording
                store.status = "Listening… press ⇧⌘D again to stop"
            }
        }
    }

    private func stop(_ store: Store) {
        recorder?.stop(); recorder = nil
        guard let url = file, let data = try? Data(contentsOf: url) else { phase = .idle; return }
        try? FileManager.default.removeItem(at: url)
        phase = .transcribing
        store.status = "Turning it into text…"
        Task {
            defer { phase = .idle }
            do {
                let text = try await HailbackAPI.shared.transcribe(data).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { store.status = "Didn't catch anything"; return }
                store.status = store.terminal.type(text) ? "Typed it in: check it, then press Enter" : "Open a chat first"
            } catch {
                store.status = "Voice: \(error.localizedDescription)"
            }
        }
    }
}

/// The microphone in the Desk's box: your words appear there as you speak, to check and correct. Only Enter sends them.
/// (⌥` and the avatar's Talk are the live conversation, which answers when you pause: VoiceControl.)
@MainActor
final class DeskDictation: ObservableObject {
    enum Phase { case idle, listening, writing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var trouble = ""
    private var listener: SpeechListener?
    private var turn = 0, words = "", lastWord = Date()
    private static let quiet = 8.0, longest = 180.0  // the microphone never stays open by itself

    /// `write` puts the words in the box; false: you changed the box yourself, so it stops.
    func start(hints: [String], write: @escaping (String) -> Bool) {
        guard phase == .idle else { return }
        turn += 1; let me = turn
        phase = .listening; words = ""; trouble = ""; lastWord = Date(); let opened = Date()
        Speaker.shared.stop(); Dictation.busy = true
        Task {
            guard await LiveSpeech.microphoneAllowed() else { fail(me, "Hailback can't use the microphone: allow it in System Settings → Privacy & Security → Microphone"); return }
            let l = await LiveSpeech.make()
            guard me == turn, phase == .listening else { return }
            listener = l
            do {
                try await l.start(hints: hints) { [weak self] t in
                    guard let self, me == self.turn, self.phase == .listening, t != self.words else { return }
                    self.words = t; self.lastWord = Date()
                    if !write(t) { self.cancel() }
                }
            } catch { l.cancel(); fail(me, error.localizedDescription); return }
            guard me == turn, listener != nil else { l.cancel(); return }
            lastWord = Date()
            let live = !(l is WhisperListener)  // Whisper writes only at the end: it can't tell when you've gone quiet
            while me == turn, phase == .listening {
                if Date().timeIntervalSince(opened) > Self.longest || (live && Date().timeIntervalSince(lastWord) > Self.quiet) { finish(write); return }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    /// Closes the microphone and writes the last words.
    func finish(_ write: @escaping (String) -> Bool) {
        guard phase == .listening else { return }
        guard let l = listener else { cancel(); return }  // still opening
        let me = turn
        listener = nil; phase = .writing
        Task {
            let t = await l.stop()
            guard me == turn else { return }
            if t.contains(where: { $0.isLetter || $0.isNumber }) { _ = write(t) } else if words.isEmpty { trouble = "I didn't hear anything." }
            phase = .idle; Dictation.busy = false
        }
    }
    /// Closes it now; what's in the box stays.
    func cancel() {
        guard phase != .idle else { return }
        turn += 1; listener?.cancel(); listener = nil; phase = .idle
        Dictation.busy = VoiceControl.shared.phase == .listening  // a conversation may have taken over
    }
    private func fail(_ me: Int, _ why: String) { guard me == turn else { return }; cancel(); trouble = why }
}
