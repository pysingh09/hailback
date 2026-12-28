import AppKit
import SwiftUI

/// The small panel at the bottom of the screen while you talk. Never takes the keyboard from the app you're in.
@MainActor
final class VoicePanel {
    static let shared = VoicePanel()
    private var panel: NSPanel?
    let side = Side()
    final class Side: ObservableObject { @Published var corner = Alignment.bottom }  // where the card sits in the window

    func show() {
        let p = panel ?? make()
        panel = p
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let w = p.frame.width, h = p.frame.height
        // beside the avatar, like a speech bubble, on the side with room; without one, at the bottom of the screen
        if let a = AvatarPanel.shared.place, let f = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: a.midX, y: a.midY)) })?.visibleFrame {
            let (o, corner) = Self.beside(a, in: f, NSSize(width: w, height: h))
            side.corner = corner; p.setFrameOrigin(o)
        } else if let f = screen?.visibleFrame {
            side.corner = .bottom
            p.setFrameOrigin(NSPoint(x: f.midX - w / 2, y: f.minY + 60))
        }
        AvatarPanel.shared.onMove = { [weak self] in self?.follow(); Desk.shared.follow() }
        p.orderFrontRegardless()
    }
    func hide() { panel?.orderOut(nil) }
    /// The avatar was dragged: the conversation goes with it.
    func follow() { if panel?.isVisible == true { show() } }

    nonisolated static let card = 432.0
    /// Level with the avatar, 16 points from it: on its left, or on its right when there's no room; it grows away from the nearer edge of the screen.
    static func beside(_ a: NSRect, in f: NSRect, _ window: NSSize, card: Double = card) -> (NSPoint, Alignment) {
        let ball = 56.0, gap = 16.0, left = a.midX - ball - gap - card >= f.minX, high = a.midY > f.midY
        let y = high ? min(f.maxY - 8, a.midY + ball) - window.height : max(f.minY + 8, a.midY - ball)
        return (NSPoint(x: left ? a.midX - ball - gap - window.width : a.midX + ball + gap, y: y),
                high ? (left ? .topTrailing : .topLeading) : (left ? .bottomTrailing : .bottomLeading))
    }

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
    @ObservedObject private var side = VoicePanel.shared.side
    @ObservedObject private var speaker = Speaker.shared
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var over: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !v.talking, !v.rounds.isEmpty || v.phase == .note || v.phase == .question {
                HStack(spacing: 2) {
                    Text(v.rounds.isEmpty ? "Hailback" : "This conversation").font(.system(size: 11.5)).foregroundStyle(Look.muted)
                    Spacer(minLength: 24)
                    tools
                    PanelButton(icon: v.pinned ? "pin.fill" : "pin", help: v.pinned ? "Let it close by itself" : "Keep it open") { v.pinned.toggle() }
                    PanelButton(icon: "xmark", help: "Close") { v.dismiss() }
                }
            }
            if !v.holding {  // waiting for a result: only the bar
            ForEach(v.rounds) { r in
                VStack(alignment: .leading, spacing: 6) {
                    if !r.me.isEmpty { mine(r.me, 2) }
                    HStack(alignment: .top, spacing: 8) {
                        Text(r.it).foregroundStyle(Look.muted).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                        PanelButton(icon: "doc.on.doc", help: "Copy this round") { v.copy(r) }.opacity(over == r.id ? 1 : 0)
                    }
                }
                .font(.system(size: 12.5)).contentShape(Rectangle()).onHover { over = $0 ? r.id : (over == r.id ? nil : over) }
            }
            if !v.heard.isEmpty { mine(v.heard, 4).font(.system(size: 14)) }
            // what a yes agrees to is never cut off
            if !v.message.isEmpty {
                Text(v.message).font(.system(size: 14, weight: .medium)).foregroundStyle(Look.ink).frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(v.phase == .question || v.phase == .sending || v.canAnswer ? nil : 6).fixedSize(horizontal: false, vertical: true)
            }
            }
            if v.phase == .sending { HStack(spacing: 8) { PanelAnswer(title: "Stop", main: true) { v.cancel() }; hint("or press", "esc", "") } }
            if v.canAnswer || v.phase == .question {
                HStack(spacing: 8) {
                    if v.canAnswer { PanelAnswer(title: "Yes", main: true) { v.click(yes: true) }; PanelAnswer(title: "No", main: false) { v.click(yes: false) } }
                    if !v.talking { hint(v.canAnswer ? "or hold" : "Hold", "⌥`", "and answer") }
                }
            }
            if !v.jobs.isEmpty { jobs }
            if v.talking || v.phase == .listening || v.phase == .thinking { bar }
        }
        .multilineTextAlignment(.leading).frame(width: VoicePanel.card - 32, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Look.card, in: RoundedRectangle(cornerRadius: Look.box, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
        .onHover { v.hovering = $0 }
        .animation(still ? nil : .easeOut(duration: 0.18), value: v.phase)
        .frame(width: 560, height: 520, alignment: side.corner)
    }
    /// What you say, as it is heard: on the right, like in a chat.
    private func mine(_ t: String, _ lines: Int) -> some View {
        Text(t).foregroundStyle(Look.ink).lineLimit(lines).truncationMode(.head).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Look.hairline, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
    }
    @ViewBuilder private var tools: some View {
        PanelButton(icon: "doc.on.doc", help: "Copy the conversation") { v.copy() }
        PanelButton(icon: "clock.arrow.circlepath", help: "Voice history") { NotificationCenter.default.post(name: .openVoiceHistory, object: nil) }
    }
    /// The tasks you gave, and how far each is. A click opens the chat that does it.
    private var jobs: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !v.holding { Rectangle().fill(Look.hairline).frame(height: 1).padding(.bottom, 2) }
            if v.jobs.count > 1 { Text(v.tally).font(.system(size: 11.5)).foregroundStyle(Look.muted) }
            ForEach(v.jobs.suffix(5)) { j in
                Button { v.open(j) } label: {
                    HStack(spacing: 8) {
                        Group {
                            switch j.state {
                            case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Look.works)
                            case .queued: Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Look.muted)
                            case .gone: Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(Look.muted)
                            default: Circle().fill(j.state == .needsYou ? Look.needsDot : Look.worksDot).frame(width: 7, height: 7)
                            }
                        }.frame(width: 12)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(j.text).foregroundStyle(j.state == .done ? Look.muted : Look.ink).lineLimit(1).truncationMode(.tail)
                            Text(j.name).font(.system(size: 11)).foregroundStyle(Look.muted).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 8)
                        Text(j.state.rawValue).fixedSize().foregroundStyle(j.state == .needsYou ? Look.needs : Look.muted)
                        if j.state == .running || j.state == .queued { Text(j.since, style: .timer).monospacedDigit().foregroundStyle(Look.muted).frame(width: 44, alignment: .trailing) }
                    }.font(.system(size: 12.5)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open this chat").accessibilityLabel("\(j.text), \(j.name), \(j.state.rawValue)")
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.25), value: v.jobs)
    }
    /// Like a call: who has the turn, and the way out.
    private var bar: some View {
        HStack(spacing: 6) {
            Wave(turn: v.holding ? .thinking : turnNow, still: still).frame(width: 34, height: 20)
            Text(v.holding ? v.waitingFor : turnNow == .speaking && v.canCutIn ? "Speaking, you can cut in" : turnNow.rawValue).font(.system(size: 12.5)).foregroundStyle(Look.muted).lineLimit(1)
            Spacer(minLength: 12)
            if v.talking {
                if turnNow == .speaking && !v.holding { PanelButton(icon: "stop.fill", help: "Stop talking and listen (or tap ⌥`)") { v.interrupt() } }
                tools
                PanelButton(icon: v.muted || v.holding ? "mic.slash.fill" : "mic.fill", help: v.muted || v.holding ? "Turn the microphone on" : "Mute the microphone") { v.toggleMute() }
                Button { v.dismiss() } label: {
                    Text("End").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 24)
                        .background(Look.bad, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).help("End the conversation").padding(.leading, 4)
            }
        }
    }
    fileprivate enum Turn: String { case listening = "Listening", thinking = "Thinking", speaking = "Speaking", muted = "Microphone off", waiting = "One moment" }
    private var turnNow: Turn {
        if v.phase == .listening { return .listening }
        if speaker.speakingID != nil { return .speaking }
        if v.phase == .thinking { return .thinking }
        return v.muted ? .muted : .waiting
    }
    private func hint(_ a: String, _ key: String, _ b: String) -> some View {
        HStack(spacing: 6) { Text(a); Keycap(key); if !b.isEmpty { Text(b) } }.font(.system(size: 11.5)).foregroundStyle(Look.muted)
    }
}

/// Five bars that move with the real sound: yours at the microphone, or its voice.
private struct Wave: View {
    let turn: VoiceView.Turn, still: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: turn == .muted || turn == .waiting)) { c in
            let t = c.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(turn == .listening ? Look.bad : turn == .speaking ? Look.ink : Look.muted).frame(width: 3.5, height: height(i, t))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }.accessibilityHidden(true)
    }
    private func height(_ i: Int, _ t: Double) -> Double {
        let x = Double(i), sway = still ? 0.8 : 0.55 + 0.45 * sin(t * 9 + x * 1.9)
        switch turn {
        case .listening: return 4 + 16 * Double(LiveSpeech.level) * sway
        case .speaking: return 4 + 16 * (Speaker.shared.level ?? 0.5) * sway
        case .thinking: return still ? 4 : 4 + 5 * max(0, sin(t * 4 - x * 0.8))
        default: return 4
        }
    }
}

extension Notification.Name { static let openVoiceHistory = Notification.Name("openVoiceHistory") }
