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
