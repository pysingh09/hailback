import AppKit
import Foundation
import UserNotifications

/// The chat list, refreshed every 2 s from the server, plus a notification when a chat starts needing you.
@MainActor
final class Store: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var selected: String? { didSet { if selected != nil { deskOpen = false } } }
    @Published var deskOpen = false     // the Desk's tab is the open one; no chat is, then
    func openDesk() { guard UserDefaults.standard.bool(forKey: Prefs.desk) else { return }; if let s = selected { before = s }; selected = nil; deskOpen = true }
    private var before: String?         // the chat you came from
    /// From the Desk to where you were.
    func leaveDesk() {
        deskOpen = false
        selected = before.flatMap { b in sessions.contains { $0.id == b } ? b : nil } ?? tabs.first?.id
    }
    @Published var error: String?
    @Published var status = ""
    @Published var showSearch = false   // search across chats (⌘F)
    @Published var starting: String?  // folder of a New chat that isn't listed yet
    /// chat -> since when it has been waiting for you (asked, or finished and you haven't opened it). Kept across
    /// launches, so a finished chat you haven't seen stays marked.
    @Published var waitingSince: [String: Date] = (UserDefaults.standard.dictionary(forKey: "waitingSince") as? [String: Double] ?? [:])
        .mapValues { Date(timeIntervalSince1970: $0) } {
        didSet { if waitingSince != oldValue { UserDefaults.standard.set(waitingSince.mapValues(\.timeIntervalSince1970), forKey: "waitingSince") } }
    }

    /// Finished while you were elsewhere and you haven't opened it since (blue "new" in the tabs and list).
    func finishedUnseen(_ s: Session) -> Bool { !s.needsYou && !s.working && waitingSince[s.id] != nil }
    @Published var today = WaitStats.load()
    /// The tabs' order: yours (drag to move), not by status or activity. New chats go at the end. Kept across launches.
    @Published var tabOrder: [String] = UserDefaults.standard.stringArray(forKey: "tabOrder") ?? [] {
        didSet { if tabOrder != oldValue { UserDefaults.standard.set(tabOrder, forKey: "tabOrder") } }
    }
    @Published var agents: [NewChatAgent] = [NewChatAgent(id: "claude-code", name: "Claude Code"), NewChatAgent(id: "shell", name: "Shell")]
    private var categories: [String: UNNotificationCategory] = [:]
    let terminal = TermController()
    let screen = ScreenController()
    private var lastState: [String: String] = [:]
    private var first = true
    private var timer: Timer?
    private var lastListOptions = Store.listOptions()

    private static func listOptions() -> [String] {
        let d = UserDefaults.standard
        return [d.string(forKey: Prefs.sortOrder) ?? "", String(d.bool(forKey: Prefs.showIdle)), String(d.bool(forKey: Prefs.dockBadge)),
                String(d.bool(forKey: Prefs.showPlainTabs))]
    }

    init() {
        terminal.onStatus = { [weak self] s in self?.status = s }
        screen.onStatus = { [weak self] s in self?.status = s }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, err in
            Self.log("notifications allowed=\(ok) error=\(err.map { String(describing: $0) } ?? "none")")
        }
        Self.syncVoiceFlag()
        Task { AvatarBar.shared.attach(self); AvatarPanel.shared.sync() }
        refresh()
        startTimer()
        Task { await loadAgents() }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if abs((self.timer?.timeInterval ?? 0) - self.pollEvery) > 0.01 { self.startTimer() }
                // List options (idle, sort) apply at once. Only when one of them changed: this notification fires for
                // every defaults write (the menu bar item writes its own setting on each update), and redrawing on
                // each one looped forever at 100% CPU.
                Self.syncVoiceFlag()
                AvatarPanel.shared.sync()
                let opts = Self.listOptions()
                if opts != self.lastListOptions { self.lastListOptions = opts; self.objectWillChange.send(); self.refresh() }
            }
        }
    }

    /// Seconds between looks at the list: your setting, or half a second while a reply that will be read aloud is on
    /// its way, so it's heard soon after it's written (the server answers from memory unless a chat changed).
    private var pollEvery: Double {
        let d = UserDefaults.standard
        let listening = (d.bool(forKey: Prefs.autoRead) || d.bool(forKey: Prefs.voiceControl)) && !Prefs.inQuietHours()
        return listening && sessions.contains { $0.working && $0.isClaude } ? 0.5 : max(1, d.double(forKey: Prefs.refreshSec))
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: pollEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func ordered(_ l: [Session]) -> [Session] {
        UserDefaults.standard.string(forKey: Prefs.sortOrder) == "name"
            ? l.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } : l
    }
    var needsYou: [Session] { ordered(sessions.filter { $0.needsYou && $0.archived != true }) }
    var working: [Session] { ordered(sessions.filter { $0.working && $0.archived != true }) }
    /// Finished while you were elsewhere and not opened yet: always shown, even with idle chats hidden.
    var unread: [Session] { ordered(sessions.filter { !$0.needsYou && !$0.working && $0.archived != true && finishedUnseen($0) }) }
    var idle: [Session] {
        UserDefaults.standard.bool(forKey: Prefs.showIdle)
            ? ordered(sessions.filter { !$0.needsYou && !$0.working && $0.archived != true && !finishedUnseen($0) }) : []
    }

    /// Chats waiting on you, in the order to deal with them: approvals, then questions, then finished-unread;
    /// longest wait first within each.
    var waitingQueue: [Session] {
        func since(_ s: Session) -> Date { waitingSince[s.id] ?? .distantFuture }
        let approvals = needsYou.filter { $0.state == "approval" }.sorted { since($0) < since($1) }
        let questions = needsYou.filter { $0.state != "approval" }.sorted { since($0) < since($1) }
        return approvals + questions + unread.sorted { since($0) < since($1) }
    }

    /// The chat ⌘J goes to next (shown in the Next bar): after the open one in the queue, else the first.
    var nextUp: Session? {
        let q = waitingQueue
        guard !q.isEmpty else { return nil }
        let n = selected.flatMap { cur in q.firstIndex { $0.id == cur } }.map { q[($0 + 1) % q.count] } ?? q[0]
        return n.id == selected ? nil : n
    }

    /// ⌘J (and ⌥Space): the next chat waiting on you; pressing again moves on through the queue.
    func nextWaiting() {
        if let n = nextUp { selected = n.id }
        else { status = waitingQueue.isEmpty ? "Nothing is waiting on you" : "This is the only chat waiting on you" }
    }

    /// ⇧⌘] / ⇧⌘[: the next or previous tab, wrapping around; the Desk's is the first.
    func selectTab(_ step: Int) {
        let t = tabs
        guard !t.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: Prefs.desk), selected == (step > 0 ? t.last : t.first)?.id { openDesk(); return }
        let i = t.firstIndex { $0.id == selected } ?? (step > 0 ? -1 : 0)
        selected = t[((i + step) % t.count + t.count) % t.count].id
    }

    /// The chats shown as tabs (the same ones as the list), in your order.
    var tabs: [Session] {
        let shown = Dictionary((needsYou + unread + working + idle).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return tabOrder.compactMap { shown[$0] }
    }

    /// Moves a tab next to another one (drag and drop): before it when moving left, after it when moving right.
    func moveTab(_ id: String, to target: String) {
        guard id != target, let from = tabOrder.firstIndex(of: id), let to = tabOrder.firstIndex(of: target) else { return }
        var o = tabOrder
        o.remove(at: from)
        o.insert(id, at: to)
        tabOrder = o
    }

    /// Keeps the tab order in step with the chat list: a chat that got a new id (Claude Code finished starting, same
    /// terminal) keeps its place, ended chats drop out, new ones go at the end (oldest first).
    private func syncTabOrder(old: [Session], new list: [Session]) {
        let ids = Set(list.map(\.id))
        let oldTTY = Dictionary(old.compactMap { s in s.tty.map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        var byTTY: [String: String] = [:]
        for s in list { if let t = s.tty, !t.isEmpty { byTTY[t] = s.id } }
        var o: [String] = []
        for id in tabOrder {
            if ids.contains(id) { o.append(id) }
            else if let t = oldTTY[id], let now = byTTY[t], !tabOrder.contains(now), !o.contains(now) { o.append(now) }
        }
        let fresh = list.filter { !o.contains($0.id) }.sorted { ($0.last_activity ?? 0) < ($1.last_activity ?? 0) }
        o += fresh.map(\.id)
        if o != tabOrder { tabOrder = o }
    }

    /// The open chat has a terminal to type into.
    var canDictate: Bool { selected.flatMap { id in sessions.first { $0.id == id } }?.hasTerminal == true }

    /// The one switch for reading replies aloud (the avatar's speaker button, ⇧⌘L): on reads every chat's replies; off also
    /// stops whatever is playing.
    static func setAutoRead(_ on: Bool) {
        let d = UserDefaults.standard
        d.set(on, forKey: Prefs.autoRead)
        if on { d.set("all", forKey: Prefs.autoReadWhich) } else { Speaker.shared.stop() }
        syncVoiceFlag()
    }

    /// While replies are read aloud, ~/.config/hailback/voice-summary-on tells the Claude Code hook
    /// (tools/voice_hook.py) to ask Claude for a `Voice:` line at the end of each reply; off, the file goes.
    static func syncVoiceFlag() {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback/voice-summary-on")
        let on = UserDefaults.standard.bool(forKey: Prefs.autoRead)
        let there = FileManager.default.fileExists(atPath: f.path)
        if on && !there {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: f.path, contents: Data("Hailback: read replies aloud\n".utf8))
        } else if !on && there {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Claude finished a turn: read its reply (or the opening and any question) aloud, per Settings → Voice.
    func readAnswer(_ s: Session) { autoRead(s) }
    private func autoRead(_ s: Session) {
        let d = UserDefaults.standard
        let awaited = VoiceControl.shared.finished(s)
        if Desk.inFront { return }  // the Desk reads its card
        let toMe = (s.main == true || awaited) && d.bool(forKey: Prefs.voiceControl)  // you talk to it, so it answers aloud
        guard d.bool(forKey: Prefs.autoRead) || toMe, s.isClaude, !Prefs.inQuietHours(), !Dictation.busy || (toMe && VoiceControl.shared.phase != .idle) else { return }
        let all = d.string(forKey: Prefs.autoReadWhich) == "all"
        guard all || toMe || s.id == selected else { return }
        let full = !toMe && d.string(forKey: Prefs.autoReadLength) == "full"
        Task {
            guard let t = try? await HailbackAPI.shared.lastReply(s.id), !t.isEmpty else { return }
            // Claude's own line for listening (asked for by the hook) wins; else the opening and any question
            let spoken = full ? Speaker.withoutVoiceLine(t) : (Speaker.voiceLine(t) ?? Speaker.brief(t))
            if toMe { await VoiceControl.shared.wake(); guard VoiceControl.shared.mainSaid(spoken, from: s.id) else { return } }
            else if Dictation.busy { return }  // the microphone opened meanwhile
            Desk.shared.heardElsewhere(s.id)
            Speaker.shared.enqueue(spoken, id: s.id)
        }
    }

    /// Reads the open chat's latest Claude reply aloud, or stops reading (⌘L).
    func listen() {
        let sp = Speaker.shared
        if sp.speakingID != nil { sp.stop(); return }
        guard let sid = selected, sessions.first(where: { $0.id == sid })?.isClaude == true else { NSSound.beep(); return }
        Task {
            if let t = try? await HailbackAPI.shared.lastReply(sid), !t.isEmpty { sp.speak(Speaker.withoutVoiceLine(t), id: sid) } else { NSSound.beep() }
        }
    }

    func refresh() {
        Task {
            do {
                // chats without a live terminal (plain Terminal tabs, Claude desktop) only if you asked for them;
                // one that's still starting (New Chat, no terminal yet) always shows
                let all = try await HailbackAPI.shared.sessions()
                let showPlain = UserDefaults.standard.bool(forKey: Prefs.showPlainTabs)
                let list = all.filter { showPlain || $0.hasTerminal || $0.starting == true }
                let selTTY = sessions.first { $0.id == selected }?.tty
                if let sel = selected, !list.contains(where: { $0.id == sel }), let tty = selTTY,
                   let same = list.first(where: { $0.tty == tty }) {
                    selected = same.id  // Claude Code finished starting and got its real id: same chat, same tab
                }
                let sorted = list.sorted { ($0.pinned == true ? 1 : 0, $0.last_activity ?? 0) > ($1.pinned == true ? 1 : 0, $1.last_activity ?? 0) }
                if sorted != sessions { syncTabOrder(old: sessions, new: sorted); sessions = sorted }
            VoiceControl.shared.look()  // no redraw when nothing changed
                if error != nil { error = nil }
                trackWaiting()
                if first && selected == nil && starting == nil && !deskOpen {  // just opened: show the chat at the top of the list
                    selected = (needsYou + working + idle).first?.id
                }
                notifyNew()
                if abs((timer?.timeInterval ?? 0) - pollEvery) > 0.01 { startTimer() }
                // the open chat got a new id (Claude Code finished starting): follow it
                if let sel = selected, !sessions.contains(where: { $0.id == sel }) {
                    if let r = try? await HailbackAPI.shared.resolve(sel), sessions.contains(where: { $0.id == r }) { selected = r }
                }
                let badge = needsYou.isEmpty || !UserDefaults.standard.bool(forKey: Prefs.dockBadge) ? nil : String(needsYou.count)
                if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
            } catch {
                self.error = "Can't reach Hailback at \(HailbackAPI.shared.base.absoluteString). Is it running?"
            }
        }
    }

    /// Notifies when a chat starts needing you, or finishes (working -> idle), per your settings. Each kind has its
    /// own sound; quiet hours silence both. Nothing while you're looking at the app, or for the first list.
    private func notifyNew() {
        let now = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state ?? "") })
        defer { lastState = now; first = false }
        guard !first else { return }
        let d = UserDefaults.standard
        var bounce = false
        defer {  // one bounce of the Dock icon (like Slack), only while you're in another app
            if bounce && d.bool(forKey: Prefs.dockBounce) && !NSApp.isActive && !Prefs.inQuietHours() && !HailbackAPI.shared.phoneOpen {
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
        for s in sessions where s.archived != true {
            let before = lastState[s.id]
            let needs = s.needsYou && !(before == "approval" || before == "needs_you")
            let done = before == "working" && !s.working && !s.needsYou
            if needs { bounce = true }
            if before == "working" && !s.working && s.state != "approval" { autoRead(s) }
            if before == "working" && s.state == "approval", VoiceControl.shared.awaits(s) {  // it goes on when you've answered
                let t = "A chat needs your approval."
                Task { await VoiceControl.shared.wake(); if VoiceControl.shared.mainSaid(t, from: s.id) { Speaker.shared.enqueue(t, id: "voice") } }
            }
            if needs && d.bool(forKey: Prefs.notifyNeeds) {
                post(s, body: s.state == "approval" ? "Needs your approval" + (s.pending_tool?.brief.map { ": \($0)" } ?? "") : "Needs you", sound: Prefs.soundFile(d.string(forKey: Prefs.needsSoundName) ?? "Glass"))
            } else if done && d.bool(forKey: Prefs.notifyDone) {
                // while replies are read aloud, the voice is the signal: no sound on top
                post(s, body: "Finished", sound: d.bool(forKey: Prefs.autoRead) ? "" : Prefs.soundFile(d.string(forKey: Prefs.doneSoundName) ?? "Hero"))
            }
        }
    }

    /// A line in ~/Library/Logs/Hailback.log (notification and startup problems are otherwise invisible).
    nonisolated static func log(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Hailback.log")
        let text = ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func post(_ s: Session, body: String, sound: String) {
        // WhatsApp rules: nothing for the chat you're looking at, nothing while you're using the phone app
        if Desk.inFront { return }  // its card says it
        if lookingAtApp && (selected == s.id || !UserDefaults.standard.bool(forKey: Prefs.notifyFront)) { return }
        if HailbackAPI.shared.phoneOpen { Self.log("notify skipped (phone app open): \(s.state) \(s.id.prefix(8))"); return }
        let quiet = Prefs.inQuietHours()
        let c = UNMutableNotificationContent()
        c.title = s.title
        c.subtitle = s.folder
        c.body = body
        c.threadIdentifier = s.id  // Notification Center stacks one chat's together
        c.sound = quiet || sound.isEmpty ? nil : UNNotificationSound(named: UNNotificationSoundName(sound))
        c.interruptionLevel = quiet ? .passive : .active
        c.userInfo = ["sid": s.id, "tty": s.tty ?? "", "print": s.pending_print ?? ""]
        c.categoryIdentifier = category(for: s)
        // the body can hold a whole command, with secrets in it: never in the log
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: s.id + "-" + String(Int(Date().timeIntervalSince1970)), content: c, trigger: nil)) { err in
            Self.log("notify \(s.state) \(s.id.prefix(8)): \(err.map { String(describing: $0) } ?? "ok")")
        }
    }

    /// A chat waits for you from when it asks for you (or finishes its work) until you open it or it works again.
    private func trackWaiting() {
        let now = Date()
        for s in sessions where s.archived != true {
            let seen = lookingAtApp && selected == s.id
            let finished = lastState[s.id] == "working" && !s.working && !s.needsYou
            if let t = waitingSince[s.id] {
                if s.working || seen { endWait(s, since: t, now: now) }
            } else if (s.needsYou || (finished && !first)) && !seen {
                waitingSince[s.id] = now
            }
        }
        for sid in waitingSince.keys where !sessions.contains(where: { $0.id == sid }) { waitingSince[sid] = nil }
    }

    private func endWait(_ s: Session, since t: Date, now: Date) {
        waitingSince[s.id] = nil
        // only today's part: a mark kept overnight (or across a restart) doesn't count the whole night
        let secs = now.timeIntervalSince(max(t, Calendar.current.startOfDay(for: now)))
        guard secs >= 5 else { return }
        today.add(secs, title: s.title)
        today.save()
    }

    /// You can see Hailback: it's the front app, its window is on screen (not hidden or covered), and the Mac isn't locked.
    private var lookingAtApp: Bool {
        guard NSApp.isActive, !Desk.hasKeys, let w = NSApp.keyWindow ?? NSApp.mainWindow, w.occlusionState.contains(.visible) else { return false }
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (d?["CGSSessionScreenIsLocked"] as? Bool) != true
    }

    /// Buttons on the notification: the chat's options (permission, a question, a menu on screen), else a Reply box.
    private func category(for s: Session) -> String {
        var actions: [UNNotificationAction] = []
        if let pt = s.pending_tool, s.needsYou {
            if let m = pt.screen_menu, !m.options.isEmpty {
                actions = m.options.prefix(4).enumerated().map { UNNotificationAction(identifier: "choose:\($0)", title: $1) }
            } else if let q = pt.questions?.first, pt.questions?.count == 1, q.multi != true, !q.options.isEmpty {
                actions = q.options.prefix(4).enumerated().map { UNNotificationAction(identifier: "key:\($0 + 1)", title: $1.label) }
            } else if pt.name != nil {
                actions = [UNNotificationAction(identifier: "key:1", title: "Yes"),
                           UNNotificationAction(identifier: "key:3", title: "No", options: [.destructive])]
            }
        }
        if actions.isEmpty {
            actions = [UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                     textInputButtonTitle: "Send", textInputPlaceholder: "Message to \(s.title)")]
        }
        let id = "hb-" + s.id
        categories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [])
        categories = categories.filter { k, _ in sessions.contains { "hb-" + $0.id == k } }
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories.values))
        return id
    }

    /// Brings the app forward on the chat that needs you most (global shortcut).
    func jumpToNeedsYou() {
        if let s = waitingQueue.first { selected = s.id }
    }

    /// What New chat can start (GET /api/agents): Claude Code, Codex, ..., and a plain shell ("Shell").
    func loadAgents() async {
        guard let (data, _) = try? await URLSession.shared.data(from: HailbackAPI.shared.base.appendingPathComponent("api/agents")),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = j["agents"] as? [[String: Any]] else { return }
        let a = list.compactMap { d -> NewChatAgent? in
            guard let id = d["id"] as? String, let n = d["name"] as? String else { return nil }
            return NewChatAgent(id: id, name: id == "shell" ? "Shell" : n)
        }
        if !a.isEmpty { agents = a }
    }

    func newChat(agent: String? = nil) {
        let agent = agent ?? UserDefaults.standard.string(forKey: Prefs.defaultAgent) ?? "claude-code"
        let url: URL
        if let f = UserDefaults.standard.string(forKey: Prefs.defaultFolder), !f.isEmpty,
           FileManager.default.fileExists(atPath: f) {
            url = URL(fileURLWithPath: f)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Start chat here"
            panel.message = "Choose the folder for the new chat"
            guard panel.runModal() == .OK, let u = panel.url else { return }
            url = u
        }
        selected = nil
        starting = url.lastPathComponent
        Task {
            defer { starting = nil }
            let r = try? await HailbackAPI.shared.post("api/new", ["path": url.path, "agent": agent, "prompt": "", "terminal_tab": false])  // shown here, so no Terminal tab
            if (r?["ok"] as? Bool) != true { status = "Couldn't start the chat: \(r?["error"] as? String ?? "no answer from the server")"; return }
            for _ in 0..<120 {  // open it as soon as it's listed (Claude Code can take several seconds to start)
                try? await Task.sleep(nanoseconds: 500_000_000)
                if starting == nil || selected != nil { return }  // you picked another chat meanwhile
                refresh()
                if let tty = r?["tty"] as? String, let s = sessions.first(where: { $0.tty == tty }) { selected = s.id; return }
            }
            status = "The new chat started but hasn't shown up yet; it will appear in the list."
        }
    }

    /// A chat started by voice: shows it once it's listed, unless you open another one first.
    func openWhenListed(tty: String) {
        let was = selected
        Task {
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if selected != was { return }
                refresh()
                if let s = sessions.first(where: { $0.tty == tty }) { selected = s.id; return }
            }
        }
    }

    /// Uploads files you pick and types their paths into the open terminal (no Enter), like the web app's paperclip.
    func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task {
            var paths: [String] = []
            for u in urls {
                do { paths.append(try await HailbackAPI.shared.upload(u)) }
                catch { status = "Upload failed: \(error.localizedDescription)"; return }
            }
            let text = paths.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ") + " "
            status = terminal.type(text) ? "Attached \(paths.count) file\(paths.count == 1 ? "" : "s"): the path is in the chat, press Enter to send" : "Open a chat first"
        }
    }

    /// Renames a chat (POST /api/mark title); an empty name goes back to the tab's own title.
    func rename(_ sid: String) {
        let current = sessions.first { $0.id == sid }?.title ?? ""
        let alert = NSAlert()
        alert.messageText = "Rename chat"
        alert.informativeText = "Leave it empty to use the tab's own title again."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let r = try? await HailbackAPI.shared.post("api/mark", ["sid": sid, "title": name])
            if r == nil { status = "Couldn't rename: no answer from the server" }
            refresh()
        }
    }

    /// Asks before ending a chat: it stops the agent and closes its tab.
    func confirmEnd(_ sid: String) {
        if !UserDefaults.standard.bool(forKey: Prefs.confirmEnd) { end(sid); return }
        let name = sessions.first { $0.id == sid }?.title ?? "this chat"
        let a = NSAlert()
        a.messageText = "End \(name)?"
        a.informativeText = "This stops the agent and closes its Terminal tab. Anything it hasn't saved is lost."
        a.addButton(withTitle: "End Chat")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { end(sid) }
    }

    func end(_ sid: String) {
        Task {
            let r = try? await HailbackAPI.shared.post("api/end", ["sid": sid])
            status = (r?["detail"] as? String) ?? (r?["error"] as? String) ?? ""
            if selected == sid { selected = nil; terminal.close(); screen.close() }
            refresh()
        }
    }
}

/// Today's time chats spent waiting for you (kept per day in UserDefaults).
struct WaitStats: Codable {
    var day = WaitStats.dayKey()
    var total: Double = 0
    var count = 0
    var longest: Double = 0
    var longestTitle = ""

    static func dayKey(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    static func load() -> WaitStats {
        guard let d = UserDefaults.standard.data(forKey: "waitStats"), let w = try? JSONDecoder().decode(WaitStats.self, from: d),
              w.day == dayKey() else { return WaitStats() }
        return w
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "waitStats") }
    mutating func add(_ secs: Double, title: String) {
        if day != Self.dayKey() { self = WaitStats() }
        total += secs; count += 1
        if secs > longest { longest = secs; longestTitle = title }
    }
    static func short(_ secs: Double) -> String {
        let m = Int(secs / 60)
        return m < 60 ? "\(max(m, 1))m" : "\(m / 60)h \(m % 60)m"
    }
}

struct NewChatAgent: Identifiable, Hashable { let id: String; let name: String }
