import AppKit
import SwiftUI

/// The small panel at the bottom of the screen while you talk. Never takes the keyboard from the app you're in.
@MainActor
final class VoicePanel {
    static let shared = VoicePanel()
    private var panel: NSPanel?

    func show() {
        let p = panel ?? make()
        panel = p
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let f = screen?.visibleFrame { p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + 60)) }
        p.orderFrontRegardless()
    }
    func hide() { panel?.orderOut(nil) }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        // ignoresMouseEvents is never set: then clicks on the see-through part around the card go to what is under it
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Voice control")
        p.contentView = FirstClick(rootView: VoiceView())
        return p
    }
}

/// Its buttons work on the first click, while another app keeps the keyboard.
private final class FirstClick: NSHostingView<VoiceView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PanelButton: View {
    let icon: String, help: String, act: () -> Void
    @State private var done = false
    var body: some View {
        Button {
            act()
            if icon == "doc.on.doc" { done = true; Task { try? await Task.sleep(for: .seconds(1.2)); done = false } }
        } label: {
            Image(systemName: done ? "checkmark" : icon).font(.system(size: 11.5)).foregroundStyle(done ? Look.ink : Look.muted)
                .frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private struct PanelAnswer: View {
    let title: String, main: Bool, act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(main ? Look.card : Look.ink)
                .padding(.horizontal, 12).frame(height: 24)
                .background(main ? Look.ink : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(main ? .clear : Look.hairline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct VoiceView: View {
    @ObservedObject private var v = VoiceControl.shared
    @State private var over: UUID?

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
            if !v.rounds.isEmpty || v.phase == .note || v.phase == .question {
                HStack(spacing: 2) {
                    Text(v.rounds.isEmpty ? "Hailback" : "This conversation").font(.system(size: 11.5)).foregroundStyle(Look.muted)
                    Spacer(minLength: 24)
                    PanelButton(icon: "doc.on.doc", help: "Copy the conversation") { v.copy() }
                    PanelButton(icon: "clock.arrow.circlepath", help: "Voice history") { NotificationCenter.default.post(name: .openVoiceHistory, object: nil) }
                    PanelButton(icon: v.pinned ? "pin.fill" : "pin", help: v.pinned ? "Let it close by itself" : "Keep it open") { v.pinned.toggle() }
                    PanelButton(icon: "xmark", help: "Close") { v.dismiss() }
                }
            }
            if !v.rounds.isEmpty {
                ForEach(v.rounds) { r in
                    HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !r.me.isEmpty { Text(r.me).foregroundStyle(Look.muted).lineLimit(2) }
                        if !r.it.isEmpty { Text(r.it).foregroundStyle(Look.ink).lineLimit(3) }
                    }.font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading)
                    PanelButton(icon: "doc.on.doc", help: "Copy this round") { v.copy(r) }.opacity(over == r.id ? 1 : 0)
                    }
                    .contentShape(Rectangle()).onHover { over = $0 ? r.id : (over == r.id ? nil : over) }
                }
                Rectangle().fill(Look.hairline).frame(height: 1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(v.phase == .listening ? Look.bad : v.phase == .question ? Look.needs : Look.muted)
                VStack(alignment: .leading, spacing: 4) {
                    if !v.heard.isEmpty { Text(v.heard).fixedSize(horizontal: false, vertical: true).foregroundStyle(v.message.isEmpty ? Look.ink : Look.muted).lineLimit(2) }
                    // what a yes agrees to is never cut off
                    if !line.isEmpty { Text(line).fontWeight(.medium).foregroundStyle(Look.ink).lineLimit(v.phase == .question || v.phase == .sending ? nil : 5).fixedSize(horizontal: false, vertical: true) }
                    if v.phase == .sending { HStack(spacing: 8) { PanelAnswer(title: "Stop", main: true) { v.cancel() }; hint("or press", "esc", "") } }
                    if v.phase == .question {
                        HStack(spacing: 8) {
                            if v.canAnswer { PanelAnswer(title: "Yes", main: true) { v.click(yes: true) }; PanelAnswer(title: "No", main: false) { v.click(yes: false) } }
                            hint(v.canAnswer ? "or hold" : "Hold", "⌥`", "and answer")
                        }
                    }
                }
            }
            .font(.system(size: 14))
            }
            .multilineTextAlignment(.leading).frame(maxWidth: v.rounds.isEmpty ? nil : .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Look.card, in: RoundedRectangle(cornerRadius: Look.box, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
            .onHover { v.hovering = $0 }
        }
        .frame(width: 560, height: 520)
    }
    private func hint(_ a: String, _ key: String, _ b: String) -> some View {
        HStack(spacing: 6) { Text(a); Keycap(key); if !b.isEmpty { Text(b) } }.font(.system(size: 11.5)).foregroundStyle(Look.muted)
    }
    private var line: String {
        switch v.phase {
        case .listening: return v.heard.isEmpty ? "Listening…" : ""
        case .thinking: return !v.message.isEmpty ? v.message : v.heard.isEmpty ? "…" : "Working it out…"
        default: return v.message
        }
    }
    private var icon: String {
        switch v.phase {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .question: return "questionmark.circle"
        case .sending: return "paperplane"
        default: return "waveform"
        }
    }
}

extension Notification.Name { static let openVoiceHistory = Notification.Name("openVoiceHistory") }
