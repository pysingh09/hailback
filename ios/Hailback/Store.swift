import Foundation
import SwiftUI
import UIKit

/// The chat list, refreshed every 2 s while the app is in front.
@MainActor
final class Store: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var selected: String?
    @Published var error: String?
    @Published var status = ""
    @Published var paired = UserDefaults.standard.string(forKey: "serverURL") != nil
    @Published var showIdle = UserDefaults.standard.object(forKey: "showIdle") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showIdle, forKey: "showIdle") }
    }
    let terminal = TermController()
    let conn = Connection()
    private var timer: Timer?

    @Published var active = true {
        didSet { active ? start() : stop() }
    }

    init() {
        terminal.onStatus = { [weak self] s in self?.status = s }
        conn.onChange = { [weak self] in  // switched between Wi-Fi, Tailscale and Cloudflare
            guard let self else { return }
            self.refresh()
            if self.selected != nil { self.terminal.reconnect() }
        }
        if paired { start() }
    }

    private func start() {
        guard paired else { return }
        conn.start()
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func stop() { timer?.invalidate(); timer = nil; conn.stop() }

    var needsYou: [Session] { sessions.filter { $0.needsYou && $0.archived != true } }
    var working: [Session] { sessions.filter { $0.working && $0.archived != true } }
    var idle: [Session] { showIdle ? sessions.filter { !$0.needsYou && !$0.working && $0.archived != true } : [] }

    func refresh() {
        Task {
            do {
                let list = try await HailbackAPI.shared.sessions()
                let sorted = list.sorted { ($0.pinned == true ? 1 : 0, $0.last_activity ?? 0) > ($1.pinned == true ? 1 : 0, $1.last_activity ?? 0) }
                if sorted != sessions { sessions = sorted }  // no redraw when nothing changed
                if error != nil { error = nil }
                conn.succeeded()
                if let sel = selected, !sessions.contains(where: { $0.id == sel }) {
                    if let r = try? await HailbackAPI.shared.resolve(sel), sessions.contains(where: { $0.id == r }) { selected = r }
                }
            } catch {
                let code = (error as NSError).code
                if code != 403 && code != 401 { conn.failed() }
                self.error = code == 403 || code == 401
                    ? "This iPhone isn't paired any more. Pair it again."
                    : conn.checking ? nil : "Can't reach the Mac on Wi-Fi\(conn.routes.count > 1 ? " or its other addresses" : ""). Check Settings → Connection."
            }
        }
    }

    func pair(link: String) async {
        do {
            let url = try await HailbackAPI.shared.pair(link: link, name: UIDevice.current.name)
            UserDefaults.standard.set(url.absoluteString, forKey: "serverURL")
            error = nil
            paired = true
            start()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func unpair() {
        stop()
        terminal.close()
        conn.reset()
        HTTPCookieStorage.shared.cookies?.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        UserDefaults.standard.removeObject(forKey: "serverURL")
        sessions = []; selected = nil; paired = false
    }

    func rename(_ sid: String, to name: String) {
        Task {
            let r = try? await HailbackAPI.shared.post("api/mark", ["sid": sid, "title": name.trimmingCharacters(in: .whitespacesAndNewlines)])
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

    /// Plain Terminal tab chats have no live view: send a line of text (POST /api/send).
    func send(_ s: Session, _ text: String) async -> Bool {
        let r = try? await HailbackAPI.shared.post("api/send", ["tty": s.tty ?? "", "text": text])
        if (r?["ok"] as? Bool) != true { status = "Not sent: \(r?["error"] as? String ?? "no answer from the server")"; return false }
        return true
    }
}
