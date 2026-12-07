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
    private var needed: Set<String> = []
    private var first = true
    private var timer: Timer?

    init() {
        terminal.onStatus = { [weak self] s in self?.status = s }
        screen.onStatus = { [weak self] s in self?.status = s }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var needsYou: [Session] { sessions.filter { $0.needsYou && $0.archived != true } }
    var working: [Session] { sessions.filter { $0.working && $0.archived != true } }
    var idle: [Session] { sessions.filter { !$0.needsYou && !$0.working && $0.archived != true } }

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
                NSApp.dockTile.badgeLabel = needsYou.isEmpty ? nil : String(needsYou.count)
            } catch {
                self.error = "Can't reach Hailback at \(HailbackAPI.shared.base.absoluteString). Is it running?"
            }
        }
    }

    private func notifyNew() {
        let now = Set(needsYou.map(\.id))
        defer { needed = now; first = false }
        guard !first, !NSApp.isActive else { return }
        for s in needsYou where !needed.contains(s.id) {
            let c = UNMutableNotificationContent()
            c.title = s.title
            c.body = s.state == "approval" ? "Needs your approval" : "Needs you"
            c.sound = .default
            c.userInfo = ["sid": s.id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: s.id + "-" + String(Int(Date().timeIntervalSince1970)), content: c, trigger: nil))
        }
    }

    func newChat(agent: String = "claude-code") {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Start chat here"
        panel.message = "Choose the folder for the new chat"
        guard panel.runModal() == .OK, let url = panel.url else { return }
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

    func end(_ sid: String) {
        Task {
            let r = try? await HailbackAPI.shared.post("api/end", ["sid": sid])
            status = (r?["detail"] as? String) ?? (r?["error"] as? String) ?? ""
            if selected == sid { selected = nil; terminal.close() }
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
