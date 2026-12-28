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
