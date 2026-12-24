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
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 170), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Voice control")
        p.contentView = NSHostingView(rootView: VoiceView())
        return p
    }
}

private struct VoiceView: View {
    @ObservedObject private var v = VoiceControl.shared

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(v.phase == .listening ? Look.bad : v.phase == .question ? Look.needs : Look.muted)
                VStack(alignment: .leading, spacing: 4) {
                    if !v.heard.isEmpty { Text(v.heard).foregroundStyle(v.message.isEmpty ? Look.ink : Look.muted).lineLimit(2) }
                    if !line.isEmpty { Text(line).fontWeight(.medium).foregroundStyle(Look.ink).lineLimit(5) }
                    if v.phase == .sending { HStack(spacing: 6) { Text("Press"); Keycap("esc"); Text("to stop") }.font(.system(size: 11.5)).foregroundStyle(Look.muted) }
                    if v.phase == .question { HStack(spacing: 6) { Text("Hold"); Keycap("⌥`"); Text("and answer") }.font(.system(size: 11.5)).foregroundStyle(Look.muted) }
                }
            }
            .font(.system(size: 14)).multilineTextAlignment(.leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Look.card, in: RoundedRectangle(cornerRadius: Look.box, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
        }
        .frame(width: 520, height: 170)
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
