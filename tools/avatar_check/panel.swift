// Checks AvatarPanel.swift with real window events: drag, click, close, remembered place, a place that's off screen.
// The few app types it uses are stood in for here, so it runs without Hailback, its settings or its server.
import AppKit

struct Session { struct Tool { let name: String? }; struct Feeling { let name: String; let strength, at: Double }
    let id: String; let state: String?; var isClaude = true; var archived: Bool? = nil; var pending_tool: Tool? = nil
    var tool_failed_at: Double? = nil; var last_activity: Double? = nil; var feeling: Feeling? = nil }
enum Prefs { static let showAvatar = "showAvatar", avatarOrigin = "avatarOrigin" }
enum Store { static func log(_ s: String) { print(s) } }
extension Notification.Name { static let openChat = Notification.Name("hailback.openChat") }

@main struct Check {
    @MainActor static func main() {
        guard AvatarRenderer.make() != nil, !NSScreen.screens.isEmpty else { print("avatar panel: skipped (no screen or Metal here)"); return }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
        let d = UserDefaults.standard, a = AvatarPanel.shared
        var failed = 0
        func check(_ ok: Bool, _ what: String) { if !ok { failed += 1; print("FAIL \(what)") } }
        func wait(_ s: Double) { RunLoop.main.run(until: Date() + s) }
        func panel() -> NSPanel? { NSApp.windows.compactMap { $0 as? NSPanel }.first { $0.isVisible && $0.contentView is AvatarView } }
        d.removeObject(forKey: Prefs.avatarOrigin)
        d.set(false, forKey: Prefs.showAvatar); a.sync(); check(panel() == nil, "off: no avatar")
        d.set(true, forKey: Prefs.showAvatar); a.sync(); a.sync(); wait(0.3)
        guard let p = panel() else { print("FAIL on: no avatar"); exit(1) }
        check(p.level == .floating && !p.canBecomeKey && !p.canBecomeMain, "floats and never takes the keyboard")
        // a main window, so a click doesn't launch anything
        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: false); main.orderBack(nil)
        var opened: String?
        NotificationCenter.default.addObserver(forName: .openChat, object: nil, queue: .main) { opened = $0.object as? String }
        func send(_ t: NSEvent.EventType, _ s: NSPoint) {
            p.sendEvent(NSEvent.mouseEvent(with: t, location: p.convertPoint(fromScreen: s), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        let o = p.frame.origin, c = NSPoint(x: o.x + 100, y: o.y + 100)
        send(.leftMouseDown, c)
        for i in 1...10 { send(.leftMouseDragged, NSPoint(x: c.x - 20 * Double(i), y: c.y + 10 * Double(i))) }
        send(.leftMouseUp, NSPoint(x: c.x - 200, y: c.y + 100)); wait(0.2)
        check(p.frame.origin == NSPoint(x: o.x - 200, y: o.y + 100), "drag: moved to \(p.frame.origin) from \(o)")
        check(opened == nil, "a drag doesn't open a chat")
        a.update([Session(id: "one", state: "done"), Session(id: "two", state: "approval"), Session(id: "sh", state: "working", isClaude: false)])
        check(a.state.mood == .need && a.state.jobs == 0, "shells don't count")
        let m = NSPoint(x: p.frame.midX, y: p.frame.midY); send(.leftMouseDown, m); send(.leftMouseUp, m); wait(0.2)
        check(opened == "two", "click opens the chat that needs you, got \(opened ?? "none")")
        check(a.menu.items.map(\.title) == ["Open Chat", "Hide Avatar"], "menu")
        let v = p.contentView!
        v.mouseEntered(with: NSEvent()); let b = v.subviews.compactMap { $0 as? NSButton }.first
        check(b != nil && b?.isHidden == false && v.hitTest(NSPoint(x: b!.frame.midX, y: b!.frame.midY)) === b, "✕ shows under the pointer")
        b?.performClick(nil); wait(0.2)
        check(panel() == nil && !d.bool(forKey: Prefs.showAvatar), "✕ hides it and turns the switch off")
        d.set(true, forKey: Prefs.showAvatar); a.sync(); wait(0.2)
        check(panel()?.frame.origin == NSPoint(x: o.x - 200, y: o.y + 100), "comes back where you left it")
        d.set(false, forKey: Prefs.showAvatar); a.sync()
        d.set("{90000, 90000}", forKey: Prefs.avatarOrigin); d.set(true, forKey: Prefs.showAvatar); a.sync(); wait(0.2)
        check(panel()?.frame.origin == o, "that screen is gone: back to the main one")
        d.set(false, forKey: Prefs.showAvatar); a.sync(); d.removeObject(forKey: Prefs.avatarOrigin); d.removeObject(forKey: Prefs.showAvatar)
        print(failed == 0 ? "avatar panel: ok" : "avatar panel: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
