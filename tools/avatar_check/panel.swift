// Checks AvatarPanel.swift with real window events: drag, click, close, remembered place, a place that's off screen.
// The few app types it uses are stood in for here, so it runs without Hailback, its settings or its server.
import AppKit

final class HailbackAPI { static let shared = HailbackAPI(); func avatarChats() async throws -> [AvatarChat] { fed } }
nonisolated(unsafe) var fed: [AvatarChat] = []
enum Prefs { static let showAvatar = "showAvatar", avatarOrigin = "avatarOrigin", avatarDodges = "avatarDodges" }
enum Store { static func log(_ s: String) { print(s) } }
@MainActor final class VoiceControl {  // the real one opens the microphone
    static let shared = VoiceControl(); static var on = false; var did: [String] = []
    func press() { did.append("press") }; func release() { did.append("release") }; func cancel() { did.append("cancel") }
}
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
        var mouse = NSPoint(x: -5000, y: -5000), option = false; a.pointer = { (mouse, option) }
        d.set(true, forKey: Prefs.avatarDodges)  // first: moving out of the way
        d.removeObject(forKey: Prefs.avatarOrigin)
        d.set(false, forKey: Prefs.showAvatar); a.sync(); check(panel() == nil, "off: no avatar")
        d.set(true, forKey: Prefs.showAvatar); a.sync(); a.sync(); wait(0.3)
        guard let p = panel() else { print("FAIL on: no avatar"); exit(1) }
        check(p.level == .floating && !p.canBecomeKey && !p.canBecomeMain, "floats and never takes the keyboard")
        // a main window, so a click doesn't launch anything
        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: false); main.orderBack(nil)
        var opened: String?
        NotificationCenter.default.addObserver(forName: .openChat, object: nil, queue: .main) { opened = $0.object as? String }
        func send(_ t: NSEvent.EventType, _ s: NSPoint, clicks: Int = 1) {
            p.sendEvent(NSEvent.mouseEvent(with: t, location: p.convertPoint(fromScreen: s), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
        }
        func v0() -> NSView { p.contentView! }
        let o = p.frame.origin, c = NSPoint(x: o.x + 100, y: o.y + 100)
        check(p.ignoresMouseEvents, "clicks go through it")
        mouse = c; wait(1.5)
        check(hypot(p.frame.midX - c.x, p.frame.midY - c.y) >= 150 && p.ignoresMouseEvents, "slides out of the pointer's way: \(p.frame.origin)")
        check(d.string(forKey: Prefs.avatarOrigin) == nil, "sliding away isn't remembered as its place")
        mouse = NSPoint(x: -5000, y: -5000); wait(2.5); check(p.frame.origin == o && p.alphaValue > 0.95, "comes back: \(p.frame.origin)")
        d.set(false, forKey: Prefs.avatarDodges); mouse = c; wait(1)
        check(p.frame.origin == o && p.alphaValue > 0.95 && !p.ignoresMouseEvents && a.over, "switched off: stays put, solid, takes the click")
        mouse = NSPoint(x: o.x + 8, y: o.y + 100); wait(0.2); check(p.ignoresMouseEvents && !a.over, "beside the figure clicks go through")
        d.set(true, forKey: Prefs.avatarDodges)
        option = true; mouse = c; wait(0.8)
        check(p.frame.origin == o && !p.ignoresMouseEvents && p.alphaValue > 0.95, "⌥: stays put and can be grabbed")
        send(.leftMouseDown, c); option = false; wait(0.2); check(!p.ignoresMouseEvents, "still yours if ⌥ goes up mid-drag"); option = true
        for i in 1...10 { send(.leftMouseDragged, NSPoint(x: c.x - 20 * Double(i), y: c.y + 10 * Double(i))) }
        send(.leftMouseUp, NSPoint(x: c.x - 200, y: c.y + 100)); wait(0.2)
        check(p.frame.origin == NSPoint(x: o.x - 200, y: o.y + 100), "drag: moved to \(p.frame.origin) from \(o)")
        check(opened == nil, "a drag doesn't open a chat")
        fed = [AvatarChat(id: "one", state: "done"), AvatarChat(id: "two", state: "approval")]; wait(1.5)
        check(a.state.mood == .need, "follows the server within a second or so")
        let m = NSPoint(x: p.frame.midX, y: p.frame.midY); mouse = m; send(.leftMouseDown, m); send(.leftMouseUp, m); wait(0.2)
        check(opened == nil, "a single click opens nothing")
        send(.leftMouseDown, m, clicks: 2); send(.leftMouseUp, m, clicks: 2); wait(0.2)
        check(opened == "two", "double-click opens the chat that needs you, got \(opened ?? "none")")
        // talking from it: only with voice control on, only when held still
        let voice = VoiceControl.shared, here = p.frame.origin; opened = nil
        send(.leftMouseDown, m); wait(0.5); send(.leftMouseUp, m); check(voice.did.isEmpty, "voice control off: holding does nothing")
        VoiceControl.on = true
        send(.leftMouseDown, m); wait(0.5); check(voice.did == ["press"], "held still: talks, got \(voice.did)")
        send(.leftMouseUp, m); check(voice.did == ["press", "release"] && p.frame.origin == here, "let go: sends")
        voice.did = []; send(.leftMouseDown, m); wait(0.1); send(.leftMouseUp, m); wait(0.4); check(voice.did.isEmpty, "a quick click doesn't talk")
        send(.leftMouseDown, m); send(.leftMouseUp, m); send(.leftMouseDown, m, clicks: 2); send(.leftMouseUp, m, clicks: 2); wait(0.4)
        check(voice.did.isEmpty && opened == "two", "double-click still opens the chat, got \(voice.did)")
        send(.leftMouseDown, m); wait(0.5); send(.leftMouseDragged, NSPoint(x: m.x + 30, y: m.y)); check(voice.did == ["press", "cancel"], "moving it cancels")
        send(.leftMouseDragged, m); send(.leftMouseUp, m); check(voice.did == ["press", "cancel"] && p.frame.origin == here, "and sends nothing")
        VoiceControl.on = false
        // without ⌥, when it stays put
        option = false; d.set(false, forKey: Prefs.avatarDodges); mouse = m; wait(0.3); opened = nil
        var ticks = 0, answers = 0, hidden = 0; a.onTick = { _ in ticks += 1 }; a.onChats = { _ in answers += 1 }; a.onHide = { hidden += 1 }
        check(v0().subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden), "no ✕ without ⌥")
        send(.leftMouseDown, m); send(.leftMouseUp, m); wait(0.1); check(opened == nil && p.frame.origin == here, "a click only makes it hop")
        send(.leftMouseDown, m); send(.leftMouseDragged, NSPoint(x: m.x + 40, y: m.y)); check(a.dragging, "it can be dragged"); send(.leftMouseDragged, m); send(.leftMouseUp, m); check(!a.dragging && p.frame.origin == here, "and dropped")
        send(.leftMouseDown, m, clicks: 2); send(.leftMouseUp, m, clicks: 2); wait(0.2); check(opened == "two", "double-click opens the chat")
        wait(1.2); check(ticks > 10 && answers > 0, "the updates and buttons follow it: \(ticks) \(answers)")
        option = true; wait(0.2)
        check(a.menu.items.map(\.title) == ["Open Chat", "Hide Avatar"], "menu")
        let v = p.contentView!
        let b = v.subviews.compactMap { $0 as? NSButton }.first
        check(b != nil && b?.isHidden == false && v.hitTest(NSPoint(x: b!.frame.midX, y: b!.frame.midY)) === b, "✕ shows while ⌥ is held")
        b?.performClick(nil); wait(0.2)
        option = false; mouse = NSPoint(x: -5000, y: -5000)
        check(panel() == nil && !d.bool(forKey: Prefs.showAvatar), "✕ hides it and turns the switch off"); check(hidden == 1 && a.figure == nil, "what goes with it is hidden too")
        d.set(true, forKey: Prefs.showAvatar); a.sync(); wait(0.2)
        check(panel()?.frame.origin == NSPoint(x: o.x - 200, y: o.y + 100), "comes back where you left it")
        d.set(false, forKey: Prefs.showAvatar); a.sync()
        d.set("{90000, 90000}", forKey: Prefs.avatarOrigin); d.set(true, forKey: Prefs.showAvatar); a.sync(); wait(0.2)
        check(panel()?.frame.origin == o, "that screen is gone: back to the main one")
        d.set(false, forKey: Prefs.showAvatar); a.sync(); d.removeObject(forKey: Prefs.avatarOrigin); d.removeObject(forKey: Prefs.showAvatar); d.removeObject(forKey: Prefs.avatarDodges)
        print(failed == 0 ? "avatar panel: ok" : "avatar panel: \(failed) failed"); exit(failed == 0 ? 0 : 1)
    }
}
