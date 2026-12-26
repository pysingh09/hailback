import AppKit
import MetalKit
import SwiftUI

/// The Desk: one window for all your chats. It brings you one card at a time, and your answer goes to that chat.
/// Asks the server only while its window is open; closed, no summaries are made.
@MainActor
final class Desk: ObservableObject {
    static let shared = Desk()
    enum Target: Equatable { case card, chat(String), anyone }
    struct Said: Equatable { let me: String, it: String }

    @Published private(set) var queue = DeskQueue()
    @Published private(set) var loaded = false
    @Published private(set) var trouble = ""      // the server doesn't answer, or is too old
    @Published private(set) var said: Said?       // the last exchange
    @Published private(set) var problem = ""      // why the last answer didn't go
    @Published private(set) var busy = false
    @Published private(set) var asking: (question: String, decision: [String: Any])?  // what a typed command would do
    @Published private(set) var whole: (key: String, text: String)?  // everything the chat said, when you asked for it
    @Published var target = Target.card
    @Published private(set) var avatar = AvatarState()
    @Published private var drafts: [String: String] = [:]  // per card: words typed for one chat never move to another
    weak var window: NSWindow?
    private weak var store: Store?
    private var watching: [NSObjectProtocol] = []
    private var mind = AvatarMind(), timer: Timer?, asked = 0.0, flagAt = 0.0, loading = false

    var now: Double { Date().timeIntervalSince1970 }
    var ready: Bool { !busy && queue.ready(now) }
    var visible: Bool { window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }
    /// You're looking at it: chats need no notification, and the chat selected in the main window isn't being read.
    static var inFront: Bool { NSApp.isActive && shared.window?.isKeyWindow == true && shared.visible }

    /// macOS keeps a closed window for the next time, so its own notifications say when it opens and closes.
    func open(_ s: Store, _ w: NSWindow) {
        store = s
        VoiceControl.shared.desk = .init(front: { Desk.inFront }, card: { [weak self] in self?.spokenCard }, own: { [weak self] in self?.own($0) },
                                         done: { [weak self] in self?.spoken($0, $1, $2) }, later: { [weak self] in self?.later() })
        if window !== w {
            window = w; watching.forEach(NotificationCenter.default.removeObserver)
            func on(_ n: Notification.Name, _ f: @escaping @MainActor (Desk) -> Void) -> NSObjectProtocol {
                NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { f(self) } } }
            }
            watching = [on(NSWindow.willCloseNotification) { $0.pause() }, on(NSWindow.didBecomeKeyNotification) { $0.start() },
                        on(NSWindow.didChangeOcclusionStateNotification) { if $0.visible { $0.start() } }]
        }
        start()
    }
    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick()
    }
    func pause() { VoiceControl.shared.leaveDesk(); timer?.invalidate(); timer = nil; AvatarPanel.shared.elsewhere = false }

    /// Every second: the avatar. The cards every 2 s, or every 10 s while something covers the window, so they're ready when you look.
    private func tick() {
        guard timer != nil else { return }  // closed meanwhile
        AvatarPanel.shared.elsewhere = visible  // one avatar, never two
        if visible, now - flagAt > 300 { flagAt = now; AvatarPanel.touchFlag() }
        if visible { Task { if let c = try? await HailbackAPI.shared.avatarChats() { let s = mind.update(c, now: now); if s != avatar { avatar = s } } } }
        if now - asked >= (visible ? 2 : 10) { load() }
    }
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
        if queue.key != was { target = .card; whole = nil; problem = ""; if let i = queue.item { DeskUse.note("shown", i) } }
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
        if target != .card { return (target, t) }
        if DeskQueue.passesOn(t) { return (.anyone, t) }
        switch queue.item {
        case .card(let c)?: return (.chat(c.sid), t)
        case .finished(let f)?: return (f.count == 1 ? .chat(f[0].sid) : .anyone, t)
        case nil: return (.anyone, t)
        }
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
            said = Said(me: me, it: done); drafts[from] = nil; target = .card; asking = nil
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
        let from = slot
        Task {
            let d = try? await HailbackAPI.shared.post("api/voice/decide", ["heard": text])
            busy = false
            guard let d else { problem = "Hailback's server didn't answer. Nothing was done."; return }
            let say = d["say"] as? String ?? "", confirm = d["confirm"] as? String ?? ""
            if d["post"] is [String: Any] {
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
        run(draft, "Done.", card: nil) { await Self.post(path, body) }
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
    var body: some View { Button("Desk") { NotificationCenter.default.post(name: .openDesk, object: nil) }.keyboardShortcut("d").disabled(!on) }
}

extension Notification.Name { static let openDesk = Notification.Name("hailback.openDesk") }

// MARK: - the window

struct DeskView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desk.shared
    @ObservedObject private var voice = VoiceControl.shared
    @ObservedObject private var speaker = Speaker.shared
    @AppStorage(Prefs.voiceControl) private var voiceOn = false
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var typing: Bool
    @AppStorage(Prefs.desk) private var on = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            DeskAvatar(state: face).frame(width: 150, height: 150).padding(.top, 4).accessibilityHidden(true)
            exchange
            ScrollView { front.frame(maxWidth: 540).padding(.horizontal, 28).padding(.vertical, 14).frame(maxWidth: .infinity) }
                .scrollBounceBehavior(.basedOnSize)
            bar
        }
        .frame(minWidth: 480, minHeight: 520)
        .background(Look.surface, ignoresSafeAreaEdges: [])
        .background(DeskWindow { if on { desk.open(store, $0) } else { dismiss() } })  // macOS may bring the window back at launch
        .onChange(of: on) { _, now in if !now { dismiss() } }
        .background(WindowLook())
        .environment(\.openURL, OpenURLAction { DeskText.web($0) ? .systemAction : .discarded })
        .onDisappear { desk.pause() }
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
            if let r = desk.queue.card?.request, r.choices.isEmpty {  // what you're agreeing to stays in view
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
                    if let c = desk.queue.card { Button("This card: \(c.title)") { desk.target = .chat(c.sid) } }
                    Button("Hailback decides") { desk.target = .anyone }
                    Divider()
                    ForEach(desk.chats, id: \.sid) { c in Button(c.title) { desk.target = .chat(c.sid) } }
                } label: { Text("To: \(desk.name(to))").font(.system(size: 12, weight: .medium)).lineLimit(1) }
                    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 170, alignment: .leading)
                    .help("Where your words go. Start with a chat's name and a colon to send it there: docs: fix the header")
                TextField("Type your answer, or ask for anything", text: $desk.draft, axis: .vertical).lineLimit(1...5)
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
            Text(coming).font(.system(size: 11.5)).foregroundStyle(Look.muted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                .help(desk.queue.news.working.map(\.title).joined(separator: ", "))
        }.padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 6)
    }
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

/// Tells the Desk which window it is in.
private struct DeskWindow: NSViewRepresentable {
    let found: (NSWindow) -> Void
    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let w = window { DispatchQueue.main.async { self.found?(w) } } }
    }
    func makeNSView(context: Context) -> Probe { let p = Probe(); p.found = found; return p }
    func updateNSView(_ v: Probe, context: Context) {}
}

/// The avatar in the window: the same being as the floating one, which goes away meanwhile.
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
