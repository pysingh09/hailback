import AppKit
import MetalKit
import SwiftUI

/// The Desk: one place for all your chats, a card beside the avatar, over whatever app you're in. It brings you one card at a time, and your answer goes to that chat.
/// Asks the server only while its window is open; closed, no summaries are made.
@MainActor
final class Desk: ObservableObject {
    static let shared = Desk()
    enum Target: Equatable { case chat(String), anyone }
    struct Said: Equatable { let me: String, it: String }

    @Published private(set) var queue = DeskQueue()
    @Published private(set) var loaded = false
    @Published private(set) var trouble = ""      // the server doesn't answer, or is too old
    @Published private(set) var said: Said?       // the last exchange
    @Published private(set) var problem = ""      // why the last answer didn't go
    @Published private(set) var busy = false
    @Published private(set) var asking: (question: String, decision: [String: Any])?  // what a typed command would do
    @Published private(set) var whole: (key: String, text: String)?  // everything the chat said, when you asked for it
    @Published var target = Target.anyone  // Hailback decides, until you pick a chat
    @Published private(set) var avatar = AvatarState()
    @Published private var drafts: [String: String] = [:]  // per card: words typed for one chat never move to another
    private(set) var panel: NSPanel?
    @Published private(set) var corner = Alignment.bottomTrailing  // where the card sits in its see-through window: next to the avatar
    @Published private(set) var ownAvatar = false                  // the floating one is off, so the card has one
    private weak var store: Store?
    private var mind = AvatarMind(), timer: Timer?, asked = 0.0, loading = false

    var now: Double { Date().timeIntervalSince1970 }
    var ready: Bool { !busy && queue.ready(now) }
    var visible: Bool { panel.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }
    /// It's on screen: its card says what a notification would, and what you say goes with that card.
    static var inFront: Bool { shared.visible }
    /// You're typing or clicking in it, so the chat open in Hailback isn't being read.
    static var hasKeys: Bool { shared.panel?.isKeyWindow == true }

    func attach(_ s: Store) {
        store = s
        if let z = UserDefaults.standard.array(forKey: Prefs.deskSize) as? [Double], z.count == 2 { chosen = DeskSize(width: z[0], height: z[1]) }
        spot = (UserDefaults.standard.array(forKey: Prefs.deskSpot) as? [Double]).flatMap(DeskSpot.init(saved:))
        VoiceControl.shared.desk = .init(front: { Desk.inFront }, card: { [weak self] in self?.spokenCard }, own: { [weak self] in self?.own($0) },
                                         done: { [weak self] in self?.spoken($0, $1, $2) }, later: { [weak self] in self?.later() })
    }
    func toggle() { if panel?.isVisible == true { close() } else { open() } }
    func open() {
        guard UserDefaults.standard.bool(forKey: Prefs.desk), let store else { return }
        let p = panel ?? make(store); panel = p
        VoicePanel.shared.hide(); place()
        AvatarPanel.shared.onMove = { Desk.shared.follow(); VoicePanel.shared.follow() }
        p.makeKeyAndOrderFront(nil)  // it takes the keyboard without bringing Hailback forward
        start()
    }
    /// The keyboard goes back to the app you were in.
    func close() { pause(); panel?.orderOut(nil) }

    @Published private(set) var chosen = DeskSize()
    @Published private(set) var size = DeskSize.usual  // its window; the card is 8 points smaller on each side
    var shown = 0.0                                    // how high the card is now
    private var grabbed: (at: NSPoint, size: CGSize, was: DeskSize)?

    private var spot: DeskSpot?                        // where you dragged it to; nil is beside the avatar
    private var held: (at: NSPoint, card: NSRect)?

    private static func screen(_ p: NSPoint) -> NSRect? { NSScreen.screens.first { $0.frame.contains(p) }?.visibleFrame }
    /// The part of its window that you see.
    private var card: NSRect {
        guard let f = panel?.frame else { return .zero }
        let h = shown > 0 ? min(shown, f.height - 16) : f.height - 16
        return NSRect(x: f.minX + 8, y: corner == .topLeading || corner == .topTrailing ? f.maxY - 8 - h : f.minY + 8, width: f.width - 16, height: h)
    }
    /// Its screen, the corner that stays put, and how big its window can get from there.
    private func frame() -> (area: NSRect, corner: Alignment, room: CGSize)? {
        if let s = spot, let f = Self.screen(s.at) { return (f, s.corner, s.room(in: f)) }
        guard let a = AvatarPanel.shared.place else {
            guard let f = (panel?.isVisible == true ? panel?.screen?.visibleFrame : Self.screen(NSEvent.mouseLocation)) ?? NSScreen.main?.visibleFrame else { return nil }
            return (f, .topTrailing, CGSize(width: f.width - 16, height: f.height - 16))
        }
        guard let f = Self.screen(NSPoint(x: a.midX, y: a.midY)) ?? NSScreen.main?.visibleFrame else { return nil }
        return (f, corner, CGSize(width: max(a.midX - 72 - f.minX, f.maxX - a.midX - 72), height: f.height - 16))
    }
    private func place() {
        guard let p = panel, let b = frame() else { return }
        let a = AvatarPanel.shared.place, f = b.area
        if ownAvatar != (a == nil) { ownAvatar = a == nil }
        let s = chosen.window(room: b.room.width, tallest: b.room.height)
        var o = NSPoint(x: f.maxX - s.width - 8, y: f.maxY - s.height - 8), c = b.corner
        if let spot, Self.screen(spot.at) != nil { o = spot.origin(s) }
        else {
            if let a { (o, c) = VoicePanel.beside(a, in: f, s, card: s.width) }
            o.x = max(f.minX, min(o.x, f.maxX - s.width)); o.y = max(f.minY, min(o.y, f.maxY - s.height))
        }
        if corner != c { corner = c }
        if size != s { size = s }
        let to = NSRect(origin: o, size: s)
        if p.frame != to { p.setFrame(to, display: true) }
    }
    /// The free edges, or the corner between them, are dragged. `x` and `y`: whether it changes the width and the height.
    func resize(_ m: NSPoint, x: Bool, y: Bool) {
        guard let g = grabbed else { grabbed = (m, CGSize(width: size.width, height: card.height + 16), chosen); return }
        guard let b = frame() else { return }
        let trailing = corner == .topTrailing || corner == .bottomTrailing, top = corner == .topTrailing || corner == .topLeading
        var wide = b.room.width
        if spot == nil, let a = AvatarPanel.shared.place { wide = trailing ? a.midX - 72 - b.area.minX : b.area.maxX - a.midX - 72 }  // it stays on its side of the avatar
        let d = CGSize(width: x ? (trailing ? g.at.x - m.x : m.x - g.at.x) : 0, height: y ? (top ? g.at.y - m.y : m.y - g.at.y) : 0)
        chosen = .dragged(g.was, from: g.size, by: d, room: wide, tallest: b.room.height)
        place()
    }
    func resized() { grabbed = nil; UserDefaults.standard.set([chosen.width, chosen.height], forKey: Prefs.deskSize) }
    func usualSize() { chosen = DeskSize(); resized(); place() }

    /// The card itself is dragged: it stays where you leave it, also when the avatar moves.
    func move(_ m: NSPoint) {
        guard let h = held else { held = (m, card); return }
        guard spot != nil || hypot(m.x - h.at.x, m.y - h.at.y) > 3, let f = Self.screen(m) else { return }  // a click isn't a drag
        spot = DeskSpot(h.card.offsetBy(dx: m.x - h.at.x, dy: m.y - h.at.y), in: f)
        place()
    }
    func moved() { held = nil; if let s = spot { UserDefaults.standard.set(s.saved, forKey: Prefs.deskSpot) } }
    func besideAvatar() { held = nil; spot = nil; UserDefaults.standard.removeObject(forKey: Prefs.deskSpot); place() }

    private func make(_ s: Store) -> NSPanel {
        let p = DeskPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .floating
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        // like VoicePanel: ignoresMouseEvents is never set, so clicks on the see-through part go to what is under it
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.title = "Desk"; p.setAccessibilityLabel("Desk")
        p.contentView = DeskHost(rootView: AnyView(DeskView().environmentObject(s)))
        return p
    }
    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick()
    }
    private func pause() { VoiceControl.shared.leaveDesk(); timer?.invalidate(); timer = nil }

    /// Every second. The cards every 2 s, or every 10 s while something covers it, so they're ready when you look.
    private func tick() {
        guard timer != nil else { return }  // closed meanwhile
        place()  // the avatar was dragged, turned on or off, or the screen changed
        if visible, ownAvatar { Task { if let c = try? await HailbackAPI.shared.avatarChats() { let s = mind.update(c, now: now); if s != avatar { avatar = s } } } }
        if now - asked >= (visible ? 2 : 10) { load() }
    }
    /// Every frame while you drag the avatar.
    func follow() { if panel?.isVisible == true { place() } }
    func load() {
        guard !loading else { return }
        loading = true; asked = now
        Task {
            defer { loading = false }
            do {
                var n = try await HailbackAPI.shared.desk()
                // one "seen" for the whole app: a finished chat you've opened isn't news here
                if let s = store { n.finished.removeAll { c in s.sessions.contains { $0.id == c.sid && !s.finishedUnseen($0) } } }
                let was = queue.key
                if n != queue.news || !loaded { queue.update(n, now: now); afterChange(was) }
                loaded = true; readAloud(); if !trouble.isEmpty { trouble = "" }
            } catch {
                trouble = (error as NSError).code == 404 ? "The Hailback server is older than this app: update it to use the Desk." : "Hailback's server didn't answer."
            }
        }
    }
    private func afterChange(_ was: String?) {
        guard queue.key != was || queue.movedOn else { return }
        if queue.key != was { target = .anyone; whole = nil; problem = ""; if let i = queue.item { DeskUse.note("shown", i) } }
        // the buttons come alive a moment later
        Task { try? await Task.sleep(for: .seconds(DeskQueue.settle + 0.05)); objectWillChange.send() }
    }

    // MARK: voice

    private var readKey = ""      // the card that was read aloud last
    private var again = false
    private var spokenCard: [String: Any]? {
        guard queue.ready(now) else { return nil }  // it only just came: your words were for the one before
        let c: DeskCard
        switch queue.item { case .card(let x)?: c = x; case .finished(let f)? where f.count == 1: c = f[0]; default: return nil }
        return ["sid": c.sid, "view": c.view, "print": c.print, "say": [c.say, c.yes.isEmpty ? c.ask : c.yes].joined(separator: " "), "kind": c.kind]
    }
    /// A new card is read out in a conversation held here, or while replies are read aloud. Only with the Desk in front.
    private func readAloud() {
        let v = VoiceControl.shared, talk = v.atDesk && v.talking
        guard Desk.inFront, talk || UserDefaults.standard.bool(forKey: Prefs.autoRead), !Prefs.inQuietHours() || talk else { return }
        let waits: Bool = switch queue.item { case .card(let c)?: c.summary == "making"; case .finished(let f)?: f.count == 1 && f[0].summary == "making"; case nil: false }
        let key = queue.item.map { $0.key + ($0.key == "finished" ? "" : $0.stamp) } ?? ""
        guard !waits, key != readKey || again else { return }
        guard !key.isEmpty || talk else { readKey = key; return }
        if talk { guard v.canHear else { return } }  // you're speaking, or it waits for your yes: after that
        readKey = key; again = false
        let t = DeskQueue.aloud(queue.item)
        if talk { if v.mainSaid(t) { Speaker.shared.enqueue(t, id: "voice") } } else { Speaker.shared.enqueue(t, id: "desk") }
    }
    private func own(_ t: String) -> String? {
        switch DeskQueue.own(t, queue.item) {
        case .later?: later(); return "Okay, later."
        case .gotIt?: gotIt(); return "Okay."
        case .again?: again = true; return "Okay."
        case nil: return nil
        }
    }
    /// Something you said was carried out.
    private func spoken(_ me: String, _ it: String, _ sid: String?) {
        said = Said(me: me, it: it)
        if let i = queue.item, i.key == sid || { if case .finished(let f) = i { return f.count == 1 && f[0].sid == sid }; return false }() {
            let was = queue.key; DeskUse.note("answered", i); queue.done(i, now: now); afterChange(was)
        }
        asked = now - 1
    }

    // MARK: answers

    private var slot: String { queue.key ?? "" }
    var draft: String { get { drafts[slot] ?? "" } set { drafts[slot] = newValue } }

    /// Chats a message can go to.
    var chats: [DeskChat] { queue.news.chats }
    private func chat(_ sid: String) -> DeskChat? { chats.first { $0.sid == sid } }
    /// Where typed words go, and what is left of them: shown before you send.
    var address: (target: Target, text: String) {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = DeskQueue.addressed(t, chats) { return (.chat(a.sid), a.text) }
        if target != .anyone { return (target, t) }
        if case .card(let c)? = queue.item, DeskQueue.answers(t, queue.item) { return (.chat(c.sid), t) }
        return (.anyone, t)
    }
    func name(_ t: Target) -> String {
        guard case .chat(let sid) = t else { return "Hailback decides" }
        return chat(sid)?.title ?? queue.news.cards.first { $0.sid == sid }?.title ?? "that chat"
    }

    private func run(_ me: String, _ done: String, card: DeskQueue.Item?, _ work: @escaping () async -> String?) {
        guard !busy else { return }
        busy = true; problem = ""
        let from = slot
        Task {
            let wrong = await work()
            busy = false
            if let wrong { problem = wrong; load(); return }
            said = Said(me: me, it: done); drafts[from] = nil; target = .anyone; asking = nil
            if let card { let was = queue.key; DeskUse.note("answered", card); queue.done(card, now: now); afterChange(was) }
            store?.refresh(); asked = now - 1  // look again in a second
        }
    }
    private static func post(_ path: String, _ body: [String: Any]) async -> String? {
        guard let r = try? await HailbackAPI.shared.post(path, body) else { return "Hailback's server didn't answer, so I can't tell if it went. Open the chat and check." }
        if r["ok"] as? Bool == true { return nil }
        let e = r["error"] as? String ?? "It didn't work."
        return e == "changed" ? "That chat has moved on, so nothing was sent. This is what it says now." : e.prefix(1).uppercased() + e.dropFirst() + (e.hasSuffix(".") ? "" : ".")
    }

    /// Yes or no to a request: only for the exact one on the card.
    func permit(_ yes: Bool) {
        guard ready, let c = queue.card, c.kind == "approval", let r = c.request, r.whole, r.choices.isEmpty else { return }
        run(yes ? "Yes" : "No", yes ? "Told \(c.title) to go ahead." : "Told \(c.title) not to.", card: .card(c)) { await Self.post("api/key", ["sid": c.sid, "key": yes ? "1" : "3", "print": c.print]) }
    }
    func pick(_ i: Int) {
        guard ready, let c = queue.card, let r = c.request, r.whole, r.choices.indices.contains(i) else { return }
        let o = r.choices[i]
        run(o.label, "Told \(c.title): \(o.label).", card: .card(c)) {
            if let n = o.index { return await Self.post("api/screen-choose", ["sid": c.sid, "index": n, "print": c.print]) }
            return await Self.post("api/key", ["sid": c.sid, "key": o.key ?? "", "print": c.print])
        }
    }
    /// A yes to the one question it asked, in its own words.
    func agree() {
        guard ready, let c = queue.card, !c.yes.isEmpty else { return }
        run("Yes", "Told \(c.title) to go ahead.", card: .card(c)) { await Self.post("api/voice/send", ["sid": c.sid, "text": "Yes, go ahead.", "view": c.view]) }
    }
    func stop() {
        guard ready, let c = queue.card, c.kind == "stuck" else { return }
        run("Stop", "Stopped \(c.title).", card: .card(c)) { await Self.post("api/interrupt", ["sid": c.sid]) }
    }
    func later() {
        guard ready, let i = queue.item else { return }
        let was = queue.key; DeskUse.note("later", i); queue.putOff(now: now); afterChange(was)
    }
    /// Only the ones on the card: one that finishes meanwhile is still news.
    func gotIt() {
        guard ready, case .finished(let f)? = queue.item else { return }
        run("Got it", f.count == 1 ? "\(f[0].title) is off your desk." : "\(f.count) finished chats are off your desk.", card: .finished(f)) { [weak self] in
            for c in f {
                if let wrong = await Self.post("api/mark", ["sid": c.sid, "seen": true]) { return wrong }
                self?.store?.waitingSince[c.sid] = nil
            }
            return nil
        }
    }
    func openChat(_ sid: String) {
        if let i = queue.item { DeskUse.note("opened", i) }
        close()  // it would cover the chat
        AvatarPanel.shared.open(sid)
    }
    func showWhole(_ c: DeskCard) {
        if whole?.key == c.sid { whole = nil; return }
        Task {
            let t = try? await HailbackAPI.shared.lastReply(c.sid)
            whole = (c.sid, t.map { Speaker.withoutVoiceLine($0) } ?? "I couldn't read that chat's answer.")
        }
    }

    /// Enter in the box: only ever sends what you typed.
    func send() {
        let (to, text) = address
        guard !text.isEmpty, !busy else { return }
        guard case .chat(let sid) = to else { decide(text); return }
        if let c = queue.card, c.sid == sid, c.kind == "approval" { answer(c, text); return }
        guard let view = queue.card.flatMap({ $0.sid == sid ? $0.view : nil }) ?? chat(sid)?.view else { problem = "That chat is asking for an approval, or has ended."; return }
        guard queue.ready(now) || queue.card?.sid != sid else { return }
        let item = queue.item.flatMap { i -> DeskQueue.Item? in
            if case .card(let c) = i { return c.sid == sid ? i : nil }
            if case .finished(let f) = i { return f.count == 1 && f[0].sid == sid ? i : nil }
            return nil
        }
        run(text, "Sent to \(name(to)).", card: item) { await Self.post("api/voice/send", ["sid": sid, "text": text, "view": view]) }
    }
    private func answer(_ c: DeskCard, _ text: String) {
        guard let r = c.request, r.whole else { problem = "I can't show all of this one. Open the chat to answer it."; return }
        if !r.choices.isEmpty {
            if let i = DeskQueue.choice(text, in: r.choices) { pick(i) } else { problem = "Pick one of the choices, by name or number, or open the chat." }
        } else if let yes = DeskQueue.yesNo(text) { permit(yes) } else { problem = "It needs a yes or a no first. Nothing was sent." }
    }
    /// No chat named: Hailback works out what you mean, and says what it would do before it does it.
    private func decide(_ text: String) {
        busy = true; problem = ""; asking = nil
        let from = slot, item = queue.item, card = spokenCard
        Task {
            let d = try? await HailbackAPI.shared.post("api/voice/decide", card.map { ["heard": text, "open": "", "card": $0] } ?? ["heard": text])
            busy = false
            guard let d else { problem = "Hailback's server didn't answer. Nothing was done."; return }
            let say = d["say"] as? String ?? "", confirm = d["confirm"] as? String ?? ""
            if let p = d["post"] as? [String: Any] {
                // for the chat on the card: your own words go, if it's still that card; a permission takes only a clear yes or no
                if let sid = card?["sid"] as? String, d["sid"] as? String == sid {
                    if card?["kind"] as? String == "approval" { problem = "It needs a clear answer first. Nothing was sent."; return }
                    if p["path"] as? String == "api/voice/send", let view = card?["view"] as? String {
                        run(text, "Sent to \(name(.chat(sid))).", card: item) { await Self.post("api/voice/send", ["sid": sid, "text": text, "view": view]) }
                        return
                    }
                }
                asking = (confirm.isEmpty ? say.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + ". Go ahead?" : confirm, d)
                if let t = d["text"] as? String, confirm.isEmpty, !t.isEmpty { asking?.question = "“\(t)”: " + (asking?.question ?? "") }
                return
            }
            if d["do"] as? String == "open", let sid = d["sid"] as? String { drafts[from] = nil; openChat(sid); return }
            said = Said(me: text, it: say.isEmpty ? "I didn't get that." : say); drafts[from] = nil
        }
    }
    func goAhead(_ yes: Bool) {
        guard let a = asking, !busy else { return }
        guard yes, let p = a.decision["post"] as? [String: Any], let path = p["path"] as? String, let body = p["body"] as? [String: Any] else { asking = nil; return }
        let to = path == "api/voice/send" ? body["sid"] as? String : nil
        run(draft, to.map { "Sent to \(name(.chat($0)))." } ?? "Done.", card: nil) { await Self.post(path, body) }
    }
}

/// How many cards you handled here and how many made you open the chat (~/.config/hailback/desk-use.jsonl, this Mac only; no names or words).
enum DeskUse {
    static func note(_ did: String, _ i: DeskQueue.Item) {
        var kind = "result"
        if case .card(let c) = i { kind = c.kind }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = Darwin.open(dir.appendingPathComponent("desk-use.jsonl").path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        let line = Array("{\"t\": \(Int(Date().timeIntervalSince1970)), \"did\": \"\(did)\", \"kind\": \"\(kind)\"}\n".utf8)
        _ = write(fd, line, line.count); close(fd)
    }
}

/// In the Chats menu; greyed out until the Desk is turned on in Settings.
struct DeskMenuItem: View {
    @AppStorage(Prefs.desk) private var on = false
    var body: some View { Button("Desk") { Desk.shared.toggle() }.keyboardShortcut("d").disabled(!on) }
}

/// Takes the keyboard, but never makes Hailback the front app.
private final class DeskPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { Desk.shared.close() }  // Esc
}
/// Its buttons work on the first click, while another app keeps the keyboard.
private final class DeskHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - the card

struct DeskView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desk.shared
    @ObservedObject private var voice = VoiceControl.shared
    @ObservedObject private var speaker = Speaker.shared
    @AppStorage(Prefs.voiceControl) private var voiceOn = false
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var typing: Bool
    @AppStorage(Prefs.desk) private var on = false
    @State private var tall = 60.0  // how high its content is

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Desk").font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.muted).frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .overlay(DeskHandle(does: .move))
                Button { desk.close() } label: { Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Look.muted).frame(width: 22, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Close (Esc)").accessibilityLabel("Close")
            }.padding(.leading, 16).padding(.trailing, 10).padding(.top, 10)
            if desk.ownAvatar, desk.chosen.height == 0 || desk.size.height >= 420 { DeskAvatar(state: face).frame(width: 120, height: 120).accessibilityHidden(true) }
            exchange
            ScrollView {
                front.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity)
                    .background(DeskHandle(does: .move))  // the scroll view keeps clicks from the one behind the card
                    .onGeometryChange(for: Double.self) { $0.size.height } action: { tall = $0 }
            }.scrollBounceBehavior(.basedOnSize)
                .frame(height: desk.chosen.height > 0 ? nil : min(tall, max(100, desk.size.height - (desk.ownAvatar ? 340 : 240))))
            bar
        }
        .background(DeskHandle(does: .move))
        .background(Look.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.hairline).allowsHitTesting(false))
        .overlay { DeskEdges(corner: desk.corner) }
        .onGeometryChange(for: Double.self) { $0.size.height } action: { desk.shown = $0 }
        .padding(8)
        .frame(width: desk.size.width, height: desk.size.height, alignment: desk.corner)
        .environment(\.openURL, OpenURLAction { DeskText.web($0) ? .systemAction : .discarded })
        .onChange(of: on) { _, now in if !now { desk.close() } }
        .onAppear { typing = true }
    }

    /// In a conversation it listens, thinks and speaks; otherwise it shows how your chats are doing.
    private var face: AvatarState {
        var s = desk.avatar
        guard talkingHere || speaker.speakingID == "desk" else { return s }
        s.mood = speaker.speakingID != nil ? .talk : voice.phase == .listening ? .listen : voice.phase == .thinking ? .think : .wait
        return s
    }
    private var talkingHere: Bool { voice.atDesk && voice.phase != .idle }

    @ViewBuilder private var exchange: some View {
        if talkingHere, !voice.heard.isEmpty || voice.phase == .listening || voice.phase == .thinking {
            Text(voice.heard.isEmpty ? (voice.phase == .listening ? "Listening…" : "…") : "“\(voice.heard)”").font(.system(size: 13)).foregroundStyle(Look.ink)
                .multilineTextAlignment(.center).lineLimit(4).padding(.horizontal, 28)
        } else if let s = desk.said {
            Text("\(s.me.count > 80 ? String(s.me.prefix(80)) + "…" : s.me)  →  \(s.it)").font(.system(size: 12)).foregroundStyle(Look.muted)
                .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 28).textSelection(.enabled)
        }
    }

    @ViewBuilder private var front: some View {
        if talkingHere, voice.canAnswer {
            ask(voice.message) { voice.click(yes: $0) }
            if let c = desk.queue.card, c.sid == voice.permissionFor, let r = c.request, r.choices.isEmpty {  // what you're agreeing to stays in view
                ScrollView { Text(r.text).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Look.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .frame(maxHeight: 220).deskBox().padding(.top, 14)
            }
        }
        else if talkingHere, voice.phase == .sending {
            VStack(spacing: 14) { big(voice.message); Button("Stop") { voice.dismiss() }.buttonStyle(LookButton()) }
        }
        else if let a = desk.asking { ask(a.question) { desk.goAhead($0) } }
        else if !desk.trouble.isEmpty { big(desk.trouble) }
        else if !desk.loaded { big("One moment…") }
        else {
            Group {
                switch desk.queue.item {
                case .card(let c)?: DeskCardView(desk: desk, c: c)
                case .finished(let f)?: finished(f)
                case nil: big(quiet)
                }
            }
            .id(desk.queue.key)
            .transition(.opacity)
            .animation(still ? nil : .easeOut(duration: 0.2), value: desk.queue.key)
        }
        if talkingHere, voice.phase == .note || voice.phase == .question, !voice.canAnswer, !voice.message.isEmpty, voice.message != DeskQueue.aloud(desk.queue.item) {
            Text(voice.message).font(.system(size: 12.5)).foregroundStyle(Look.muted).multilineTextAlignment(.center).padding(.top, 10).textSelection(.enabled)
        }
        if !desk.problem.isEmpty { Text(desk.problem).font(.system(size: 12.5)).foregroundStyle(Look.bad).multilineTextAlignment(.center).padding(.top, 10) }
    }
    private var quiet: String {
        let n = desk.queue.news.working.count
        return "Nothing needs you." + (n == 0 ? "" : n == 1 ? " One chat is working." : " \(n) chats are working.")
    }
    private func big(_ t: String) -> some View { Text(t).font(.system(size: 17)).foregroundStyle(Look.ink).multilineTextAlignment(.center).padding(.top, 8) }

    private func ask(_ q: String, _ answer: @escaping (Bool) -> Void) -> some View {
        VStack(spacing: 14) {
            big(q).textSelection(.enabled)
            HStack(spacing: 8) {
                Button("Yes") { answer(true) }.buttonStyle(LookButton(main: true))
                Button("No") { answer(false) }.buttonStyle(LookButton())
            }.disabled(desk.busy)
        }
    }
    private func finished(_ f: [DeskCard]) -> some View {
        VStack(spacing: 14) {
            big(f.count == 1 ? "\(f[0].title) finished." : "\(f.count) chats finished.")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(f, id: \.sid) { c in
                    if c.sid != f.first?.sid { Rectangle().fill(Look.hairline).frame(height: 1) }
                    VStack(alignment: .leading, spacing: 4) {
                        if f.count > 1 { Text(c.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Look.ink) }
                        DeskSays(c: c, size: 13.5)
                        DeskLinks(desk: desk, c: c)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.deskBox()
            Button("Got it") { desk.gotIt() }.buttonStyle(LookButton(main: true)).disabled(!desk.ready)
        }
    }

    // MARK: the box you type in, and what else there is

    private var bar: some View {
        let to = desk.address.target
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Button("Hailback decides") { desk.target = .anyone }
                    if let c = desk.queue.card { Button("This card: \(c.title)") { desk.target = .chat(c.sid) } }
                    Divider()
                    ForEach(desk.chats, id: \.sid) { c in Button(c.title) { desk.target = .chat(c.sid) } }
                } label: { Text("To: \(here(to) ? "this chat" : desk.name(to))").font(.system(size: 12, weight: .medium)).lineLimit(1) }
                    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).frame(maxWidth: here(to) ? 104 : 150, alignment: .leading)
                    .help("Where your words go. Start with a chat's name and a colon to send it there: docs: fix the header")
                TextField("Answer or ask…", text: $desk.draft, axis: .vertical).lineLimit(1...5)
                    .textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing).onSubmit { desk.send(); typing = true }
                Button { voice.tap() } label: {
                    Image(systemName: voice.phase == .listening && voice.atDesk ? "mic.fill" : "mic").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(voice.phase == .listening && voice.atDesk ? Look.bad : talkingHere ? Look.news : Look.muted).frame(width: 24, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!voiceOn)
                    .help(!voiceOn ? "Turn on “Talk to Hailback” in Settings first" : voice.talking ? "End the conversation" : "Talk: answer this card, or ask for anything (⌥`)").accessibilityLabel(voice.talking ? "End the conversation" : "Talk")
                if desk.busy { ProgressView().controlSize(.small) }
                else {
                    Button { desk.send() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Look.onAction).frame(width: 22, height: 22).background(Look.action, in: Circle())
                    }.buttonStyle(.plain).disabled(desk.address.text.isEmpty).opacity(desk.address.text.isEmpty ? 0.35 : 1).help("Send").accessibilityLabel("Send")
                }
            }.padding(.horizontal, 12).padding(.vertical, 9).deskBox()
            if coming != " " { Text(coming).font(.system(size: 11.5)).foregroundStyle(Look.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                .help(desk.queue.news.working.map(\.title).joined(separator: ", ")) }
        }.padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 6)
    }
    /// Its name is right above, so the box needn't say it again.
    private func here(_ t: Desk.Target) -> Bool { if case .chat(let sid) = t { return desk.queue.card?.sid == sid }; return false }
    private var coming: String {
        var parts: [String] = []
        if case .card(let c)? = desk.queue.next { parts.append("Next: \(c.title) " + (c.kind == "approval" ? (c.request?.choices.isEmpty == false ? "asks you to choose" : "needs your permission") : c.kind == "stuck" ? "may be stuck" : c.kind == "result" ? "has something for you" : "has a question")) }
        let more = desk.queue.items.count - (desk.queue.item == nil ? 0 : 1) - (parts.isEmpty ? 0 : 1)
        if more > 0, !parts.isEmpty { parts.append("\(more) more") }
        let f = desk.queue.news.finished.count
        if f > 0, desk.queue.key != "finished" { parts.append("\(f) finished") }
        let w = desk.queue.news.working.count
        if w > 0 { parts.append("\(w) working") }
        return parts.isEmpty ? " " : parts.joined(separator: "  ·  ")
    }
}

/// One chat that needs you.
private struct DeskCardView: View {
    @ObservedObject var desk: Desk
    let c: DeskCard

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(c.kind == "stuck" ? Look.quiet : Look.needsDot).frame(width: 7, height: 7)
                Text(c.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Look.ink)
                Text(what).font(.system(size: 12.5)).foregroundStyle(Look.muted)
            }.lineLimit(1)
            if desk.queue.movedOn { Text("It moved on while you were reading: this is new.").font(.system(size: 12)).foregroundStyle(Look.needs) }
            if c.kind == "approval" { request } else { DeskSays(c: c, size: 17, centred: true) }
            buttons
            if c.kind != "approval" { DeskLinks(desk: desk, c: c) }
        }
    }
    private var what: String {
        switch c.kind {
        case "approval": return c.request?.choices.isEmpty == false ? "asks you to choose" : "needs your permission"
        case "stuck": return "may be stuck"
        case "result": return "has something for you"
        default: return "has a question"
        }
    }
    @ViewBuilder private var request: some View {
        if let r = c.request {
            if r.choices.isEmpty {
                ScrollView([.vertical]) {
                    Text(r.text).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Look.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: r.text.count < 700 && r.text.filter { $0 == "\n" }.count < 12).deskBox()
                if let n = r.note, !n.isEmpty { Text(n).font(.system(size: 12)).foregroundStyle(Look.needs).multilineTextAlignment(.center) }
            } else {
                Text(r.text).font(.system(size: 17)).foregroundStyle(Look.ink).multilineTextAlignment(.center).textSelection(.enabled)
            }
            if !r.whole { Text("I can't be sure this is all of it, so answer it in the chat.").font(.system(size: 12.5)).foregroundStyle(Look.muted).multilineTextAlignment(.center) }
        }
    }
    @ViewBuilder private var buttons: some View {
        let r = c.request
        if let r, r.whole, !r.choices.isEmpty {
            VStack(spacing: 6) {
                ForEach(Array(r.choices.enumerated()), id: \.offset) { i, o in
                    Button { desk.pick(i) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(i + 1).  \(o.label)").font(.system(size: 13, weight: .medium)).foregroundStyle(Look.ink)
                            if let a = o.about, !a.isEmpty { Text(a).font(.system(size: 12)).foregroundStyle(Look.muted) }
                        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8).deskBox().contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.disabled(!desk.ready)
        }
        HStack(spacing: 8) {
            if c.kind == "approval", let r, r.whole, r.choices.isEmpty {
                Button("Yes") { desk.permit(true) }.buttonStyle(LookButton(main: true))
                Button("No") { desk.permit(false) }
            }
            if !c.yes.isEmpty { Button("Yes") { desk.agree() }.buttonStyle(LookButton(main: true)).help("Sends: Yes, go ahead.") }
            if c.kind == "stuck" { Button("Stop It") { desk.stop() } }
            Button("Later") { desk.later() }.help("To the back of the queue")
            if c.kind == "approval", r?.whole != true { Button("Open Chat") { desk.openChat(c.sid) }.buttonStyle(LookButton(main: true)) }
            else if c.kind == "approval" || c.kind == "stuck" { Button("Open Chat") { desk.openChat(c.sid) } }
        }.buttonStyle(LookButton()).disabled(!desk.ready)
    }
}

/// What a chat has to say, and that it isn't a summary when it isn't one.
private struct DeskSays: View {
    let c: DeskCard
    let size: CGFloat
    var centred = false
    var body: some View {
        VStack(alignment: centred ? .center : .leading, spacing: 8) {
            if c.summary == "making" {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading what it said…").font(.system(size: 13)).foregroundStyle(Look.muted) }
                    .frame(minHeight: size * 2.45)  // two lines, as the summary mostly is: the button below stays under your pointer
            } else {
                if !c.say.isEmpty { Text(Self.marks(c.say)).font(.system(size: size)).foregroundStyle(Look.ink) }
                if !c.yes.isEmpty { Text("It asks: “\(c.yes)”").font(.system(size: size, weight: .semibold)).foregroundStyle(Look.ink) }  // a yes answers these words
                else if !c.ask.isEmpty { Text(Self.marks(c.ask)).font(.system(size: size, weight: .semibold)).foregroundStyle(Look.ink) }
                if c.summary == "failed" { Text("I couldn't sum it up. This is the end of what it said.").font(.system(size: 12)).foregroundStyle(Look.muted) }
            }
        }.multilineTextAlignment(centred ? .center : .leading).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    static func marks(_ t: String) -> AttributedString { DeskText.marks(t) }
}

private struct DeskLinks: View {
    @ObservedObject var desk: Desk
    let c: DeskCard
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button(desk.whole?.key == c.sid ? "Hide what it said" : "Show what it said") { desk.showWhole(c) }
                Button("Open chat") { desk.openChat(c.sid) }
            }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Look.news)
            if let w = desk.whole, w.key == c.sid {
                ScrollView { Text(DeskSays.marks(w.text)).font(.system(size: 12.5)).foregroundStyle(Look.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .frame(height: 220).deskBox()
            }
        }
    }
}

private extension View {
    func deskBox() -> some View {
        background(RoundedRectangle(cornerRadius: Look.box, style: .continuous).fill(Look.card))
            .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
    }
}

/// The two edges away from the avatar, and the corner between them, change the card's size; a double-click undoes that.
private struct DeskEdges: View {
    let corner: Alignment  // the corner that stays where it is
    private var right: Bool { corner == .topLeading || corner == .bottomLeading }
    private var down: Bool { corner == .topLeading || corner == .topTrailing }
    var body: some View {
        ZStack {
            DeskHandle(does: .size(x: true, y: false, right: right, down: down)).frame(width: 8).frame(maxWidth: .infinity, alignment: right ? .trailing : .leading).offset(x: right ? 4 : -4)
            DeskHandle(does: .size(x: false, y: true, right: right, down: down)).frame(height: 8).frame(maxHeight: .infinity, alignment: down ? .bottom : .top).offset(y: down ? 4 : -4)
            ZStack {
                Path { p in for d in [4.0, 8.0] { p.move(to: CGPoint(x: 10 - d, y: 10)); p.addLine(to: CGPoint(x: 10, y: 10 - d)) } }
                    .stroke(Look.muted.opacity(0.7), style: .init(lineWidth: 1.2, lineCap: .round)).frame(width: 10, height: 10)
                    .scaleEffect(x: right ? 1 : -1, y: down ? 1 : -1)
                DeskHandle(does: .size(x: true, y: true, right: right, down: down))
            }.frame(width: 18, height: 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? (down ? .bottomTrailing : .topTrailing) : (down ? .bottomLeading : .topLeading))
        }.accessibilityHidden(true)
    }
}
/// What you grab to move or resize the card.
private struct DeskHandle: NSViewRepresentable {
    enum Does: Equatable { case move, size(x: Bool, y: Bool, right: Bool, down: Bool) }
    let does: Does
    final class Grip: NSView {
        var does = Does.move, cursor: NSCursor?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
            if cursor != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)) }
        }
        override func cursorUpdate(with event: NSEvent) { cursor?.set() }
        override func mouseEntered(with event: NSEvent) { cursor?.set() }
        override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
        /// On the screen, never in the window: that moves under the pointer while you drag.
        private func spot(_ e: NSEvent) -> NSPoint {
            guard let c = e.cgEvent?.location, let h = NSScreen.screens.first?.frame.height else { return NSEvent.mouseLocation }
            return NSPoint(x: c.x, y: h - c.y)
        }
        private func drag(_ e: NSEvent) {
            switch does { case .move: Desk.shared.move(spot(e)); case .size(let x, let y, _, _): Desk.shared.resize(spot(e), x: x, y: y) }
        }
        override func mouseDown(with e: NSEvent) {
            guard e.clickCount == 2 else { drag(e); return }
            if does == .move { Desk.shared.besideAvatar() } else { Desk.shared.usualSize() }
        }
        override func mouseDragged(with e: NSEvent) { cursor?.set(); drag(e) }
        override func mouseUp(with e: NSEvent) { if does == .move { Desk.shared.moved() } else { Desk.shared.resized() } }
    }
    func makeNSView(context: Context) -> Grip { let g = Grip(); updateNSView(g, context: context); return g }
    func updateNSView(_ v: Grip, context: Context) {
        v.does = does
        guard case .size(let x, let y, let right, let down) = does else { v.toolTip = nil; return }
        if #available(macOS 15, *) {
            v.cursor = .frameResize(position: x && y ? (right ? (down ? .bottomRight : .topRight) : (down ? .bottomLeft : .topLeft)) : x ? (right ? .right : .left) : (down ? .bottom : .top), directions: .all)
        } else { v.cursor = x && y ? .crosshair : x ? .resizeLeftRight : .resizeUpDown }
        v.toolTip = "Drag to resize, double-click for the usual size"
    }
}

/// The avatar on the card, for when the floating one is turned off.
private struct DeskAvatar: NSViewRepresentable {
    let state: AvatarState
    final class Figure: MTKView {
        var renderer: AvatarRenderer?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let w = window else { isPaused = true; return }
            theme(); seen()
            NotificationCenter.default.addObserver(self, selector: #selector(seen), name: NSWindow.didChangeOcclusionStateNotification, object: w)
        }
        @objc private func seen() { isPaused = window?.occlusionState.contains(.visible) != true }  // covered: stop drawing
        private func theme() { if let w = window { renderer?.day = AvatarPanel.isDay(w) } }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); theme() }
        override func mouseDown(with e: NSEvent) { renderer?.jump() }
    }
    func makeNSView(context: Context) -> Figure {
        let r = AvatarRenderer.make(), v = Figure(frame: .zero, device: r?.dev)
        v.colorPixelFormat = .bgra8Unorm; v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); v.layer?.isOpaque = false
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.renderer = r; v.delegate = r; v.preferredFramesPerSecond = 30
        return v
    }
    func updateNSView(_ v: Figure, context: Context) { v.renderer?.state = state }
}
