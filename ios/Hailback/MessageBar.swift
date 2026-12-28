import AVFoundation
import SwiftUI
import UIKit

/// Voice -> text with the Mac's Whisper. The text lands in the message box, so you can check it before sending.
@MainActor
final class PhoneDictation: ObservableObject {
    enum Phase { case idle, recording, transcribing }
    @Published var phase = Phase.idle
    private var recorder: AVAudioRecorder?
    private var file: URL?

    func toggle(_ store: Store, into text: Binding<String>) {
        switch phase {
        case .idle: start(store)
        case .recording: stop(store, into: text)
        case .transcribing: break
        }
    }

    private func start(_ store: Store) {
        AVAudioApplication.requestRecordPermission { ok in
            Task { @MainActor in
                guard ok else { store.status = "Hailback can't use the microphone: allow it in Settings → Hailback"; return }
                let s = AVAudioSession.sharedInstance()
                try? s.setCategory(.record, mode: .measurement)
                try? s.setActive(true)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).m4a")
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                               AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue]
                guard let r = try? AVAudioRecorder(url: url, settings: settings), r.record() else {
                    store.status = "Couldn't start recording"; return
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.recorder = r; self.file = url; self.phase = .recording
                store.status = "Listening… tap ■ to stop"
            }
        }
    }

    private func stop(_ store: Store, into text: Binding<String>) {
        recorder?.stop(); recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let url = file, let data = try? Data(contentsOf: url) else { phase = .idle; return }
        try? FileManager.default.removeItem(at: url)
        phase = .transcribing
        store.status = "Turning it into text…"
        Task {
            defer { phase = .idle }
            do {
                let said = try await HailbackAPI.shared.transcribe(data).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !said.isEmpty else { store.status = "Didn't catch anything"; return }
                text.wrappedValue = text.wrappedValue.isEmpty ? said : text.wrappedValue + " " + said
                store.status = ""
            } catch {
                store.status = "Voice: \(error.localizedDescription)"
            }
        }
    }
}

/// The bottom of a chat, WhatsApp style: a row of terminal keys, then a message box with the normal iPhone
/// keyboard (autocorrect, paste, Apple dictation), and a mic that turns into Send once there's text.
/// ⌨ opens the terminal's own keyboard for typing straight into the chat.
struct MessageBar: View {
    @EnvironmentObject var store: Store
    let session: Session
    @StateObject private var dictation = PhoneDictation()
    @State private var text = ""
    @State private var rawKeyboard = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 6) {
            if session.hasTerminal { keys }
            if !rawKeyboard { composer }
        }
        .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 6)
        .background(.bar)
        .onAppear { store.terminal.view.onKeyboard = { on in rawKeyboard = on } }
    }

    private var keys: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Button {
                    if rawKeyboard { store.terminal.hideKeyboard() } else { typing = false; store.terminal.showKeyboard() }
                } label: {
                    Image(systemName: rawKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                }
                .buttonStyle(KeyStyle(on: rawKeyboard))
                .accessibilityLabel(rawKeyboard ? "Hide the terminal keyboard" : "Type straight into the terminal")
                if !rawKeyboard {  // the terminal keyboard has its own Esc, Ctrl, Tab and arrows
                    key("esc", "\u{1B}")
                    key("↑", "\u{1B}[A", label: "Up")
                    key("↓", "\u{1B}[B", label: "Down")
                    key("tab", "\t")
                    key("⌃C", "\u{03}", label: "Control C")
                    key("⏎", "\r", label: "Enter")
                }
                Button {
                    if let p = UIPasteboard.general.string, !p.isEmpty {
                        if rawKeyboard { store.terminal.type(p) } else { text += p }
                    } else { store.status = "Nothing to paste" }
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                .buttonStyle(KeyStyle()).labelStyle(.iconOnly)
                Button {
                    UIPasteboard.general.string = store.terminal.screenText()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    store.status = "Copied the screen"
                } label: { Label("Copy screen", systemImage: "doc.on.doc") }
                .buttonStyle(KeyStyle()).labelStyle(.iconOnly)
            }
            .padding(.horizontal, 2)
        }
    }

    private func key(_ title: String, _ bytes: String, label: String? = nil) -> some View {
        Button(title) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.terminal.type(bytes)
        }
        .buttonStyle(KeyStyle())
        .accessibilityLabel(label ?? title)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(dictation.phase == .recording ? "Listening…" : "Message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
            Button(action: primary) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(dictation.phase == .recording ? Color.red : Color.accentColor))
            }
            .disabled(dictation.phase == .transcribing)
            .accessibilityLabel(text.isEmpty ? (dictation.phase == .recording ? "Stop recording" : "Dictate") : "Send")
        }
    }

    private var icon: String {
        if !text.isEmpty && dictation.phase == .idle { return "arrow.up" }
        switch dictation.phase {
        case .recording: return "stop.fill"
        case .transcribing: return "ellipsis"
        case .idle: return "mic.fill"
        }
    }

    private func primary() {
        guard text.isEmpty || dictation.phase != .idle else { return send() }
        dictation.toggle(store, into: $text)
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        text = ""
        Task { if !(await store.send(session, t)) { text = t } }  // a busy agent gets it queued; on failure keep the text
    }
}

/// A terminal key: small, rounded, easy to hit.
struct KeyStyle: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6).frame(minWidth: 36, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.25) : Color(.tertiarySystemFill)))
            .foregroundStyle(.primary)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}
