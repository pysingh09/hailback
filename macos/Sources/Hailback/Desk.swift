import AVFoundation
import AppKit
import MetalKit
import SwiftUI

/// The Desk: one place for all your chats, a card beside the avatar over whatever app you're in, or Hailback's whole window. It shows one thing at a time (DeskFocus); History has the conversation: what your chats need or finished comes in as messages, and your answers stay in it. Each time you open it, it starts empty.
/// Asks the server only while its window is open; closed, no summaries are made.
@MainActor
final class Desk: ObservableObject {
    static let shared = Desk()
    enum Target: Equatable { case chat(String), anyone, main }  // main: start the main chat with it; an open one is in the list like any other

    @Published private(set) var thread = DeskThread() { didSet { if thread.front != oldValue.front || thread.cover?.id != oldValue.cover?.id || thread.facing != oldValue.facing || thread.listing != oldValue.listing { wake() } } }
    /// The whole conversation, instead of one card at a time.
    @Published var history = false { didSet { sync() } }
    var focusing: Bool { !history && inside == nil }
    private func sync() { if thread.focused != focusing { thread.focused = focusing } }
    @Published private(set) var loaded = false
    @Published private(set) var trouble = ""      // the server doesn't answer, or is too old
    @Published private(set) var busy = false
    @Published private(set) var asking: (id: Int, me: Int, decision: [String: Any])?  // what a typed message would do
    enum Whole: Equatable { case loading, text(String), failed(String) }
    @Published private(set) var whole: [Int: Whole] = [:]                    // everything a chat said, when you asked for it
    @Published var target = Target.anyone { didSet { replied = nil } }  // Hailback decides, until you pick a chat
    @Published private(set) var avatar = AvatarState()
    @Published var draft = "" { didSet { if oldValue.isEmpty != draft.isEmpty { meant = draft.isEmpty ? [] : inView; began = thread.facing } } }
    private var inView: Set<Int> { Set(thread.waiting.map(\.id) + [asking?.id].compactMap { $0 }.filter { !focusing || thread.cover?.id == $0 }) }
    private var began: Int?                       // the card in front when you began to type
    private var meant: Set<Int> = []              // what was waiting when you began to type: only those can be answered by it
    private var replied: Int?                     // the message you pressed Reply on
    private(set) var panel: NSPanel?
    @Published private(set) var floating = false  // it's the card
    private(set) var docked = false               // it's the tab in Hailback's window, and that one is open
    weak var page: NSWindow?
    private var alive = false                     // there is a conversation: it goes along from the card to the tab and back
    private var catchUp = false                   // what came while its tab wasn't open was told elsewhere: not read out again
    private var keys: Any?
    @Published private(set) var corner = Alignment.bottomTrailing  // where the card sits in its see-through window: next to the avatar
    @Published private(set) var ownAvatar = false                  // the floating one is off, so the card has one
    @Published private(set) var inside: Int? { didSet { sync() } }  // the thread you're in, by what it began with: what you type goes to its chat
    @Published var only: DeskThread.Status?       // the list shows just these tasks
    private weak var store: Store?
    private var mind = AvatarMind(), timer: Timer?, asked = 0.0, loading = false, opened = 0.0

    var now: Double { Date().timeIntervalSince1970 }
    var ready: Bool { !busy && thread.ready(now) }
    /// As a tab only while Hailback is the front app: its window may be on screen behind the one you work in.
    var visible: Bool { docked ? NSApp.isActive && Self.seen(page) : Self.seen(panel) }
    private static func seen(_ w: NSWindow?) -> Bool { w.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }
    /// It's on screen: its card says what a notification would, and what you say goes with that card.
    static var inFront: Bool { shared.visible }
    /// You're typing or clicking in it, so the chat open in Hailback isn't being read.
    static var hasKeys: Bool { (shared.docked ? shared.page : shared.panel)?.isKeyWindow == true }

    func attach(_ s: Store) {
        store = s
        if let z = UserDefaults.standard.array(forKey: Prefs.deskSize) as? [Double], z.count == 2 { chosen = DeskSize(width: z[0], height: z[1]) }
        spot = (UserDefaults.standard.array(forKey: Prefs.deskSpot) as? [Double]).flatMap(DeskSpot.init(saved:))
        VoiceControl.shared.desk = .init(front: { Desk.inFront }, card: { [weak self] in self?.spokenCard }, own: { [weak self] in self?.own($0) },
                                         done: { [weak self] in self?.spoken($0, $1, $2, $3) }, later: { [weak self] in self?.later() },
                                         open: { [weak self] in guard let self, let i = self.inside else { return nil }; return self.thread.entry(i)?.chat ?? "" },
                                         threads: { [weak self] in self?.thread.brief ?? [] },
                                         round: { [weak self] in guard let self else { return }; self.add(.me($0, to: "")); let a = self.add(.hailback($1)); if !VoiceControl.shared.talking { self.thread.say(a) } })
    }
    func toggle() { if panel?.isVisible == true { close() } else { open() } }
    func open() {
        guard UserDefaults.standard.bool(forKey: Prefs.desk), let store else { return }
        let p = panel ?? make(store); panel = p
        docked = false; floating = true; go()
        VoicePanel.shared.hide(); place()
        AvatarPanel.shared.onMove = { Desk.shared.follow(); VoicePanel.shared.follow() }
        p.makeKeyAndOrderFront(nil)  // it takes the keyboard without bringing Hailback forward
        start()
    }
    private func go() { if !alive { alive = true; fresh() } else if timer == nil { catchUp = true } }
    /// Its tab in Hailback's window is open: the card, if there is one, moves in there with all that was said.
    func dock() {
        guard UserDefaults.standard.bool(forKey: Prefs.desk), !docked else { return }
        docked = true; go()
        panel?.orderOut(nil); floating = false
        VoicePanel.shared.hide()
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { Desk.shared.key(e) } ? nil : e }
        }
        start()
    }
    /// Another tab: the conversation waits for you there. Nothing happens meanwhile that you couldn't see.
    func leave() { guard docked else { return }; docked = false; halt(); pause() }
    func showPage() {
        let was = store?.deskOpen == true  // it says "floating" there now, also in a window that's hidden: nothing else would bring it in
        store?.openDesk(); AvatarPanel.shared.open(nil)
        if was { dock() }
    }
    /// An empty page again, but for tasks that aren't done.
    func clear() { halt(); seen(all: true); VoiceControl.shared.leaveDesk(); dictation.cancel(); busy = false; fresh(); tick() }
    /// Esc and ⌘C in the tab; true: it was for the Desk.
    private func key(_ e: NSEvent) -> Bool {
        guard docked, let page, e.window === page else { return false }
        if e.keyCode == 53 { return (page.firstResponder as? NSTextView)?.hasMarkedText() != true && back() }
        return e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && e.charactersIgnoringModifiers == "c" && copyPicked()
    }
    /// One step back: the microphone, what's selected, the thread. False: there was nothing to go back from.
    func back() -> Bool {
        if dictation.phase != .idle { dictation.cancel() } else if !select.picked.isEmpty { select.clear() } else if inside != nil { enter(nil) } else if thread.listing { list(false) } else if history { history = false } else if thread.open != nil { thread.read(nil, now: now) } else { return false }
        return true
    }
    /// Out of the way of a chat you open; the conversation is still here when you come back.
    private func stash() { halt(); pause(); panel?.orderOut(nil); floating = false }
    /// The keyboard goes back to the app you were in.
    /// Whatever was still being worked out is dropped with it (`round`): nothing happens after you closed the Desk.
    func close() { halt(); history = false; inside = nil; only = nil; round += 1; asking = nil; busy = false; seen(all: true); pause(); panel?.orderOut(nil); alive = false; docked = false; floating = false }
    private var recalled = false, saved: [DeskThread.Kept] = []
    private func keep() { let k = thread.kept; if k != saved { saved = k; UserDefaults.standard.set(try? JSONEncoder().encode(k), forKey: Prefs.deskTasks) }
        if thread.follows != savedFollows { savedFollows = thread.follows; UserDefaults.standard.set(try? JSONEncoder().encode(savedFollows), forKey: Prefs.deskFollows) } }
    private var savedFollows: [DeskThread.Follow] = []
    /// An empty page: what was said before is gone, but for tasks that aren't done.
    private func fresh() {
        select.clear(); inside = nil; only = nil; rescuing = []; marked = []
        if !recalled, let d = UserDefaults.standard.data(forKey: Prefs.deskTasks), let k = try? JSONDecoder().decode([DeskThread.Kept].self, from: d) { thread = DeskThread(kept: k) }
        if !recalled, let d = UserDefaults.standard.data(forKey: Prefs.deskFollows), let f = try? JSONDecoder().decode([DeskThread.Follow].self, from: d) { thread.recall(f, now: now) }
        recalled = true; thread = DeskThread(from: thread); history = false; sync(); receipt = nil; hushed = nil; looked = 0
        pending = pending.filter { thread.entry($0.key) != nil }
        loaded = false; asking = nil; if going != nil { going = nil; busy = false }; whole = [:]; target = .anyone; draft = ""; trouble = ""; round += 1; opened = now; asked = 0; catchUp = false
    }
    private var round = 0  // which opening this is: an answer that comes back after you closed it isn't shown in the next
    private var marked: Set<Int> = []
    /// Finished chats you've had in front of you aren't news anywhere else either.
    /// Not before its summary is there: the server stops listing one that's seen, and the summary would never come.
    /// One at a time only counts them, so they're seen when you look at the list.
    private func seen(all: Bool = false) {
        for e in thread.entries where !marked.contains(e.id) && e.at < looked {
            guard case .finished(let c) = e.what, now - e.at > 1, all || c.summary != "making" else { continue }
            marked.insert(e.id); store?.waitingSince[c.sid] = nil
            Task { _ = try? await HailbackAPI.shared.post("api/mark", ["sid": c.sid, "seen": true]) }
        }
    }

    private var looked = 0.0  // when finished answers were last on the screen
    private var lists: Bool { !focusing || (thread.front == nil && thread.cover == nil && thread.reading == nil) }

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
        select.watch(p)
        return p
    }
    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick()
    }
    private func pause() { dictation.cancel(); VoiceControl.shared.leaveDesk(); timer?.invalidate(); timer = nil }

    /// Every second. The cards every 2 s, or every 10 s while something covers it, so they're ready when you look.
    private func tick() {
        guard timer != nil else { return }  // closed meanwhile
        if floating { place() }  // the avatar was dragged, turned on or off, or the screen changed
        if visible, floating, ownAvatar { Task { if let c = try? await HailbackAPI.shared.avatarChats() { let s = mind.update(c, now: now); if s != avatar { avatar = s } } } }
        if visible, lists { looked = now; if Desk.hasKeys { seen() } }
        if now - asked >= (visible ? 2 : 10) { load() }
    }
    /// Every frame while you drag the avatar.
    func follow() { if panel?.isVisible == true { place() } }
    func load() {
        guard !loading else { return }
        loading = true; asked = now
        let mine = round
        Task {
            defer { loading = false }
            do {
                var n = try await HailbackAPI.shared.desk()
                guard mine == round else { asked = 0; return }  // closed and opened again meanwhile
                if !loaded { thread = DeskThread(finished: n.finished, opened: opened, from: thread) }
                for e in thread.entries { if let j = e.job, j.tty != nil, let s = store?.sessions.first(where: { $0.isClaude && $0.starting != true && j.isIt(tty: $0.tty, started: $0.started, now: now) }) { thread.found(e.id, sid: s.id) } }
                for f in thread.follows where f.sid == nil {
                    if let s = store?.sessions.first(where: { $0.starting != true && $0.tty != nil && $0.tty == f.tty && ($0.started ?? 0) >= f.at - 5 && ($0.started ?? 0) < f.at + 60 }) { thread.began(f.id, sid: s.id, title: s.title) }
                }
                // one "seen" for the whole app: a finished chat you've opened isn't news here
                if let s = store { n.finished.removeAll { c in s.sessions.contains { $0.id == c.sid && !s.finishedUnseen($0) } } }
                if n != thread.news || !loaded {
                    let had = thread.entries.last?.id ?? 0
                    thread.update(n, now: now)
                    thread.knew(after: had) { c in heard.contains(DeskThread.stamp(c)) || elsewhere[c.sid].map { $0 >= c.since } == true }
                    for e in thread.entries where e.id > had { DeskUse.note("shown", e.card?.kind) }
                    if (thread.entries.last?.id ?? 0) > had { wake(); announce(thread.entries.filter { $0.id > had }) }
                }
                recheck()
                for e in thread.orphans { rescue(e) }
                for e in thread.quiet(now) { wrapUp(e) }
                keep()
                if catchUp || (docked && !visible) { catchUp = false; thread.told(); remember() }  // a notification or the reader said it
                let first = !loaded
                loaded = true; if first { greet() }; readAloud(); if !trouble.isEmpty { trouble = "" }
            } catch {
                guard mine == round else { return }
                trouble = (error as NSError).code == 404 ? "The Hailback server is older than this app: update it to use the Desk." : "Hailback's server didn't answer."
            }
        }
    }
    /// A task whose chat stopped without news here: its last words, or that it's gone.
    private func wrapUp(_ e: DeskThread.Entry) {
        guard let sid = e.job?.sid, thread.news.chats.contains(where: { $0.sid == sid }) else { thread.over(e.id, .gone, .note("Its chat was closed. Whether it finished this isn't known here."), now: now); wake(); return }
        guard rescuing.insert(-e.id).inserted else { return }
        let mine = round
        Task {
            let got: String?
            do { got = try await HailbackAPI.shared.lastReply(sid) } catch {  // not knowing isn't the same as stopped: asked again in a while
                try? await Task.sleep(for: .seconds(10)); rescuing.remove(-e.id); return
            }
            let t = got.map { Speaker.brief(Speaker.withoutVoiceLine($0)) } ?? ""
            rescuing.remove(-e.id)
            if mine == round, thread.quiet(now).contains(where: { $0.id == e.id }) { thread.over(e.id, t.isEmpty ? .stopped : .answered, t.isEmpty ? .note("It stopped without an answer. Open the chat to see how far it got.") : .hailback(t), now: now); wake(); keep() }
        }
    }
    private var rescuing: Set<Int> = []
    private func rescue(_ e: DeskThread.Entry) {
        guard let c = e.card, rescuing.insert(e.id).inserted else { return }
        let mine = round
        Task {
            let t = (try? await HailbackAPI.shared.lastReply(c.sid)).map { Speaker.brief(Speaker.withoutVoiceLine($0)) } ?? ""
            if mine == round { thread.fill(e.id, t.isEmpty ? "Open the chat to read its answer." : t) }
        }
    }
    /// VoiceOver says what came in, wherever its cursor is.
    private func announce(_ new: [DeskThread.Entry]) {
        guard visible, NSWorkspace.shared.isVoiceOverEnabled else { return }
        let t = new.compactMap(DeskThread.announce)
        if !t.isEmpty { AccessibilityNotification.Announcement(t.joined(separator: ". ")).post() }
    }
    /// The buttons come alive a moment after something came in.
    private func wake() { Task { try? await Task.sleep(for: .seconds(DeskThread.settle + 0.05)); objectWillChange.send() } }
    @discardableResult private func add(_ w: DeskThread.Entry.What, sent: DeskThread.Entry.Sent = .gone, root: Int? = nil) -> Int { defer { wake() }; return thread.add(w, sent: sent, root: root, now: now) }
    /// Shows what waits: the most urgent one, whatever you were looking at.
    @Published private(set) var jumpTo: (id: Int, n: Int) = (0, 0)
    func showUrgent() {
        guard let u = thread.urgent else { return }
        only = nil; enter(nil); history = false
        thread.look(u.id, now: now)
    }

    // MARK: tasks

    func enter(_ id: Int?) { select.clear(); dictation.cancel(); inside = id; replied = nil; target = .anyone }
    func mark(_ id: Int, done: Bool) { thread.mark(id, done: done, now: now); keep() }
    /// Two threads of one chat become one; `all`: every thread of that chat.
    func merge(_ id: Int, into: Int) { select.clear(); let r = thread.merge(id, into: into, now: now); if let r, inside == id || inside == into { inside = r }; keep(); wake() }
    func mergeAll(_ id: Int) { var at = id; for o in thread.alike(id) { select.clear(); at = thread.merge(o.id, into: at, now: now) ?? at }; if inside != nil { inside = at }; keep(); wake() }
    func openChat(task e: DeskThread.Entry) { if let sid = e.job?.sid { openChat(sid) } }
    /// Your words reached a chat. A new piece of work starts a thread; an answer (to `on`) and anything else goes into the one that chat has.
    /// `into`: the thread Hailback says it goes on with.
    /// `task`: its name, "" when Hailback says it isn't one, nil when nobody looked.
    private func filed(_ id: Int, _ text: String, task: String?, sid: String?, tty: String?, parts: [Int], on e: DeskThread.Entry? = nil, into: Int? = nil) {
        let at = into.flatMap { Self.root(thread.entry($0)) }  // merged meanwhile: where it is now
        let work = task ?? DeskThread.work(text), fits = { (i: Int?) in i.flatMap { self.thread.entry($0) }.map { $0.root == nil && sid != nil && $0.chat == sid } == true }
        let under = thread.entry(id)?.root ?? inside.flatMap { thread.entry($0)?.chat == sid && sid != nil ? $0 : nil } ?? (e?.waiting == true ? Self.root(e) : nil)
            ?? (fits(at) ? at : nil) ?? (task == nil ? thread.home(sid) : nil)  // straight to a chat, nobody looked: on with what you have there
        if let under {
            thread.follow([id] + parts, under, now: now)
            if let work, !work.isEmpty, let sid { thread.promote(under, work, by: id, sid: sid, now: now) }
        } else if let name = work, !name.isEmpty || tty != nil { thread.begin(id, name.isEmpty ? text : name, sid: sid, tty: tty, parts: parts, now: now) }
        else if let home = thread.home(sid) { thread.follow([id] + parts, home, now: now) }
        else if let sid { thread.talk(id, sid, parts: parts) }
        keep()
    }
    /// The thread a message is in, or the one it starts.
    private static func root(_ e: DeskThread.Entry?) -> Int? { e.map { $0.root ?? $0.id } }

    // MARK: voice

    let dictation = DeskDictation(), select = DeskSelect()
    @discardableResult func copyPicked() -> Bool {
        let shown = inside != nil ? select.picked : Set(select.picked.flatMap { id in  // a thread in the list shows its newest message
            guard let e = thread.entry(id), e.job == nil, let n = thread.newest(id) else { return [id] }
            return e.card == nil ? [id, n.id] : [n.id]
        })
        let t = thread.text(of: shown)
        guard !t.isEmpty else { return false }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
        return true
    }
    private var spoken = SpokenDraft("")
    /// The microphone in the box: writes what you say into it.
    func dictate() {
        guard !VoiceControl.shared.talking else { return }  // Live has the microphone
        guard dictation.phase == .idle else { dictation.finish(write); return }
        spoken = SpokenDraft(draft)
        heardFor = draft.isEmpty ? inView : meant; heardFront = draft.isEmpty ? thread.facing : began
        dictation.start(hints: VoiceControl.shared.hints(), write: write)
    }
    private var heardFor: Set<Int> = [], heardFront: Int?
    /// Live: a conversation. A pause sends what you said, answers are read out, and the microphone opens again. Asking for it turns its settings on.
    func live() {
        let v = VoiceControl.shared
        if v.talking { v.dismiss(); return }
        dictation.cancel()
        UserDefaults.standard.set(true, forKey: Prefs.voiceTalk)
        if !VoiceControl.on { UserDefaults.standard.set(true, forKey: Prefs.voiceControl); v.sync() }
        v.tap()
    }
    private func write(_ words: String) -> Bool {
        guard let t = spoken.with(words, box: draft) else { return false }
        if t != draft { draft = t; meant = heardFor; began = heardFront }  // it can only answer what was there when you began to speak
        return true
    }

    private var spokenCard: [String: Any]? { Self.about(aboutNow) }
    /// In a thread your words are about its chat.
    private var aboutNow: DeskThread.Entry? { thread.about(now, inside: inside) }
    private static func about(_ e: DeskThread.Entry?) -> [String: Any]? {
        guard let c = e?.card else { return nil }
        return ["sid": c.sid, "view": c.view, "print": c.print, "say": [c.say, c.yes.isEmpty ? c.ask : c.yes].joined(separator: " "), "kind": c.kind]
    }
    /// What comes in is read out in a conversation held here, or while replies are read aloud. Only with the Desk in front.
    private func readAloud() {
        let v = VoiceControl.shared, talk = v.atDesk && v.talking
        if talk, !talked { thread.sayFront() }
        talked = talk
        guard Desk.inFront, talk || UserDefaults.standard.bool(forKey: Prefs.autoRead), !Prefs.inQuietHours() || talk else { return }
        guard dictation.phase == .idle, let e = thread.toRead(talking: talk, inside: talk ? inside : nil), !talk || v.canHear else { return }  // you're speaking, or it waits for your yes: after that
        thread.wasRead(e.id); remember(); reading = e.id
        let t = DeskThread.aloud(e)
        if talk { if v.mainSaid(t, from: e.card?.sid) { Speaker.shared.enqueue(t, id: "voice") } } else { Speaker.shared.enqueue(t, id: "desk") }
    }
    @Published private(set) var reading: Int?     // what was read out last
    private var talked = false
    /// What was read out before isn't read again, also not after you close the Desk or start the app again. Only marks, no words.
    private lazy var heard: [String] = UserDefaults.standard.stringArray(forKey: Prefs.deskHeard) ?? []
    private var elsewhere: [String: Double] = [:]  // chats whose answer was read out while the Desk wasn't in front
    func heardElsewhere(_ sid: String) { elsewhere[sid] = now }
    private func remember() {
        let new = thread.entries.filter(\.read).compactMap(\.card).map(DeskThread.stamp).filter { !heard.contains($0) }
        guard !new.isEmpty else { return }
        heard = Array((heard + new).suffix(300)); UserDefaults.standard.set(heard, forKey: Prefs.deskHeard)
    }
    /// You open it and know it all: only how many there are.
    private func greet() {
        guard Desk.inFront, focusing, UserDefaults.standard.bool(forKey: Prefs.autoRead), !Prefs.inQuietHours(), !VoiceControl.shared.talking, let t = thread.greeting else { return }
        Speaker.shared.enqueue(t, id: "desk")
    }
    func putOff(_ e: DeskThread.Entry) { guard !busy else { return }; DeskUse.note("later", e.card?.kind); thread.putOff(e.id, now: now) }
    func step(_ by: Int) { guard !busy else { return }; thread.step(by, now: now) }
    func bringBack() { thread.bringBack(now: now) }
    func gotIt() { thread.say(nil) }
    /// You've seen what came of it: it isn't news anywhere else either.
    func done(_ f: DeskThread.Follow) {
        if thread.outcome(f) != nil, let sid = f.sid { store?.waitingSince[sid] = nil; Task { _ = try? await HailbackAPI.shared.post("api/mark", ["sid": sid, "seen": true]) } }
        thread.drop(f.id, now: now); keep()
    }
    func close(outcome e: DeskThread.Entry) { thread.read(nil, now: now) }
    /// All your chats in a list; `only`: those that stand like that.
    func list(_ on: Bool, only p: DeskThread.Place? = nil) { if on { listed = p }; thread.list(on, now: now) }
    @Published var listed: DeskThread.Place?
    /// A click on a row: its card, what came of it, or the chat itself.
    func pick(_ r: DeskThread.Row) {
        guard let id = r.entry else { openChat(r.sid); return }
        thread.list(false, now: now)
        if r.place == .finished { thread.read(id, now: now) } else { thread.read(nil, now: now); thread.say(nil); thread.look(id, now: now) }
    }
    /// A click on its line: what it asks, what came of it, or the chat itself.
    func look(_ f: DeskThread.Follow) {
        guard asking == nil, going == nil else { return }  // first the question that is open
        thread.list(false, now: now)
        switch thread.step(f, now: now) {
        case .asks(let id), .stuck(let id): thread.read(nil, now: now); thread.look(id, now: now)
        case .ended: if let e = thread.outcome(f) { thread.read(e.id, now: now) } else if let sid = f.sid { openChat(sid) }
        default: if let sid = f.sid { openChat(sid) }
        }
    }
    /// From now on you see what that chat does with it.
    private func track(_ words: String, path: String, sid: String?, tty: String?, title: String, at: Double) {
        guard Self.gives.contains(path) || DeskThread.presses.contains(path) else { return }
        thread.track(sid: sid, tty: tty, title: title.isEmpty ? "Main chat" : title, words: words, at: at); keep()
    }
    /// What became of your last words, for a few seconds; a failure stays until you close it.
    @Published private var receipt: Int?
    @Published private var hushed: Int?
    var line: DeskThread.Entry? {
        guard let e = thread.entries.last(where: { e in switch e.what { case .me: return true; case .note: return e.root == nil; default: return false } }), e.id != hushed, e.id != thread.cover?.id else { return nil }
        if case .me = e.what, e.sent == .gone, receipt != e.id { return nil }
        return e
    }
    func hush() { hushed = line?.id }
    private func show(_ id: Int) { receipt = id; Task { try? await Task.sleep(for: .seconds(6)); if receipt == id { receipt = nil } } }

    private func own(_ t: String) -> String? {
        switch DeskThread.own(t, aboutNow) {
        case .later?: later(); return "Okay, later."
        case .gotIt?:
            if focusing, let r = thread.reading, let f = thread.follow(of: r) { done(f) }
            return "Okay."
        case .again?: thread.again(); return "Okay."
        case nil: return nil
        }
    }
    /// Something you said was carried out.
    private func spoken(_ me: String, _ it: String, _ sid: String?, _ job: VoiceControl.DeskLink.Job?) {
        let was = sid == nil ? nil : Self.root(thread.waiting.last { $0.card?.sid == sid })
        if let sid, thread.waiting.contains(where: { $0.card?.sid == sid }) { DeskUse.note("answered", thread.waiting.last { $0.card?.sid == sid }?.card?.kind); thread.done(sid: sid) }
        let id = add(.me(me, to: job?.sid.map { name(.chat($0)) } ?? ""), root: was), said = it.isEmpty ? [] : [add(.hailback(it), root: was)]
        if sid == nil, job == nil, !VoiceControl.shared.talking { thread.say(said.first) }
        if let to = job?.sid ?? sid, DeskThread.yesNo(me) != false { track(me, path: "api/voice/send", sid: to, tty: nil, title: name(.chat(to)), at: now - 1) }
        else if let job, let tty = job.tty { track(me, path: job.path, sid: nil, tty: tty, title: job.path == "api/new" ? "New chat" : "", at: now - 1) }
        else { show(id) }
        if let job { thread.sent(id, .gone, route: DeskThread.route(job.path, to: job.path == "api/new" ? "" : name(job.sid.map { .chat($0) } ?? .anyone), queued: job.queued, started: job.started, why: job.why)) }
        if let job { filed(id, me, task: job.task, sid: job.sid, tty: job.tty, parts: said, into: job.thread) }
        asked = now - 1
    }

    // MARK: answers

    /// Chats a message can go to.
    var chats: [DeskChat] { thread.news.chats }
    private func chat(_ sid: String) -> DeskChat? { chats.first { $0.sid == sid } }
    /// Where typed words go, and what is left of them: shown before you send.
    var address: (target: Target, text: String) {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let inside, let e = thread.entry(inside) { return (e.chat.map(Target.chat) ?? .anyone, t) }
        if let a = DeskThread.addressed(t, chats) { return (.chat(a.sid), a.text) }
        if target != .anyone { return (target, t) }
        if asking == nil, let e = thread.only, let c = e.card, DeskThread.answers(t, e) { return (.chat(c.sid), t) }
        return (.anyone, t)
    }
    func name(_ t: Target, or nobody: String = "Hailback decides") -> String {
        if t == .main { return "Main chat (starts it)" }
        guard case .chat(let sid) = t else { return nobody }
        return chat(sid)?.title ?? (thread.news.cards + thread.news.finished).first { $0.sid == sid }?.title ?? "that chat"
    }

    /// Something on its way to a chat, with all that is needed to try it again.
    private struct Outgoing {
        let me: String, to: String, path: String, body: [String: Any], e: DeskThread.Entry?, how: String, typed: Bool, was: (Target, Int?), began: Int?, why: String, part: Int?, round: Int
        let then: ([String: Any]) -> Void
        var t: Delivery.Try? = nil, looked = 0.0
    }
    private var pending: [Int: Outgoing] = [:]  // got no answer: what became of them isn't known yet
    /// Your words show at once; what became of them follows under them. `to`: the chat's name, or the folder of a new one.
    private func run(_ me: String, to: String, _ e: DeskThread.Entry?, how: String = "Answered", bubble: Int? = nil, typed: Bool = false, root: Int? = nil, why: String = "", part: Int? = nil,
                     _ path: String, _ body: [String: Any], then: @escaping ([String: Any]) -> Void = { _ in }) {
        guard !busy else { return }
        busy = true
        let names = path == "api/new" || path == "api/voice/main" ? "" : to  // whose name goes with your words
        let id = bubble ?? add(.me(me, to: names), sent: .going, root: root ?? Self.root(e))
        thread.sent(id, .going, route: names.isEmpty ? "Sending…" : "Sending to \(names)…")
        if bubble != nil { thread.went(id, to: names) }
        let o = Outgoing(me: me, to: to, path: path, body: body, e: e, how: how, typed: typed, was: (target, replied), began: began, why: why, part: part, round: round, then: then)
        if typed { draft = ""; target = .anyone }
        Task {
            let end = await HailbackAPI.shared.deliver(path, body)
            busy = false
            settle(id, o, end)
        }
    }
    /// How it went, now or after another look.
    private func settle(_ id: Int, _ was: Outgoing, _ end: Delivery.End) {
        var o = was
        guard o.round == round || thread.entry(id) != nil else { return }
        func failed(_ why: String) {
            var back = o.was
            if case .anyone = back.0, back.1 == nil, inside == nil, let sid = o.body["sid"] as? String, chat(sid) != nil { back.0 = .chat(sid) }  // you wrote its name first, and that isn't in the words any more
            pending[id] = nil
            thread.sent(id, .failed(why), route: "")
            if let p = o.part { thread.end(p, "Didn't work") }
            if o.typed, o.round == round, draft.isEmpty { restore(o.me, back, o.began) }
            load()
        }
        switch end {
        case .refused(let why): failed(why)
        case .answered(let r):
            if let why = Self.wrong(r) { failed(why); return }
            pending[id] = nil
            if let p = o.part { thread.end(p, "Done") }
            o.then(r)
            let started = o.path == "api/voice/main" && r["tty"] is String
            thread.sent(id, .gone, route: DeskThread.route(o.path, to: o.to, queued: r["queued"] as? Bool == true, started: started, why: o.why))
            let to = o.body["sid"] as? String ?? r["sid"] as? String, tty = to == nil ? r["tty"] as? String : nil
            // a no to a permission stops the chat: nothing comes of it
            if to != nil || tty != nil, !(o.path == "api/key" && o.how == "You said no"), Self.gives.contains(o.path) || DeskThread.presses.contains(o.path) {
                track(o.me, path: o.path, sid: to, tty: tty, title: o.path == "api/new" ? "New chat in \(o.to)" : o.to, at: thread.entry(id)?.at ?? now)
            } else { show(id) }
            if let e = o.e { DeskUse.note("answered", e.card?.kind); thread.done(e.id, o.how) }
            if let r = thread.entry(id)?.root { thread.follow([], r, now: now); keep() }
            store?.refresh(); asked = now - 1  // look again in a second
        case .open(let t, let why, let again):  // the words stay here, not in the box: Enter there would send them a second time
            o.t = t; o.looked = now; pending[id] = o
            thread.sent(id, .unsure(why, again: again), route: "")
            if let p = o.part { thread.end(p, "I can't tell yet") }
        }
    }
    /// Words without an answer: asked about again as long as the Desk is open. Only looking; nothing is sent.
    private func recheck() {
        for (id, o) in pending where now - o.looked > 6 {
            guard let t = o.t, case .unsure(_, again: true)? = thread.entry(id)?.sent else { continue }
            pending[id]?.looked = now
            Task {
                guard let f = try? await HailbackAPI.shared.fate(t), case .unsure? = thread.entry(id)?.sent else { return }
                settle(id, o, Delivery.end(f, t))
            }
        }
    }
    /// The same words with the same key: the server does them once, however often this is pressed.
    func tryAgain(_ id: Int) {
        guard !busy, let o = pending[id], let t = o.t else { return }
        busy = true; thread.sent(id, .going, route: "Checking what became of it…")
        Task {
            let end = await HailbackAPI.shared.deliver(o.path, o.body, again: t)
            busy = false; settle(id, o, end)
        }
    }
    /// You looked, and it isn't there: from here it's a new message.
    func putBack(_ id: Int) {
        guard let o = pending[id], draft.isEmpty else { return }
        pending[id] = nil; thread.sent(id, .failed("You put these words back in the box."))
        restore(o.me, (canReach(id).map(Target.chat) ?? .anyone, nil), o.began)
    }
    func forget(_ id: Int) { pending[id] = nil; thread.sent(id, .failed("You closed this. It isn't known whether it arrived.")) }
    /// The chat words without an answer were for.
    func canReach(_ id: Int) -> String? { (pending[id]?.body["sid"] as? String).flatMap { chat($0)?.sid } }
    func look(_ id: Int) { if let sid = canReach(id) { openChat(sid) } }
    func isWords(_ id: Int) -> Bool { pending[id].map { ["api/voice/send", "api/voice/main", "api/new"].contains($0.path) } ?? false }
    /// Words that didn't go are back in the box, for the same chat. They can't answer anything that waits until you type again.
    /// `from`: the card you wrote them for; if another is in front now, they aren't taken as about that one.
    private func restore(_ text: String, _ to: (Target, Int?), _ from: Int?) { draft = text; target = to.0; replied = to.1; meant = []; began = from }
    private static func wrong(_ r: [String: Any]) -> String? {
        if r["ok"] as? Bool == true { return nil }
        let e = r["error"] as? String ?? "It didn't work."
        return e == "changed" ? "That chat has moved on, so nothing was sent." : e.prefix(1).uppercased() + e.dropFirst() + (e.hasSuffix(".") ? "" : ".")
    }

    /// Yes or no to a request: only for the exact one in that message.
    func permit(_ e: DeskThread.Entry, _ yes: Bool, typed: Bool = false) {
        guard ready, let c = live(e), c.kind == "approval", let r = c.request, r.whole, r.choices.isEmpty else { return }
        run(yes ? "Yes" : "No", to: c.title, e, how: yes ? "You said yes" : "You said no", typed: typed, "api/key", ["sid": c.sid, "key": yes ? "1" : "3", "print": c.print])
    }
    func pick(_ e: DeskThread.Entry, _ i: Int, typed: Bool = false) {
        guard ready, let c = live(e), let r = c.request, r.whole, r.choices.indices.contains(i) else { return }
        let o = r.choices[i]
        let (path, body): (String, [String: Any]) = o.index.map { ("api/screen-choose", ["sid": c.sid, "index": $0, "print": c.print]) } ?? ("api/key", ["sid": c.sid, "key": o.key ?? "", "print": c.print])
        run(o.label, to: c.title, e, how: "You chose \(o.label)", typed: typed, path, body)
    }
    /// A yes to the one question it asked, in its own words.
    func agree(_ e: DeskThread.Entry) {
        guard ready, let c = live(e), !c.yes.isEmpty || c.plain, c == e.card else { return }
        run("Yes", to: c.title, e, how: "You said yes", "api/voice/send", ["sid": c.sid, "text": c.reply(true), "view": c.view])
    }
    func decline(_ e: DeskThread.Entry) {
        guard ready, let c = live(e), !c.yes.isEmpty || c.plain, c == e.card else { return }
        run("No", to: c.title, e, how: "You said no", "api/voice/send", ["sid": c.sid, "text": c.reply(false), "view": c.view])
    }
    func stop(_ e: DeskThread.Entry) {
        guard ready, let c = live(e), c.kind == "stuck" else { return }
        run("Stop", to: c.title, e, how: "Told to stop", "api/interrupt", ["sid": c.sid])
    }
    /// The message as it is now, if it still waits: what you clicked must be what you saw.
    private func live(_ e: DeskThread.Entry) -> DeskCard? { guard let n = thread.entry(e.id), n.waiting, n.card?.view == e.card?.view, n.card?.print == e.card?.print else { return nil }; return n.card }
    func later() { let e = aboutNow; DeskUse.note("later", e?.card?.kind); thread.putOff(inside == nil ? nil : e?.id) }
    /// The next words you type go to that chat.
    func reply(_ e: DeskThread.Entry) { guard let c = e.card else { return }; if !focusing, let r = e.root ?? inside { if inside != r { enter(r) }; replied = e.id; return }; target = .chat(c.sid); replied = e.id }
    func openChat(_ c: DeskCard) { DeskUse.note("opened", c.kind); openChat(c.sid) }
    func openChat(sid: String) { openChat(sid) }
    private func openChat(_ sid: String) {
        if docked { store?.selected = sid; return }
        stash()  // it would cover the chat
        AvatarPanel.shared.open(sid)
    }
    /// The answer this card is about, whatever the chat has said since.
    func showWhole(_ e: DeskThread.Entry, again: Bool = false) {
        guard let c = e.card else { return }
        if whole[e.id] != nil, !again { whole[e.id] = nil; return }
        guard let reply = c.reply, !reply.isEmpty else { whole[e.id] = .failed("The Hailback server is older than this app: update it to see the whole answer."); return }
        whole[e.id] = .loading
        Task {
            let got: Whole
            do { got = .text(try await HailbackAPI.shared.deskAnswer(c.sid, reply: reply)) } catch {
                let n = error as NSError
                got = .failed(n.domain == "HailbackAnswer" ? n.localizedDescription : n.code == 404 ? "The Hailback server is older than this app: update it to see the whole answer." : "Hailback's server didn't answer.")
            }
            if whole[e.id] == .loading { whole[e.id] = got }  // not when you hid it meanwhile
        }
    }

    /// What Enter would do now, and with which chat.
    private var aim: (route: DeskThread.Route, named: String?) {
        let (to, text) = address
        var named: String?  // you picked the chat, or began with its name
        if case .chat(let sid) = to, inside != nil || target != .anyone || DeskThread.addressed(draft, chats) != nil { named = sid }
        if to == .main { return (.free, nil) }
        if let inside, thread.entry(inside)?.chat == nil { return (.refuse("That chat is still starting. Try again in a moment."), nil) }
        // one at a time: a yes is for the card you saw when you began, not for one that took its place
        let changed = swapped && (named == nil || thread.waiting.last { $0.card?.sid == named }?.card?.kind == "approval")
        let r = thread.route(text, to: named, meant: changed ? meant.subtracting([thread.front].compactMap { $0 }) : meant, replied: replied, asking: asking?.id)
        if r == .free, let named, chat(named) == nil { return (.refuse("That chat is asking for an approval, or has ended."), nil) }
        return (r, named)
    }
    /// Another card took the place of the one you began to type at.
    private var swapped: Bool { focusing && began != thread.facing }
    /// The same in words, shown while you type.
    var preview: String {
        guard !address.text.isEmpty else { return "" }
        let a = aim
        return DeskThread.preview(a.route, card: nil, to: a.named.map { name(.chat($0)) }, busy: a.named.flatMap { chat($0)?.busy } == true, main: address.target == .main)
    }
    /// Enter in the box: only ever sends what you typed.
    func send() {
        let (to, text) = address
        guard !text.isEmpty, !busy else { return }
        dictation.cancel()  // exactly what you see is sent, no later words
        let (route, named) = aim
        if to == .main {
            let id = add(.me(text, to: ""), sent: .going)
            run(text, to: "", nil, bubble: id, typed: true, why: "you picked it", "api/voice/main", ["text": text]) { [weak self] r in self?.filed(id, text, task: nil, sid: r["sid"] as? String, tty: r["tty"] as? String, parts: []) }
            return
        }
        switch route {
        case .refuse(let why): refuse(text, why)
        case .confirm(let yes): guard ready else { return }; draft = ""; goAhead(yes)
        case .entry(let e):
            guard ready, let c = e.card else { return }
            if c.kind == "approval" { answer(e, c, text); return }
            run(text, to: c.title, e, typed: true, "api/voice/send", ["sid": c.sid, "text": text, "view": c.view])
        case .free:
            guard let sid = named else { decide(text, card: !swapped); return }
            guard let view = chat(sid)?.view else { refuse(text, "That chat is asking for an approval, or has ended."); return }
            let said = thread.entry(replied)  // Reply under a message: it goes on in that one's thread
            let id = add(.me(text, to: name(to)), sent: .going, root: inside ?? (said?.card?.sid == sid ? Self.root(said) : nil))
            run(text, to: name(to), nil, bubble: id, typed: true, "api/voice/send", ["sid": sid, "text": text, "view": view]) { [weak self] _ in self?.filed(id, text, task: nil, sid: sid, tty: nil, parts: []) }
        }
    }
    /// Nothing was sent, and why. More than a yes or no stays in the box.
    private func refuse(_ text: String, _ why: String) {
        add(.me(text, to: ""), root: inside); add(.note(why), root: inside); replied = nil
        if DeskThread.yesNo(text) != nil { draft = "" }
    }
    private func answer(_ e: DeskThread.Entry, _ c: DeskCard, _ text: String) {
        guard let r = c.request, r.whole else { refuse(text, "I can't show all of that one. Open the chat to answer it."); return }
        if !r.choices.isEmpty {
            if let i = DeskThread.choice(text, in: r.choices) { pick(e, i, typed: true) } else { refuse(text, "Pick one of the choices, by name or number, or open the chat.") }
        } else if let yes = DeskThread.yesNo(text) { permit(e, yes, typed: true) } else { refuse(text, "It needs a yes or a no first. Nothing was sent.") }
    }
    /// No chat named: Hailback works out what you mean and does it. A harmless guess waits a few seconds so you can stop it;
    /// it asks only when it isn't sure, or a mistake would be serious.
    /// `card`: the one on the screen is still the one you were writing about; else it doesn't go along.
    private func decide(_ text: String, card seen: Bool = true) {
        busy = true
        if let a = asking { thread.done(a.id, "Not done"); asking = nil }
        let e = seen ? thread.about(now) : nil, card = Self.about(e), from = began, alone = focusing, id = add(.me(text, to: ""), sent: .going), mine = round
        thread.sent(id, .going, route: "Working out where this goes…")
        draft = ""
        Task {
            let d = try? await HailbackAPI.shared.post("api/voice/decide", ["heard": text, "threads": thread.brief].merging(card.map { ["open": "", "card": $0] } ?? [:]) { $1 })
            busy = false
            guard mine == round else { return }
            guard let d else { thread.sent(id, .failed("Hailback's server didn't answer. Nothing was done.")); if draft.isEmpty { restore(text, (.anyone, nil), from) }; return }
            if d["changed"] as? Bool == true {  // nothing went: your words are back in the box, not lost
                thread.sent(id, .failed("Not sent: that chat said something new meanwhile. Your words are back in the box; press Enter to send them."))
                if draft.isEmpty { restore(text, (.anyone, nil), from) }
                load(); return
            }
            if d["failed"] as? Bool == true {
                thread.sent(id, .failed("\(d["say"] as? String ?? "It didn't work.") Your words are back in the box."), route: "")
                if draft.isEmpty { restore(text, (.anyone, nil), from) }
                return
            }
            thread.sent(id, .gone, route: "")
            let say = d["say"] as? String ?? "", confirm = d["confirm"] as? String ?? ""
            if let p = d["post"] as? [String: Any] {
                // for the chat it's about: your own words go, if it still says the same; a permission takes only a clear yes or no
                if d["moved"] == nil, let sid = card?["sid"] as? String, d["sid"] as? String == sid {
                    if card?["kind"] as? String == "approval" { add(.note("It needs a clear yes or no first. Nothing was sent.")); return }
                    if p["path"] as? String == "api/voice/send", let view = card?["view"] as? String {
                        run(text, to: name(.chat(sid)), e, bubble: id, "api/voice/send", ["sid": sid, "text": text, "view": view]) { [weak self] _ in
                            self?.filed(id, text, task: d["task"] as? String, sid: sid, tty: nil, parts: [], on: e, into: d["thread"] as? Int)
                        }
                        return
                    }
                }
                guard let path = p["path"] as? String, let body = p["body"] as? [String: Any] else { add(.note("I couldn't do that. Nothing was sent.")); return }
                let sid = body["sid"] as? String ?? d["sid"] as? String, told = Self.gives.contains(path), why = d["why"] as? String ?? ""  // told: the line under your words says it
                if alone, !DeskThread.mayPress(path, sid, d["shown"] as? String ?? "", card: e?.card) { add(.note("That permission wasn't the card in front of you, so nothing was done. Look at its card, then answer it.")); return }
                switch thread.next(confirm: confirm, trust: d["trust"] as? Bool == true, wait: d["wait"] as? Double, say: say, text: d["text"] as? String ?? "", path: path, sid: sid, print: d["shown"] as? String ?? "") {
                case .refuse(let why): add(.note(why))
                case .ask(let q): asking = (add(.confirm(q)), id, d)
                case .now: act(text, id, path, body, sid, then: told ? "" : say, why: why, task: d["task"] as? String, into: d["thread"] as? Int)
                case .soon(let wait):
                    guard docked || floating else {  // you went to another tab meanwhile: you couldn't see it, nor stop it
                        thread.sent(id, .failed("Not sent: you left the Desk before I could show you what I'd do. Your words are back in the box; press Enter to send them."))
                        if draft.isEmpty { restore(text, (.anyone, nil), from) }
                        return
                    }
                    let words = d["text"] as? String ?? "", g = add(.doing(say + (words.isEmpty || words == text ? "" : "\n“\(words)”")))
                    going = g; busy = true
                    try? await Task.sleep(for: .seconds(wait))
                    guard mine == round, going == g else { return }  // you stopped it, or closed the Desk
                    going = nil; busy = false
                    guard !DeskThread.presses.contains(path) || thread.shows(sid, d["shown"] as? String ?? "") else { thread.done(g, "It asks something else now. Nothing was done."); return }
                    thread.done(g, "Doing it…"); act(text, id, path, body, sid, then: "", why: why, part: g, task: d["task"] as? String, into: d["thread"] as? Int)
                }
                return
            }
            if d["do"] as? String == "open", let sid = d["sid"] as? String { openChat(sid); return }
            thread.say(add(.hailback(say.isEmpty ? "I didn't get that." : say)))
        }
    }
    @Published private(set) var going: Int?  // what is about to happen
    func halt() { guard let g = going else { return }; going = nil; busy = false; thread.done(g, "Cancelled. Nothing was done.") }
    /// Whom an action is for, as you know them: a chat, or the folder of a new one.
    private func whom(_ path: String, _ body: [String: Any], _ sid: String?) -> String {
        if path == "api/new" { let p = (body["path"] as? String ?? "~") as NSString; return p == "~" ? "your home folder" : p.lastPathComponent }
        return path == "api/voice/main" ? "" : sid.map { name(.chat($0)) } ?? ""
    }
    /// Carries it out; the line under your words says where they went, or why not.
    private func act(_ text: String, _ id: Int, _ path: String, _ body: [String: Any], _ sid: String?, then: String, why: String, part: Int? = nil, task: String?, into: Int?) {
        let e = path == "api/voice/send" ? thread.waiting.last { $0.card?.sid == sid } : nil
        run(text, to: whom(path, body, sid), e, bubble: id, why: why, part: part, path, body) { [weak self] r in
            var parts = part.map { [$0] } ?? []
            if !then.isEmpty, let said = self?.add(.hailback(then)) { parts.append(said) }
            if Self.gives.contains(path) { let at = path == "api/voice/send" ? sid : r["sid"] as? String; self?.filed(id, text, task: task, sid: at, tty: at == nil ? r["tty"] as? String : nil, parts: parts, on: e, into: into) }
        }
    }
    private static let gives: Set<String> = ["api/voice/send", "api/voice/main", "api/new"]  // these give a chat something to do
    func goAhead(_ yes: Bool) {
        guard ready, let a = asking else { return }
        asking = nil
        thread.done(a.id, yes ? "You said yes" : "You said no")
        guard yes, let p = a.decision["post"] as? [String: Any], let path = p["path"] as? String, let body = p["body"] as? [String: Any] else { return }
        guard !DeskThread.presses.contains(path) || thread.shows(body["sid"] as? String, a.decision["shown"] as? String ?? "") else { add(.note("It asks something else now. Nothing was done.")); return }
        let to = path == "api/voice/send" ? body["sid"] as? String : nil, words = a.me
        let y = add(.me("Yes", to: ""), sent: .going)
        run("Yes", to: whom(path, body, body["sid"] as? String), nil, bubble: y, why: a.decision["why"] as? String ?? "", path, body) { [weak self] r in
            if Self.gives.contains(path), let self, case .me(let text, _)? = self.thread.entry(words)?.what {
                let sid = to ?? r["sid"] as? String
                self.filed(words, text, task: a.decision["task"] as? String, sid: sid, tty: sid == nil ? r["tty"] as? String : nil, parts: [a.id, y], into: a.decision["thread"] as? Int)
            }
        }
    }
}

/// How many cards you handled here and how many made you open the chat (~/.config/hailback/desk-use.jsonl, this Mac only; no names or words).
enum DeskUse {
    static func note(_ did: String, _ kind: String?) {
        guard let kind else { return }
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
    var body: some View {
        Button("Floating Desk") { Desk.shared.toggle() }.keyboardShortcut("d").disabled(!on)
        Button("Desk Tab") { Desk.shared.showPage() }.keyboardShortcut("0").disabled(!on)
    }
}

/// Takes the keyboard, but never makes Hailback the front app.
private final class DeskPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {  // Esc: the microphone first, then the Desk
        if !Desk.shared.back() { Desk.shared.close() }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, e.charactersIgnoringModifiers == "c", Desk.shared.copyPicked() { return true }
        return super.performKeyEquivalent(with: e)
    }
}
/// Its buttons work on the first click, while another app keeps the keyboard.
private final class DeskHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The Desk as a tab: the same conversation, as big as Hailback's window.
struct DeskPage: View {
    @ObservedObject private var desk = Desk.shared
    var body: some View {
        ZStack {  // not a Group: that one appears and disappears with what's in it
            if desk.floating {
                VStack(spacing: 12) {
                    Text("The Desk is floating").font(Look.strong).foregroundStyle(Look.ink)
                    Button("Bring It Here") { desk.dock() }.buttonStyle(DeskButton(main: true))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { DeskView(docked: true) }
        }
        .background(Look.page).background(DeskWindow())
        .onAppear { desk.dock() }.onDisappear { desk.leave() }
        .onChange(of: desk.floating) { _, on in if !on { desk.dock() } }
        .navigationTitle("Desk").navigationSubtitle("")
    }
}
/// Which window the tab is in.
private struct DeskWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ v: NSView, context: Context) {}
    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { Desk.shared.page = window; Desk.shared.select.watch(window) } else { Desk.shared.leave() }  // the window was closed
        }
    }
}

// MARK: - the conversation

struct DeskView: View {
    var docked = false  // in Hailback's window, not the floating card
    static let column = 760.0  // as wide as lines stay easy to read
    static let card = 640.0    // one at a time
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desk.shared
    @ObservedObject private var voice = VoiceControl.shared
    @ObservedObject private var dictation = Desk.shared.dictation
    @ObservedObject private var select = Desk.shared.select
    @ObservedObject private var speaker = Speaker.shared
    @AppStorage(Prefs.voiceControl) private var voiceOn = false
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var typing: Bool
    @AppStorage(Prefs.desk) private var on = false
    @State private var tall = 60.0    // how high the conversation is
    @State private var page = 0.0     // how high its place in the window is
    @State private var away = false   // you scrolled up to read; what comes in doesn't move it

    var body: some View {
        if docked { inner.frame(maxWidth: .infinity, maxHeight: .infinity) } else { floating }
    }
    /// The empty parts of the card move it.
    @ViewBuilder private var handle: some View { if !docked { DeskHandle(does: .move) } }
    private func small(_ icon: String, _ what: String, _ label: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Look.muted).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(what).accessibilityLabel(label)
    }
    private var inner: some View {
        VStack(spacing: 0) {
            HStack {
                if let t = task {
                    Button { desk.enter(nil) } label: { HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text("Thread").font(Look.labelStrong) }.foregroundStyle(Look.ink).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Back to everything (Esc)").accessibilityLabel("Back to everything")
                    Text(desk.name(t.chat.map { .chat($0) } ?? .anyone, or: "Starting…")).font(Look.label).foregroundStyle(Look.muted).lineLimit(1).frame(maxWidth: .infinity, minHeight: 20, alignment: .leading).overlay(handle)
                } else if desk.history {
                    Button { desk.only = nil; desk.history = false } label: { HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text("History").font(Look.labelStrong) }.foregroundStyle(Look.ink).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Back to one at a time (Esc)").accessibilityLabel("Back to one at a time")
                    Color.clear.frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20).overlay(handle)
                    ForEach(DeskThread.Status.allCases, id: \.self) { s in if let n = desk.thread.counts[s] { chip(s, n) } }
                } else if desk.thread.listing {
                    Button { desk.list(false) } label: { HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text("All chats").font(Look.labelStrong) }.foregroundStyle(Look.ink).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Back to one at a time (Esc)").accessibilityLabel("Back to one at a time")
                    Color.clear.frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20).overlay(handle)
                } else {
                    if docked {
                        Button { store.leaveDesk() } label: { HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text("Back to chats").font(Look.labelStrong) }.foregroundStyle(Look.ink).contentShape(Rectangle()) }
                            .buttonStyle(.plain).keyboardShortcut("[").help("To the chat you came from (⌘[)")
                    } else { Text("Desk").font(Look.labelStrong).foregroundStyle(Look.ink) }
                    Color.clear.frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20).overlay(handle)
                    DeskPlace(desk: desk)
                    small("list.bullet", "All your chats: filter and sort them", "All chats") { desk.list(true) }
                }
                if docked {
                    if !desk.focusing { small("eraser", "Clear: tasks that aren't done stay", "Clear") { desk.clear() } }
                    small("pip.exit", "Float over other apps (⌘D)", "Float over other apps") { desk.open() }
                } else {
                    small("macwindow", "Open as a tab in Hailback (⌘0)", "Open as a tab in Hailback") { desk.showPage() }
                    small("xmark", "Close and clear (Esc)", "Close") { desk.close() }
                }
            }.padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 9)
            if !docked || !desk.focusing { Rectangle().fill(Look.hairline).frame(height: 1) }
            if !docked, desk.ownAvatar, desk.chosen.height == 0 || desk.size.height >= 420 { DeskAvatar(state: face).frame(width: 96, height: 96).accessibilityHidden(true) }
            if !desk.trouble.isEmpty { Text(desk.trouble).font(Look.label).foregroundStyle(Look.bad).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, 6) }
            if desk.focusing { focus } else { conversation }
            bar.frame(maxWidth: docked ? (desk.focusing ? Self.card : Self.column) : .infinity).padding(.bottom, docked && desk.focusing ? 14 : 0)
        }
        .environment(\.openURL, OpenURLAction { DeskText.web($0) ? .systemAction : .discarded })
        .onAppear { typing = true }
    }
    private var floating: some View {
        inner.background(DeskHandle(does: .move))
        .background(Look.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.edge).allowsHitTesting(false))
        .overlay { DeskEdges(corner: desk.corner) }
        .onGeometryChange(for: Double.self) { $0.size.height } action: { desk.shown = $0 }
        .padding(8)
        .frame(width: desk.size.width, height: desk.size.height, alignment: desk.corner)
        .onChange(of: on) { _, now in if !now { desk.close() } }
    }

    /// The task whose thread is open.
    private var task: DeskThread.Entry? { desk.thread.entry(desk.inside) }
    private var listed: [DeskThread.Entry] {
        if let t = task { return [t] + desk.thread.thread(t.id) }
        return desk.thread.timeline.filter { e in desk.only.map { desk.thread.status(e.id) == $0 } ?? true }
    }
    /// How many tasks stand like that; a click shows only those.
    private func chip(_ s: DeskThread.Status, _ n: Int) -> some View {
        let on = desk.only == s
        return Button { desk.only = on ? nil : s } label: {
            HStack(spacing: 4) { Circle().fill(s.dot).frame(width: 6, height: 6); Text("\(n) \(s.counted(n))").font(Look.caption).foregroundStyle(on ? Look.ink : Look.muted) }
                .padding(.horizontal, 7).frame(height: 24).background(on ? Look.bubble : .clear, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).fixedSize().help(on ? "Show everything" : "\(s.means). Click to show only these").accessibilityLabel("\(n) \(n == 1 ? "task" : "tasks"): \(s.name)").accessibilityHint(on ? "Shows everything again" : "Shows only these").accessibilityAddTraits(on ? .isSelected : [])
    }

    /// In a conversation it listens, thinks and speaks; otherwise it shows how your chats are doing.
    private var face: AvatarState {
        var s = desk.avatar
        guard talkingHere || speaker.speakingID == "desk" else { return s }
        s.mood = speaker.speakingID != nil ? .talk : voice.phase == .listening ? .listen : voice.phase == .thinking ? .think : .wait
        return s
    }
    private var talkingHere: Bool { voice.atDesk && voice.phase != .idle }

    /// One thing at a time, in the middle of the page.
    private var focus: some View {
        let room = max(100, desk.size.height - (desk.ownAvatar ? 300 : 190) - (isLive ? 56 : 0) - Double(min(2, desk.thread.follows.count)) * 48)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) { if desk.thread.listing { DeskList(desk: desk) } else { DeskFocus(desk: desk, docked: docked) }; live }
                .padding(.horizontal, docked ? 12 : 16).padding(.vertical, 16)
                .frame(maxWidth: docked ? Self.card : .infinity)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { tall = $0 }
                .frame(maxWidth: .infinity, minHeight: docked ? page : nil, alignment: desk.thread.listing ? .top : .center)
                .background(handle)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { page = $0 }
        .frame(height: docked || desk.chosen.height > 0 ? nil : min(max(tall, 120), room))
    }

    // MARK: the messages

    private var conversation: some View {
        let room = max(100, desk.size.height - (desk.ownAvatar ? 300 : 190) - (isLive ? 56 : 0))
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if desk.thread.entries.isEmpty, !talkingHere { empty }
                    else if listed.isEmpty { Text("No tasks like that now.").font(Look.label).foregroundStyle(Look.muted).frame(maxWidth: .infinity) }
                    ForEach(listed) { e in
                        VStack(alignment: .leading, spacing: 20) {
                            DeskMessage(desk: desk, e: e, inside: task != nil)
                            if e.id == task?.id { replies }
                        }
                            .background(DeskRow(id: e.id, select: select))
                            .overlay { if select.picked.contains(e.id) { RoundedRectangle(cornerRadius: Look.box, style: .continuous).fill(Look.newsDot.opacity(0.18)).padding(-7).allowsHitTesting(false) } }
                            .accessibilityAddTraits(select.picked.contains(e.id) ? .isSelected : []).id(e.id)
                            .transition(still ? .opacity : .opacity.combined(with: .offset(y: 10)))
                    }
                    live
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 18).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
                .animation(still ? nil : .easeOut(duration: 0.22), value: listed.count)
                .frame(maxWidth: docked ? Self.column : .infinity).frame(maxWidth: .infinity)
                .background(handle)  // the scroll view keeps clicks from the one behind the card
                .onGeometryChange(for: Double.self) { $0.size.height } action: { tall = $0 }
                .background(DeskScrolled { away = $0 > 60 })
            }
            .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.bottom)
            .frame(height: docked || desk.chosen.height > 0 ? nil : min(max(tall, 120), room))
            .overlay(alignment: .bottom) { if away { jump(reader) } }
            .onChange(of: desk.inside) { _, _ in down(reader); typing = true }
            .onChange(of: desk.thread.entries.last?.id) { _, _ in
                // it follows, unless you're reading further up; your own words always show
                var mine = false
                if case .me? = desk.thread.entries.last?.what { mine = true }
                if mine || !away { down(reader) }
            }
            .onChange(of: desk.jumpTo.n) { _, _ in away = true; Task { try? await Task.sleep(for: .milliseconds(60)); withAnimation(still ? nil : .easeOut(duration: 0.2)) { reader.scrollTo(desk.jumpTo.id, anchor: .center) } } }
            .onChange(of: tall) { _, _ in if !away { down(reader) } }  // a summary came in, or buttons went
            .onChange(of: voice.heard) { _, _ in if talkingHere { down(reader) } }
            .onChange(of: voice.phase) { _, _ in if talkingHere { down(reader) } }
        }
    }
    private var replies: some View {
        let n = desk.thread.thread(desk.inside ?? 0).count
        return HStack(spacing: 10) {
            Text(n == 0 ? "No updates yet" : n == 1 ? "1 update" : "\(n) updates").font(Look.caption).foregroundStyle(Look.muted).fixedSize()
            Rectangle().fill(Look.hairline).frame(height: 1)
        }
    }
    private func down(_ r: ScrollViewProxy) {
        away = false
        Task { try? await Task.sleep(for: .milliseconds(30)); withAnimation(still ? nil : .easeOut(duration: 0.2)) { r.scrollTo("end", anchor: .bottom) }
            try? await Task.sleep(for: .milliseconds(300)); if !away { r.scrollTo("end", anchor: .bottom) }  // it was still growing into view
        }
    }
    private func jump(_ r: ScrollViewProxy) -> some View {
        Button { down(r) } label: {
            Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.ink).frame(width: 30, height: 30)
                .background(Look.lifted, in: Circle()).overlay(Circle().strokeBorder(Look.edge)).contentShape(Circle())
        }.buttonStyle(.plain).padding(.bottom, 8).help("To the latest").accessibilityLabel("To the latest message")
    }
    private var empty: some View {
        VStack(spacing: 6) {
            Text(desk.loaded ? "Nothing needs you" : "One moment…").font(.system(size: 18, weight: .medium)).foregroundStyle(Look.ink)
            if desk.loaded {
                Text("When a chat asks something or finishes, it shows up here.").font(Look.label).foregroundStyle(Look.muted)
                Text("You can also ask, typed or live: “start a new chat in my shop folder and fix the header”.").font(Look.label).foregroundStyle(Look.muted)
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    /// A spoken exchange while it's going on; when it's done it becomes messages.
    @ViewBuilder private var live: some View {
        if talkingHere {
            if (!voice.heard.isEmpty && !voice.onDesk) || (voice.phase == .listening && voice.heard.isEmpty) { DeskBubble(text: voice.heard.isEmpty ? "Listening…" : voice.heard, faint: voice.heard.isEmpty) }
            if voice.phase == .thinking { Text("Thinking…").font(Look.read).foregroundStyle(Look.muted) }
            if voice.canAnswer {
                VStack(alignment: .leading, spacing: 10) {
                    Text(voice.message).font(Look.read).lineSpacing(Look.leading).foregroundStyle(Look.ink).textSelection(.enabled)
                    if let c = desk.thread.waiting.last(where: { $0.card?.sid == voice.permissionFor })?.card, let r = c.request, r.choices.isEmpty { DeskCode(text: r.text) }  // what you're agreeing to stays in view
                    HStack(spacing: 8) {
                        Button("Yes") { voice.click(yes: true) }.buttonStyle(DeskButton(main: true))
                        Button("No") { voice.click(yes: false) }.buttonStyle(DeskButton())
                    }
                }
            } else if voice.phase == .sending {
                VStack(alignment: .leading, spacing: 10) { Text(voice.message).font(Look.read).lineSpacing(Look.leading).foregroundStyle(Look.ink); Button("Stop") { voice.dismiss() }.buttonStyle(DeskButton()) }
            } else if voice.phase == .note || voice.phase == .question, !voice.message.isEmpty, !shown(voice.message) {
                Text(voice.message).font(Look.read).lineSpacing(Look.leading).foregroundStyle(Look.ink).textSelection(.enabled)
            }
        }
    }
    /// It's in the conversation already.
    private func shown(_ t: String) -> Bool {
        desk.thread.entries.suffix(6).contains { e in if case .hailback(let h) = e.what { return h == t }; return e.card != nil && DeskThread.aloud(e) == t }
    }

    // MARK: the box you type in

    private var bar: some View {
        let to = desk.address.target
        return VStack(spacing: 6) {
            if isLive { liveBar }
            if !desk.thread.waiting.isEmpty, !desk.focusing { waits }
            if desk.focusing, !desk.thread.listing { DeskFollows(desk: desk, most: docked ? 3 : 2) }
            VStack(spacing: 6) {
                TextField("", text: $desk.draft, axis: .vertical).lineLimit(1...6).accessibilityLabel("Answer or ask anything")
                    .textFieldStyle(.plain).font(Look.read).lineSpacing(3).foregroundStyle(Look.ink)
                    .background(alignment: .topLeading) {  // the system's own placeholder is too faint to read
                        if desk.draft.isEmpty { Text(dictation.phase == .listening ? "Listening… your words appear here" : dictation.phase == .writing ? "Writing it down…" : task != nil ? "Reply in this thread" : "Answer or ask anything").font(Look.read).foregroundStyle(Look.muted).allowsHitTesting(false).accessibilityHidden(true) }
                    }.focused($typing).onSubmit { desk.send(); typing = true }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.top, 2)
                HStack(spacing: 8) {
                    if task != nil { Text("To: \(desk.name(to, or: "a chat that is starting"))").font(Look.label).foregroundStyle(Look.muted).lineLimit(1) }
                    else { Menu {
                        Button("Hailback decides") { desk.target = .anyone }
                        Divider()
                        ForEach(desk.chats, id: \.sid) { c in Button(c.busy == true ? "\(c.title) (working: it queues)" : c.title) { desk.target = .chat(c.sid) } }
                        if !desk.chats.contains(where: { $0.main == true }) { Divider(); Button("Main chat (starts it)") { desk.target = .main } }
                    } label: { Text("To: \(desk.name(to))").font(Look.label).lineLimit(1) }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Where your words go. Start with a chat's name and a colon to send it there: docs: fix the header") }
                    if desk.target != .anyone, task == nil {
                        Button { desk.target = .anyone } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Look.muted).frame(width: 28, height: 28).contentShape(Rectangle()) }
                            .buttonStyle(.plain).help("Let Hailback decide").accessibilityLabel("Let Hailback decide")
                    }
                    Spacer(minLength: 0)
                    if !isLive {
                        let hears = dictation.phase == .listening, what = hears ? "Stop listening" : "Speak: your words go in the box, and Enter sends them"
                        Button { desk.dictate(); typing = true } label: {
                            Image(systemName: hears ? "mic.fill" : "mic").font(.system(size: 14, weight: .medium))
                                .foregroundStyle(hears ? Look.bad : Look.prose).frame(width: 28, height: 28).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(dictation.phase == .writing).help(what).accessibilityLabel(what)
                        Button { desk.live() } label: {
                            HStack(spacing: 5) { Image(systemName: "waveform").font(.system(size: 12, weight: .semibold)); Text("Live").font(Look.labelStrong) }
                                .foregroundStyle(Look.ink).padding(.horizontal, 10).frame(height: 28).background(Look.bubble, in: Capsule()).contentShape(Capsule())
                        }.buttonStyle(.plain).help("Talk live (⌥`): a pause sends what you said, and answers are read out")
                    }
                    if desk.busy { ProgressView().controlSize(.small).frame(width: 28, height: 28) }
                    else {
                        Button { desk.send(); typing = true } label: {
                            Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.onAction).frame(width: 28, height: 28).background(Look.action, in: Circle())
                        }.buttonStyle(.plain).disabled(desk.address.text.isEmpty).opacity(desk.address.text.isEmpty ? 0.35 : 1).help("Send").accessibilityLabel("Send")
                    }
                }
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 7)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.lifted))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(typing ? Look.muted : Look.edge))
            HStack(spacing: 5) {
                if desk.focusing, dictation.trouble.isEmpty, dictation.phase != .listening, desk.preview.isEmpty { DeskCounts(desk: desk) }
                else { Text(!dictation.trouble.isEmpty ? dictation.trouble : dictation.phase == .listening ? "Listening. Nothing is sent until you press Enter" : desk.preview.isEmpty ? status : desk.preview).lineLimit(2).help(desk.thread.news.working.map(\.title).joined(separator: ", ")) }
                Spacer(minLength: 8)
                if !select.picked.isEmpty {
                    Button { desk.copyPicked() } label: { HStack(spacing: 5) { Text("Copy \(select.picked.count)").foregroundStyle(Look.ink); Keycap("⌘C") }.contentShape(Rectangle()) }.buttonStyle(.plain).padding(.trailing, 6)
                        .accessibilityLabel("Copy \(select.picked.count) messages")
                }
                Text("Send"); Keycap("⏎"); if !docked || task != nil { Text(task != nil ? "Back" : "Close").padding(.leading, 6); Keycap("esc") }
            }.font(Look.caption).foregroundStyle(Look.muted).padding(.horizontal, 6).padding(.top, 2)
        }.padding(.horizontal, 12).padding(.bottom, 10).padding(.top, 4)
        .onChange(of: desk.target) { _, _ in typing = true }
        .onChange(of: voice.phase) { _, p in if p == .listening { dictation.cancel() } }  // one microphone at a time
    }
    private var isLive: Bool { voice.talking && voice.atDesk }
    /// Like a call: whose turn it is, mute, and the way out.
    private var liveBar: some View {
        let speaking = speaker.speakingID != nil && voice.phase != .listening, off = voice.muted || voice.holding
        return HStack(spacing: 8) {
            Image(systemName: off ? "mic.slash.fill" : speaking ? "speaker.wave.2.fill" : "waveform").font(.system(size: 14, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: !still && !off && (speaking || voice.phase == .listening))
                .foregroundStyle(off ? Look.muted : voice.phase == .listening ? Look.bad : Look.news).frame(width: 24)
            Text("Live").font(Look.labelStrong).foregroundStyle(Look.ink)
            Text(voice.holding ? voice.waitingFor : voice.phase == .listening ? (voice.opened ? "Listening. A pause sends it" : "Opening the microphone…") : speaking ? "Speaking" : voice.phase == .thinking ? "Thinking…" : voice.muted ? "Microphone off" : "One moment")
                .font(Look.label).foregroundStyle(Look.muted).lineLimit(1)
            Spacer(minLength: 8)
            if speaking { liveButton("stop.fill", "Stop talking and listen") { voice.interrupt() } }
            if AVCaptureDevice.preferredMicrophoneMode != .voiceIsolation {
                liveButton("person.wave.2", "Noisy room? Choose Voice Isolation: macOS then keeps only your voice, and remembers it for Hailback") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
            }
            liveButton(off ? "mic.slash.fill" : "mic.fill", off ? "Turn the microphone on" : "Mute the microphone") { voice.toggleMute() }
            Button { desk.live() } label: {
                Text("End").font(Look.labelStrong).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 26).background(Look.bad, in: Capsule()).contentShape(Capsule())
            }.buttonStyle(.plain).help("End the live conversation").accessibilityLabel("End the live conversation")
        }.padding(.horizontal, 12).padding(.vertical, 8).deskBox()
    }
    private func liveButton(_ icon: String, _ what: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Look.prose).frame(width: 28, height: 26).contentShape(Rectangle()) }.buttonStyle(.plain).help(what).accessibilityLabel(what)
    }
    private var status: String {
        let w = desk.thread.news.working.count
        return w == 0 ? "" : w == 1 ? "1 chat is working" : "\(w) chats are working"
    }
    /// Always in sight while something waits for you, also when it's further up or in a thread.
    private var waits: some View {
        Button { desk.showUrgent() } label: {
            HStack(spacing: 7) {
                Image(systemName: desk.thread.urgent?.card?.kind == "approval" ? "hand.raised.fill" : "bell.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.needs)
                Text("Waiting for you: \(desk.thread.waits)").font(Look.labelStrong).foregroundStyle(Look.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text("Show").font(Look.label).foregroundStyle(Look.muted)
            }.padding(.horizontal, 12).frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).deskBox().help("Goes to the most urgent one: permissions first").accessibilityLabel("Waiting for you: \(desk.thread.waits)").accessibilityHint("Goes to the most urgent one")
    }
}

/// What you said, under your name like everyone else's.
private struct DeskBubble: View {
    let text: String
    var faint = false, at: Double?, to = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeskWho(name: "You", at: at, to: to)
            Text(text).font(Look.read).lineSpacing(3).foregroundStyle(faint ? Look.muted : Look.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
/// Who says it: initial, name, when.
private struct DeskWho: View {
    let name: String
    var at: Double?, to = "", tag: (String, Color)?
    var body: some View {
        HStack(spacing: 8) {
            Text(name.prefix(1).uppercased()).font(.system(size: 12, weight: .semibold)).foregroundStyle(name == "You" ? Look.onAction : Look.ink).frame(width: 24, height: 24)
                .background(name == "You" ? Look.action : Look.bubble, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).accessibilityHidden(true)
            Text(name).font(Look.strong).foregroundStyle(Look.ink)
            if let tag { Tag(text: tag.0, color: tag.1) }
            if !to.isEmpty { Text("to \(to)").font(Look.caption).foregroundStyle(Look.muted) }
            Spacer(minLength: 8)
            if let at { Text(Date(timeIntervalSince1970: at), style: .time).font(Look.caption).foregroundStyle(Look.muted) }
        }.lineLimit(1).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}
private extension DeskThread.Status {
    var dot: Color { switch self { case .needs: Look.needsDot; case .stuck, .queued, .stopped, .gone: Look.quiet; case .working, .answered: Look.newsDot; case .marked: Look.worksDot } }
    var ink: Color { switch self { case .needs: Look.needs; case .stuck, .queued, .stopped, .gone: Look.muted; case .working, .answered: Look.news; case .marked: Look.works } }
    /// Not by colour alone.
    var icon: String? { switch self { case .answered: "text.bubble"; case .stopped: "stop.fill"; case .gone: "xmark"; case .marked: "checkmark"; default: nil } }
}
/// A command or an edit, whole: sunk into the message it belongs to.
private struct DeskCode: View {
    let text: String
    var body: some View {
        ScrollView([.vertical]) {
            Text(text).font(Look.code).lineSpacing(3).foregroundStyle(Look.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: text.count < 700 && text.filter { $0 == "\n" }.count < 12).deskBox()
    }
}
/// Bigger than the bars' buttons: this is what you came for.
struct DeskButton: ButtonStyle {
    var main = false, big = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        c.label.font(.system(size: big ? 14 : 13, weight: .medium)).lineLimit(1).foregroundStyle(main ? Look.onAction : Look.ink)
            .padding(.horizontal, big ? 22 : 16).frame(minHeight: big ? 38 : 30).background(shape.fill(main ? Look.action : Look.bubble))
            .opacity(!enabled ? 0.45 : c.isPressed ? 0.75 : 1).contentShape(shape)
    }
}

/// One message.
struct DeskMessage: View {
    @ObservedObject var desk: Desk
    let e: DeskThread.Entry
    var inside = false  // in its thread: everything is there already
    var big: Double? = nil  // alone on the page: how big its question is
    var live = true         // its buttons are there

    var body: some View {
        if big != nil, let c = e.card { chat(c) } else if let j = e.job, let s = desk.thread.status(e.id) { job(j, s) } else if !inside, !desk.thread.thread(e.id).isEmpty { row } else { message }
    }
    /// A task: your words, how it stands, its latest news, and the way into its thread.
    private func job(_ j: DeskThread.Job, _ s: DeskThread.Status) -> some View {
        let all = desk.thread.thread(e.id), ask = all.last(where: \.waiting)
        var says = ""
        if case .me(let t, _)? = (inside || e.card == nil ? e : all.first(where: \.words))?.what { says = t }
        return VStack(alignment: .leading, spacing: 10) {
            // it began with what the chat said: in the list your words lead, as for every task
            if !inside, e.card != nil, !e.waiting, let mine = all.first(where: \.words) { DeskMessage(desk: desk, e: mine) } else { message }
            HStack(spacing: 8) {
                Menu {
                    Text(s.means)
                    Divider()
                    if s.over { Button("Mark as in progress") { desk.mark(e.id, done: false) } } else { Button("Mark as done") { desk.mark(e.id, done: true) } }
                    merges
                    if j.sid != nil { Button("Open chat") { desk.openChat(task: e) } }
                } label: {
                    HStack(spacing: 5) {
                        if let i = s.icon { Image(systemName: i).font(.system(size: 9.5, weight: .bold)) } else { Circle().fill(s.dot).frame(width: 7, height: 7) }
                        Text(s.name).font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7)
                    }.foregroundStyle(s.ink).padding(.horizontal, 9).frame(height: 24).background(s.ink.opacity(0.14), in: Capsule()).contentShape(Capsule())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("\(s.means). Click to change it").accessibilityLabel("Status: \(s.name)").accessibilityHint(s.means)
                if !says.hasPrefix(j.title.replacingOccurrences(of: "…", with: "")) { Text(j.title).font(Look.label).foregroundStyle(Look.muted).lineLimit(1) }  // not your own words twice
            }
            if !inside {
                if let ask { DeskMessage(desk: desk, e: ask) } else if let l = latest(all) { quoted(l) }
                way(all, j.title)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    /// A chat you gave no task: its newest message, and the way to the ones before it.
    @ViewBuilder private var row: some View {
        let all = desk.thread.thread(e.id), new = desk.thread.newest(e.id), after = all.filter { $0.id > new?.id ?? 0 }
        VStack(alignment: .leading, spacing: 10) {
            if e.card == nil || new?.id == e.id { message }
            if let new, new.id != e.id { DeskMessage(desk: desk, e: new) }
            if let l = latest(after) { quoted(l) }
            way(all, e.card?.title ?? "")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    /// The other threads of this chat.
    @ViewBuilder private var merges: some View {
        let others = desk.thread.alike(e.id)
        if !others.isEmpty {
            Menu("Merge into") { ForEach(others) { o in Button(desk.thread.name(o)) { desk.merge(e.id, into: o.id) } } }
            if others.count > 1 { Button("Merge all \(others.count + 1) of this chat") { desk.mergeAll(e.id) } }
        }
    }
    private func quoted(_ l: String) -> some View {
        Text(DeskText.marks(l)).font(Look.label).lineSpacing(3).foregroundStyle(Look.prose).lineLimit(3).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Look.edge).frame(width: 2) }
    }
    private func way(_ all: [DeskThread.Entry], _ title: String) -> some View {
        HStack(spacing: 8) {
        Button { desk.enter(e.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 11, weight: .medium))
                Text(all.isEmpty ? "Reply in thread" : all.count == 1 ? "1 update" : "\(all.count) updates").font(Look.labelStrong)
                if let l = all.last { (Text("last at ") + Text(Date(timeIntervalSince1970: l.at), style: .time)).font(Look.caption).foregroundStyle(Look.muted) }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Look.muted)
            }.foregroundStyle(Look.news).padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Open its thread").accessibilityLabel("Open the thread: \(title)")
        if e.job == nil { more }
        }
    }
    /// For a thread without a status: that has it in its own menu.
    @ViewBuilder private var more: some View {
        if !desk.thread.alike(e.id).isEmpty {
            Menu { merges } label: { Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.muted).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Merge this thread with another of this chat").accessibilityLabel("Merge")
        }
    }
    private func latest(_ all: [DeskThread.Entry]) -> String? {
        for x in all.reversed() {
            switch x.what {
            case .waits(let c), .finished(let c): return c.summary == "making" ? "Reading what it said…" : (c.points + [c.ask]).filter { !$0.isEmpty }.joined(separator: " ")
            case .hailback(let t), .note(let t): return t
            case .me(let t, _): switch x.sent { case .failed(let why), .unsure(let why, _): return "You: \(t)\n\(why)"; default: return "You: " + t }
            default: continue
            }
        }
        return nil
    }
    @ViewBuilder private var message: some View {
        switch e.what {
        case .me(let t, let to):
            VStack(alignment: .leading, spacing: 5) {
                DeskBubble(text: t, at: e.at, to: e.sent == .gone && !inside && e.route.isEmpty ? to : "")
                switch e.sent {
                case .going: Text(e.route.isEmpty ? "Sending…" : e.route).font(Look.caption).foregroundStyle(Look.muted)
                case .gone: if !e.route.isEmpty { Label(e.route, systemImage: "arrow.turn.down.right").font(Look.caption).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
                case .unsure(let why, let again): unsure(why, again)
                case .failed(let why): Text(why).font(Look.label).foregroundStyle(Look.bad)
                }
            }
        case .hailback(let t): VStack(alignment: .leading, spacing: 6) { DeskWho(name: "Hailback", at: e.at); prose(t) }
        case .note(let t):
            Label { Text(t).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
                .font(Look.label).lineSpacing(3).foregroundStyle(Look.muted).textSelection(.enabled)
        case .confirm(let q):
            if e.over.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(q).font(Look.strong).lineSpacing(Look.leading).foregroundStyle(Look.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Yes") { desk.goAhead(true) }.buttonStyle(DeskButton(main: true))
                        Button("No") { desk.goAhead(false) }.buttonStyle(DeskButton())
                    }.disabled(!desk.ready)
                }.frame(maxWidth: .infinity, alignment: .leading).deskLifted(Look.needsDot)
            } else { VStack(alignment: .leading, spacing: 6) { prose(q); closed } }
        case .doing(let t):
            VStack(alignment: .leading, spacing: 10) {
                prose(t)
                if e.over.isEmpty { Button("Cancel") { desk.halt() }.buttonStyle(DeskButton()) } else { Text(e.over).font(Look.label).foregroundStyle(Look.muted) }
            }
        case .waits(let c): if e.waiting { chat(c).deskLifted(c.kind == "stuck" ? Look.quiet : Look.needsDot) } else { chat(c) }
        case .finished(let c): chat(c)
        }
    }
    /// No answer came. Trying again can't do it twice; when it can't be tried, you look first.
    private func unsure(_ why: String, _ again: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(why).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "questionmark.circle") }.font(Look.label).foregroundStyle(Look.needs)
            HStack(spacing: 8) {
                if again { Button("Try Again") { desk.tryAgain(e.id) }.buttonStyle(DeskButton(main: true)).disabled(desk.busy).help("It can't be done twice: Hailback first checks whether it arrived") }
                if desk.canReach(e.id) != nil { Button("Open Chat") { desk.look(e.id) } }
                if !again, desk.isWords(e.id) { Button("Put Words Back") { desk.putBack(e.id) }.disabled(!desk.draft.isEmpty).help("Back in the box, to send as a new message") }
                Button("Dismiss") { desk.forget(e.id) }.help("Stop checking")
            }.buttonStyle(DeskButton())
        }
    }
    private func prose(_ t: String) -> some View {
        Text(DeskText.marks(t)).font(Look.read).lineSpacing(Look.leading).foregroundStyle(Look.prose).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    private var closed: some View { Label(e.over, systemImage: "checkmark").font(Look.label).foregroundStyle(Look.muted).lineLimit(2) }

    private func chat(_ c: DeskCard) -> some View {
        VStack(alignment: .leading, spacing: big == nil ? 10 : 18) {
            if big != nil {
                HStack(spacing: 8) {
                    Text(c.title).font(Look.labelStrong).foregroundStyle(Look.prose).lineLimit(1)
                    if let t = tag(c) { Tag(text: t.0, color: t.1) }
                    Spacer(minLength: 8)
                    if c.since > 0 { WaitTime(since: Date(timeIntervalSince1970: c.since)) }
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            } else { DeskWho(name: c.title, at: e.at, tag: tag(c)) }
            if c.kind == "approval" { request(c) } else { DeskSays(c: c, big: big) }
            if !live { EmptyView() } else if e.waiting { buttons(c) } else if !e.over.isEmpty { closed }
            if live { links(c) }
            switch desk.whole[e.id] {
            case nil: EmptyView()
            case .loading: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Getting the whole answer…").font(Look.label).foregroundStyle(Look.muted) }
            case .failed(let why):
                VStack(alignment: .leading, spacing: 8) {
                    Label { Text("I couldn't get this answer. \(why)").fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle") }.font(Look.label).foregroundStyle(Look.bad)
                    HStack(spacing: 8) { Button("Try Again") { desk.showWhole(e, again: true) }; Button("Open Chat") { desk.openChat(c) } }.buttonStyle(DeskButton())
                }
            case .text(let w):
                Text("The chat's own words, all of this answer").font(Look.caption).foregroundStyle(Look.muted)
                ScrollView { Text(DeskText.marks(w)).font(Look.label).lineSpacing(4).foregroundStyle(Look.prose).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .frame(height: 220).deskBox()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    /// What it wants, in the state's colour; nothing once it's answered.
    private func tag(_ c: DeskCard) -> (String, Color)? {
        if case .finished = e.what { return c.silent == true ? ("Stopped", Look.muted) : ("Answered", Look.news) }
        guard e.waiting else { return nil }
        switch c.kind {
        case "approval": return (c.request?.choices.isEmpty == false ? "Your choice" : "Permission", Look.needs)
        case "stuck": return ("May be stuck", Look.muted)
        case "result": return ("For you", Look.needs)
        default: return ("Question", Look.needs)
        }
    }
    @ViewBuilder private func request(_ c: DeskCard) -> some View {
        if let r = c.request {
            if r.choices.isEmpty {
                if e.waiting { Text("Allow this?").font(Look.read).foregroundStyle(Look.prose) }
                DeskCode(text: r.text)
                if let n = r.note, !n.isEmpty { Text(n).font(Look.label).foregroundStyle(Look.needs) }
            } else { Text(r.text).font(big.map { .system(size: $0, weight: .semibold) } ?? (e.waiting ? Look.strong : Look.read)).lineSpacing(Look.leading).foregroundStyle(e.waiting ? Look.ink : Look.prose).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
        if c.request?.whole != true, e.waiting { Text("I can't be sure this is all of it, so answer it in the chat.").font(Look.label).foregroundStyle(Look.muted) }
    }
    @ViewBuilder private func buttons(_ c: DeskCard) -> some View {
        let r = c.request
        if let r, r.whole, !r.choices.isEmpty {
            VStack(spacing: 6) {
                ForEach(Array(r.choices.enumerated()), id: \.offset) { i, o in
                    Button { desk.pick(e, i) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Keycap("\(i + 1)")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(o.label).font(.system(size: 14, weight: .medium)).foregroundStyle(Look.ink)
                                if let a = o.about, !a.isEmpty { Text(a).font(Look.label).foregroundStyle(Look.muted) }
                            }
                        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9).deskBox().contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.disabled(!desk.ready)
            if big != nil { later }
        } else if big != nil || c.kind == "approval" || c.kind == "stuck" || !c.yes.isEmpty {
            HStack(spacing: 8) {
                if c.kind == "approval", let r, r.whole {
                    Button("Yes") { desk.permit(e, true) }.buttonStyle(DeskButton(main: true, big: big != nil)).accessibilityLabel("Yes, allow this in \(c.title)")
                    Button("No") { desk.permit(e, false) }.accessibilityLabel("No, don't allow this in \(c.title)")
                }
                if !c.yes.isEmpty || (big != nil && c.plain) {
                    Button("Yes") { desk.agree(e) }.buttonStyle(DeskButton(main: true, big: big != nil)).help("Sends: \(c.reply(true))")
                    if big != nil { Button("No") { desk.decline(e) }.help("Sends: \(c.reply(false))") }
                }
                if big != nil, c.kind == "question", c.yes.isEmpty, !c.plain { Button("Answer") { desk.reply(e) }.buttonStyle(DeskButton(main: true, big: true)).help("Your next words go to this chat") }
                if c.kind == "stuck" { Button("Stop It") { desk.stop(e) } }
                if c.kind == "approval", r?.whole != true { Button("Open Chat") { desk.openChat(c) }.buttonStyle(DeskButton(main: true, big: big != nil)) }
                if big != nil { later }
            }.buttonStyle(DeskButton(big: big != nil)).disabled(!desk.ready)
        }
    }
    private var later: some View { Button("Later") { desk.putOff(e) }.buttonStyle(DeskButton(big: true)).disabled(!desk.ready).help("Puts it aside. It comes back when you ask, or open the Desk again") }
    private func links(_ c: DeskCard) -> some View {
        HStack(spacing: 16) {
            if big == nil ? c.kind != "approval" || (e.waiting && c.request?.whole == true) : c.kind != "approval" && (c.plain || !c.yes.isEmpty || c.kind != "question") { link("Reply", "arrowshape.turn.up.left") { desk.reply(e) }.help("Your next words go to this chat") }
            if c.kind != "approval", c.kind != "stuck", c.silent != true { link(desk.whole[e.id] == nil ? "Show all it said" : "Hide", "text.alignleft") { desk.showWhole(e) } }
            link("Open chat", "arrow.up.right") { desk.openChat(c) }
            if !inside, big == nil, e.root == nil, e.job == nil, desk.thread.thread(e.id).isEmpty { more }
        }.padding(.top, 2)
    }
    private func link(_ t: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack(spacing: 5) { Image(systemName: icon).font(.system(size: 10.5, weight: .medium)); Text(t) }.font(Look.label).foregroundStyle(Look.muted).frame(minHeight: 24).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

/// What a chat has to say, and that it isn't a summary when it isn't one.
private struct DeskSays: View {
    let c: DeskCard
    var big: Double? = nil
    private var words: Font { big.map { .system(size: $0 > 20 ? 17 : 15) } ?? Look.read }
    private var question: Font { big.map { .system(size: $0, weight: .semibold) } ?? Look.strong }
    /// A summary's points, one a line; anything else as it was written.
    @ViewBuilder private var said: some View {
        let points = c.points
        if points.count > 1 {
            VStack(alignment: .leading, spacing: big == nil ? 4 : 8) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").font(words).foregroundStyle(Look.muted).accessibilityHidden(true)
                        Text(DeskText.marks(p)).font(words).foregroundStyle(Look.prose)
                    }
                }
            }
        } else { Text(DeskText.marks(c.say)).font(words).foregroundStyle(Look.prose) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: big == nil ? 8 : 16) {
            if c.summary == "making" {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading what it said…").font(Look.label).foregroundStyle(Look.muted) }
                    .frame(minHeight: 40)  // two lines, as the summary mostly is: the button below stays under your pointer
            } else {
                if !c.say.isEmpty { said }
                if !c.yes.isEmpty { Text("“\(c.yes)”").font(question).foregroundStyle(Look.ink) }  // its own words: a yes answers exactly these
                else if !c.ask.isEmpty { (c.plain ? Text(verbatim: c.ask) : Text(DeskText.marks(c.ask))).font(question).foregroundStyle(Look.ink) }
                if c.summary == "ready", c.say.isEmpty, c.ask.isEmpty, c.yes.isEmpty { Text("There is no summary of this one. Open the chat to read it.").font(Look.label).foregroundStyle(Look.muted) }
                else if c.summary == "ready", big == nil { Label("Hailback's summary of its answer", systemImage: "sparkles").font(Look.caption).foregroundStyle(Look.muted) }
                else if c.summary == "none", c.reply?.isEmpty == false { Text("From the chat's own words").font(Look.caption).foregroundStyle(Look.muted) }
                if c.summary == "failed" { Text("I couldn't sum it up. This is the end of what it said.").font(Look.label).foregroundStyle(Look.muted) }
            }
        }.lineSpacing(Look.leading).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Sunk into what it's on: a command, a choice, a long answer.
    func deskBox() -> some View {
        background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.page))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Look.edge))
    }
    /// Raised off the page, with the state's colour down its left side: it waits for you.
    func deskLifted(_ colour: Color) -> some View {
        padding(14).background(Look.lifted).overlay(alignment: .leading) { Rectangle().fill(colour).frame(width: 2) }
            .clipShape(RoundedRectangle(cornerRadius: Look.box, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.edge))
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
/// Tells how far from the end you are, only when you scroll yourself: growing content says nothing about where you're reading.
private struct DeskScrolled: NSViewRepresentable {
    let far: (Double) -> Void
    final class Spy: NSView {
        var far: (Double) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); NotificationCenter.default.removeObserver(self)
            guard window != nil, let s = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: s)
        }
        @objc func scrolled() {
            guard let s = enclosingScrollView, let d = s.documentView else { return }
            far(d.isFlipped ? d.bounds.maxY - s.documentVisibleRect.maxY : s.documentVisibleRect.minY - d.bounds.minY)
        }
    }
    func makeNSView(context: Context) -> Spy { let v = Spy(); v.far = far; return v }
    func updateNSView(_ v: Spy, context: Context) { v.far = far }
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
