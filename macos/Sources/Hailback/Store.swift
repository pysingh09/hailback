import AppKit
import Foundation
import UserNotifications

/// The chat list, refreshed every 2 s from the server, plus a notification when a chat starts needing you.
@MainActor
final class Store: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var selected: String?
    @Published var error: String?
    @Published var status = ""
    let terminal = TermController()
    let screen = ScreenController()
    private var lastState: [String: String] = [:]
    private var first = true
    private var timer: Timer?

    init() {
        terminal.onStatus = { [weak self] s in self?.status = s }
        screen.onStatus = { [weak self] s in self?.status = s }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, err in
            Self.log("notifications allowed=\(ok) error=\(err.map { String(describing: $0) } ?? "none")")
        }
        refresh()
        startTimer()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let want = max(1, UserDefaults.standard.double(forKey: Prefs.refreshSec))
                if abs((self.timer?.timeInterval ?? 0) - want) > 0.01 { self.startTimer() }
                self.objectWillChange.send()  // list options (idle, sort, strip) apply at once
            }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let every = max(1, UserDefaults.standard.double(forKey: Prefs.refreshSec))
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func ordered(_ l: [Session]) -> [Session] {
        UserDefaults.standard.string(forKey: Prefs.sortOrder) == "name"
            ? l.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } : l
    }
    var needsYou: [Session] { ordered(sessions.filter { $0.needsYou && $0.archived != true }) }
    var working: [Session] { ordered(sessions.filter { $0.working && $0.archived != true }) }
    var idle: [Session] {
        UserDefaults.standard.bool(forKey: Prefs.showIdle)
            ? ordered(sessions.filter { !$0.needsYou && !$0.working && $0.archived != true }) : []
    }

    func refresh() {
        Task {
            do {
                let list = try await HailbackAPI.shared.sessions()
                sessions = list.sorted { ($0.pinned == true ? 1 : 0, $0.last_activity ?? 0) > ($1.pinned == true ? 1 : 0, $1.last_activity ?? 0) }
                error = nil
                notifyNew()
                // the open chat got a new id (Claude Code finished starting): follow it
                if let sel = selected, !sessions.contains(where: { $0.id == sel }) {
                    if let r = try? await HailbackAPI.shared.resolve(sel), sessions.contains(where: { $0.id == r }) { selected = r }
                }
                NSApp.dockTile.badgeLabel = needsYou.isEmpty || !UserDefaults.standard.bool(forKey: Prefs.dockBadge) ? nil : String(needsYou.count)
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
        for s in sessions where s.archived != true {
            let before = lastState[s.id]
            let needs = s.needsYou && !(before == "approval" || before == "needs_you")
            let done = before == "working" && !s.working && !s.needsYou
            if needs && d.bool(forKey: Prefs.notifyNeeds) {
                post(s, body: s.state == "approval" ? "Needs your approval" : "Needs you", sound: Prefs.soundFile(d.string(forKey: Prefs.needsSoundName) ?? "Glass"))
            } else if done && d.bool(forKey: Prefs.notifyDone) {
                post(s, body: "Finished", sound: Prefs.soundFile(d.string(forKey: Prefs.doneSoundName) ?? "Hero"))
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
        if NSApp.isActive && (selected == s.id || !UserDefaults.standard.bool(forKey: Prefs.notifyFront)) { return }
        let quiet = Prefs.inQuietHours()
        let c = UNMutableNotificationContent()
        c.title = s.title
        c.subtitle = s.folder
        c.body = body
        c.sound = quiet ? nil : UNNotificationSound(named: UNNotificationSoundName(sound))
        c.interruptionLevel = quiet ? .passive : .active
        c.userInfo = ["sid": s.id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: s.id + "-" + String(Int(Date().timeIntervalSince1970)), content: c, trigger: nil)) { err in
            Self.log("notify \(body) for \(s.title): \(err.map { String(describing: $0) } ?? "ok")")
        }
    }

    /// Brings the app forward on the chat that needs you most (global shortcut).
    func jumpToNeedsYou() {
        if let s = needsYou.first { selected = s.id }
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
        Task {
            let r = try? await HailbackAPI.shared.post("api/new", ["path": url.path, "agent": agent, "prompt": ""])
            if (r?["ok"] as? Bool) != true { status = "Couldn't start the chat: \(r?["error"] as? String ?? "no answer from the server")"; return }
            for _ in 0..<20 {  // open it as soon as it's listed
                try? await Task.sleep(nanoseconds: 500_000_000)
                refresh()
                if let tty = r?["tty"] as? String, let s = sessions.first(where: { $0.tty == tty }) { selected = s.id; return }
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

extension HailbackAPI {
    /// The current id of a chat opened by an id it had while starting (GET /api/resolve).
    func resolve(_ sid: String) async throws -> String? {
        var c = URLComponents(url: base.appendingPathComponent("api/resolve"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid)]
        let (data, resp) = try await URLSession.shared.data(from: c.url!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["sid"] as? String
    }
}
