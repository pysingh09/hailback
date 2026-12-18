import AVFoundation
import SwiftUI

/// The mic button: records, turns it into text with the server's Whisper, and types it into the open chat
/// without Enter, so it works with any agent (Codex, a shell, ...) and you can check it before sending.
@MainActor
final class Dictation: ObservableObject {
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
                store.status = "Listening… click the mic again (or ⇧⌘D) to stop"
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

/// Floating buttons over the terminal: dictate, paste, copy the selection, listen. Drag the grip to move them (the
/// place is kept; double-click the grip to put them back), the chevron folds them to one button, and Settings →
/// Terminal (or Chats → Show Floating Buttons) hides them.
struct TerminalTools: View {
    @EnvironmentObject var store: Store
    @StateObject private var dictation = Dictation()
    @ObservedObject private var speaker = Speaker.shared
    @State private var hover = false
    @State private var drag = CGSize.zero
    @AppStorage(Prefs.toolsX) private var x = 0.0
    @AppStorage(Prefs.toolsY) private var y = 0.0
    @AppStorage(Prefs.toolsFolded) private var folded = false
    @AppStorage(Prefs.autoRead) private var autoRead = false

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                .frame(width: 16, height: 26).contentShape(Rectangle())
                .help("Drag to move these buttons; double-click to put them back")
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { drag = $0.translation }
                    .onEnded { v in x += v.translation.width; y += v.translation.height; drag = .zero })
                .onTapGesture(count: 2) { x = 0; y = 0 }
            if folded {
                tool("ellipsis.circle", help: "Show the buttons") { folded = false }
            } else {
                tool(dictation.phase == .recording ? "stop.circle.fill" : dictation.phase == .transcribing ? "ellipsis.circle" : "mic.fill",
                     help: "Dictate into this chat (⇧⌘D); the text is typed in, you press Enter",
                     tint: dictation.phase == .recording ? .red : nil) { dictation.toggle(store) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                tool("doc.on.clipboard", help: "Paste (⌘V)") { store.terminal.view.paste(self) }
                tool("doc.on.doc", help: "Copy the selected text (⌘C); drag over text to select it") {
                    if store.terminal.view.getSelection()?.isEmpty == false { store.terminal.view.copy(self); store.status = "Copied" }
                    else { store.status = "Select text first (drag over it), then Copy" }
                }
                tool(speaker.speakingID == nil ? "speaker.wave.2" : "stop.fill",
                     help: speaker.speakingID == nil ? "Listen to Claude's latest reply (⌘L)" : "Stop reading (⌘L)",
                     tint: speaker.speakingID == nil ? nil : .accentColor) { store.listen() }
                tool(autoRead ? "waveform.circle.fill" : "waveform.slash",
                     help: autoRead ? "Reading replies aloud from every chat: click to stop (⇧⌘L)" : "Read replies aloud when Claude finishes, every chat (⇧⌘L)",
                     tint: autoRead ? .accentColor : nil) { Store.setAutoRead(!autoRead) }
                tool("chevron.right", help: "Fold these buttons into one") { folded = true }
            }
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .opacity(hover || dictation.phase != .idle || speaker.speakingID != nil ? 1 : 0.55)
        .onHover { hover = $0 }
        .padding(12)
        .offset(x: x + drag.width, y: y + drag.height)
    }

    private func tool(_ icon: String, help: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 30, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(tint ?? .secondary).help(help)
    }
}
