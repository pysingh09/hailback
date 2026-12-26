import AppKit
import SwiftUI

/// What goes with the avatar: updates of your chats above it, and, when the pointer is on it, buttons below it: New Chat, Talk,
/// reading replies aloud, Open Hailback. New Chat and Reply open a small message box in the same place, without bringing Hailback forward.
@MainActor
final class AvatarBar: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = AvatarBar()
    enum Writing: Equatable { case new, reply(String) }
    @Published private(set) var rows: [AvatarRow] = []
    @Published private(set) var over = false
    @Published private(set) var writing: Writing?
    @Published private(set) var sending = false
    @Published private(set) var problem = ""
    @Published private(set) var above = true  // the updates are over the avatar; under it when there's no room
    @Published var text = ""
    private(set) weak var store: Store?
    private var news = AvatarNews()
    private var top: BarPanel?, bottom: BarPanel?
    private var lastOver = Date.distantPast
    static let most = 3, width = 308.0, tall = 236.0, low = 48.0

    func attach(_ s: Store) {
        store = s
        let a = AvatarPanel.shared
        a.onChats = { [weak self] c in self?.update(c) }
        a.onTick = { [weak self] m in self?.tick(m) }
        Desk.shared.attach(s)
        a.onHide = { [weak self] in self?.hide() }
    }

    private func update(_ c: [AvatarChat]) {
        let open = NSApp.windows.contains { $0.isKeyWindow && $0.canBecomeMain } ? store?.selected : nil  // its window, not the message box here
        let new = news.update(c, now: Date().timeIntervalSince1970, open: open).filter { session($0.id) != nil }  // only chats in your list: a click must be able to open it
        if new != rows { rows = new }
    }
    func session(_ id: String) -> Session? { store?.sessions.first { $0.id == id } }

    // MARK: where it is

    /// Every frame of the avatar: follow it, and show the buttons while the pointer is on it or them.
    private func tick(_ m: NSPoint) {
        let a = AvatarPanel.shared
        guard let f = a.figure, let area = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: f.midX, y: f.midY)) })?.visibleFrame, !a.dragging else {
            top?.orderOut(nil); if writing == nil { bottom?.orderOut(nil) }; return
        }
        let pill = NSRect(x: f.midX - 125, y: f.minY - 44, width: 250, height: 48)
        if a.over || writing != nil || (over && pill.contains(m)) { lastOver = Date() }
        let on = Date().timeIntervalSince(lastOver) < 0.35
        if on != over { over = on }

        let x = max(area.minX + 8, min(area.maxX - 8 - Self.width, f.midX - Self.width / 2)), y = max(area.minY, f.minY - 4 - Self.low)
        let b = bottom ?? make(AnyView(BarView(bar: self)), Self.low); bottom = b
        // the buttons stay under the figure; the wider message box is what moves in from the screen's edge
        place(b, NSPoint(x: writing == nil ? f.midX - Self.width / 2 : x, y: y))
        let up = f.maxY + 4 + 230 <= area.maxY
        if up != above { above = up }
        let t = top ?? make(AnyView(RowsView(bar: self)), Self.tall); top = t
        if Desk.shared.visible { t.orderOut(nil); return }  // its card says what these do
        place(t, NSPoint(x: x, y: up ? f.maxY + 4 : y - 4 - Self.tall))
    }
    private func place(_ p: NSPanel, _ o: NSPoint) {
        if p.frame.origin != o { p.setFrameOrigin(o) }
        if !p.isVisible { p.orderFrontRegardless() }
    }
    private func hide() { writing = nil; text = ""; over = false; top?.orderOut(nil); bottom?.orderOut(nil) }
    private func make(_ v: AnyView, _ h: Double) -> BarPanel {
        let p = BarPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: h), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .floating
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        // like VoicePanel: ignoresMouseEvents is never set, so clicks on the see-through part go to what is under it
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Avatar"); p.delegate = self
        p.contentView = BarHost(rootView: v)
        return p
    }

    // MARK: what the buttons do

    func open(_ r: AvatarRow) { news.dismiss(r.id); rows.removeAll { $0.id == r.id }; AvatarPanel.shared.open(r.id) }
    func dismiss(_ r: AvatarRow) { news.dismiss(r.id); rows.removeAll { $0.id == r.id } }
    /// Only a chat with a terminal, and never one that shows a question: the message's Enter would pick an answer.
    func canReply(_ r: AvatarRow) -> Bool { r.kind != .approval && session(r.id)?.tty?.isEmpty == false }

    func newChat() {
        if let f = UserDefaults.standard.string(forKey: Prefs.defaultFolder), FileManager.default.fileExists(atPath: f) { write(.new); return }
        AvatarPanel.shared.open(nil); store?.newChat()  // no usual folder: Hailback asks for one
    }
    func write(_ w: Writing) {
        problem = ""; if writing != w { text = "" }
        writing = w; bottom?.takesKeys = true; bottom?.makeKeyAndOrderFront(nil)
    }
    func stopWriting() {
        guard writing != nil else { return }
        writing = nil; text = ""; problem = ""
        bottom?.takesKeys = false
        if bottom?.isKeyWindow == true { bottom?.orderOut(nil) }  // the keyboard goes back to the app you were in; tick() shows it again
    }
    func windowDidResignKey(_ n: Notification) { if n.object as? NSPanel === bottom, text.isEmpty, !sending { stopWriting() } }

    func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let w = writing, !t.isEmpty, !sending else { return }
        sending = true; problem = ""
        Task {
            let wrong: String?
            switch w {
            case .new: wrong = await start(t)
            case .reply(let id): wrong = await reply(t, to: id)
            }
            sending = false
            if let wrong { problem = wrong } else if writing == w { stopWriting() }
        }
    }
    private func start(_ t: String) async -> String? {
        let d = UserDefaults.standard, agent = d.string(forKey: Prefs.defaultAgent) ?? "claude-code"
        let r = try? await HailbackAPI.shared.post("api/new", ["path": d.string(forKey: Prefs.defaultFolder) ?? "", "agent": agent == "shell" ? "claude-code" : agent, "prompt": t, "terminal_tab": false])
        guard r?["ok"] as? Bool == true else { return r?["error"] as? String ?? "Hailback's server didn't answer" }
        store?.refresh()
        return nil
    }
    private func reply(_ t: String, to id: String) async -> String? {
        guard let now = try? await HailbackAPI.shared.avatarChats() else { return "Hailback's server didn't answer" }
        guard let c = now.first(where: { $0.id == id }), let tty = session(id)?.tty, !tty.isEmpty else { return "That chat has ended" }
        if c.state == "approval" { return "It's asking you something now: open it" }
        let r = try? await HailbackAPI.shared.post("api/send", ["tty": tty, "text": t])
        return r?["ok"] as? Bool == true ? nil : r?["error"] as? String ?? "Hailback's server didn't answer"
    }
}

/// Takes the keyboard only while you write in it.
private final class BarPanel: NSPanel {
    var takesKeys = false
    override var canBecomeKey: Bool { takesKeys }
}
private final class BarHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct Glass: ViewModifier {
    let r: CGFloat
    func body(content: Content) -> some View {
        content.background(Look.card, in: RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(Look.hairline))
    }
}

private struct BarButton: View {
    let icon: String, help: String
    var color = Look.ink
    let act: () -> Void
    @State private var on = false
    var body: some View {
        Button(action: act) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(color).frame(width: 34, height: 28)
                .background(on ? Look.hover : .clear, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).onHover { on = $0 }.help(help).accessibilityLabel(help)
    }
}

/// Under the avatar: the buttons, the message box, or a dash that says there's news while the updates are hidden.
private struct BarView: View {
    @AppStorage(Prefs.desk) private var desk = false
    @ObservedObject var bar: AvatarBar
    @ObservedObject private var voice = VoiceControl.shared
    @ObservedObject private var speaker = Speaker.shared
    @ObservedObject private var dictation = Dictation.shared
    @AppStorage(Prefs.autoRead) private var aloud = false
    @AppStorage(Prefs.avatarNews) private var showNews = true
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if bar.writing != nil { box }
            else if bar.over || dictation.phase == .recording { buttons.transition(.opacity) }
            else if !showNews, let r = bar.rows.first { Capsule().fill(r.color).frame(width: 22, height: 4).accessibilityLabel(r.word) }
        }
        .animation(still ? nil : .easeOut(duration: 0.15), value: bar.over)
        .frame(width: AvatarBar.width, height: AvatarBar.low, alignment: .top)
    }
    private var buttons: some View {
        HStack(spacing: 0) {
            BarButton(icon: "square.and.pencil", help: "New chat") { bar.newChat() }
            if VoiceControl.on, VoiceControl.keepsGoing {
                BarButton(icon: voice.talking ? "xmark" : "waveform", help: voice.talking ? "End the conversation" : "Talk to Hailback", color: voice.talking ? Look.bad : Look.ink) { voice.tap() }
            }
            // one click: replies are read aloud, or not; what is being read stops too
            if !aloud, let id = speaker.speakingID, id != "voice" { BarButton(icon: "stop.fill", help: "Stop reading", color: Look.news) { speaker.stop() } }
            else { BarButton(icon: aloud ? "speaker.wave.2.fill" : "speaker.slash", help: aloud ? "Replies are read aloud: turn off (⇧⌘L)" : "Read replies aloud (⇧⌘L)", color: aloud ? Look.news : Look.muted) { Store.setAutoRead(!aloud) } }
            if dictation.phase == .recording, let s = bar.store { BarButton(icon: "stop.circle.fill", help: "Stop dictating (⇧⌘D)", color: Look.bad) { dictation.toggle(s) } }  // stays in view while the microphone is on
            if desk { BarButton(icon: "tray.full", help: "The Desk: what needs you, right here") { Desk.shared.toggle() } }
            BarButton(icon: "macwindow", help: "Open Hailback") { AvatarPanel.shared.open() }
            if !bar.rows.isEmpty { BarButton(icon: showNews ? "chevron.down" : "chevron.up", help: showNews ? "Hide updates" : "Show updates", color: Look.muted) { showNews.toggle() } }
        }
        .padding(3).modifier(Glass(r: 17))
    }
    private var box: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                TextField(hint, text: $bar.text).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Look.ink)
                    .focused($typing).onSubmit { bar.send() }.onExitCommand { bar.stopWriting() }.disabled(bar.sending)
                Button { bar.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Look.onAction).frame(width: 22, height: 22).background(Look.action, in: Circle())
                }.buttonStyle(.plain).disabled(bar.sending || bar.text.isEmpty).opacity(bar.sending || bar.text.isEmpty ? 0.35 : 1).help("Send").accessibilityLabel("Send")
            }
            if !bar.problem.isEmpty { Text(bar.problem).font(.system(size: 10.5)).foregroundStyle(Look.bad).lineLimit(1) }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5).modifier(Glass(r: 17))
        .onAppear { typing = true }.onChange(of: bar.writing) { _, _ in typing = true }
    }
    private var hint: String {
        if case .reply(let id) = bar.writing { return "Reply to \(bar.session(id)?.title ?? "this chat")" }
        return "New chat: what should it do?"
    }
}

/// Above the avatar: what needs you and what finished.
private struct RowsView: View {
    @ObservedObject var bar: AvatarBar
    @ObservedObject private var voice = VoiceControl.shared
    @AppStorage(Prefs.avatarNews) private var showNews = true
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 6) {
            if showNews, !voice.talking, voice.phase == .idle {  // in a conversation its own panel lists the tasks
                if bar.rows.count > AvatarBar.most { Text("\(bar.rows.count - AvatarBar.most) more").font(.system(size: 11)).foregroundStyle(Look.muted).padding(.horizontal, 10).padding(.vertical, 3).modifier(Glass(r: 10)) }
                ForEach(bar.rows.prefix(AvatarBar.most).reversed()) { NewsRow(bar: bar, row: $0) }  // the most urgent one nearest the avatar
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.2), value: bar.rows.map(\.id))
        .frame(width: AvatarBar.width, height: AvatarBar.tall, alignment: bar.above ? .bottom : .top)
    }
}

private struct NewsRow: View {
    @ObservedObject var bar: AvatarBar
    let row: AvatarRow
    @State private var on = false

    var body: some View {
        let s = bar.session(row.id)
        HStack(spacing: 2) {
            Button { bar.open(row) } label: {
                HStack(spacing: 8) {
                    icon.frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s?.title ?? "Chat").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Look.ink).lineLimit(1)
                        Text(line(s)).font(.system(size: 11.5)).foregroundStyle(row.kind == .approval ? Look.needs : Look.muted).lineLimit(2).multilineTextAlignment(.leading)
                    }.truncationMode(.tail)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open this chat").accessibilityLabel("\(s?.title ?? "Chat"), \(row.word)")
            if on {
                if bar.canReply(row) { BarButton(icon: "arrowshape.turn.up.left", help: "Reply", color: Look.muted) { bar.write(.reply(row.id)) } }
                BarButton(icon: "xmark", help: "Dismiss", color: Look.muted) { bar.dismiss(row) }
            }
        }
        .padding(.leading, 12).padding(.trailing, on ? 6 : 12).padding(.vertical, 7).fixedSize(horizontal: false, vertical: true).modifier(Glass(r: 16))
        .onHover { on = $0 }
    }
    @ViewBuilder private var icon: some View {
        switch row.kind {
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(row.color)
        case .approval, .needs: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13)).foregroundStyle(row.color)
        }
    }
    private func line(_ s: Session?) -> String {
        switch row.kind {
        case .approval:
            let p = s?.pending_tool, q = p?.questions?.first?.question ?? p?.screen_menu?.question ?? p?.brief ?? ""
            return q.isEmpty ? "Needs your approval" : AvatarNews.line(q, asks: false)
        case .needs, .done:
            let t = AvatarNews.line(s?.last_reply ?? "", asks: row.kind == .needs)
            return t.isEmpty ? row.word : t
        }
    }
}

private extension AvatarRow {
    var color: Color { kind == .done ? Look.works : Look.needsDot }
    var word: String { kind == .done ? "Finished" : kind == .needs ? "Needs you" : "Needs your approval" }
}
