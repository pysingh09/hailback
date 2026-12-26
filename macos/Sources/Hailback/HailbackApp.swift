import AppKit
import SwiftUI
import UserNotifications

@main
struct HailbackApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @AppStorage(Prefs.menuBar) private var menuBar = true
    @AppStorage(Prefs.showPlainTabs) private var showPlainTabs = false
    @AppStorage(Prefs.autoRead) private var autoRead = false

    init() { Prefs.registerDefaults() }  // before the store reads any setting

    var body: some Scene {
        WindowGroup("Hailback", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 820, minHeight: 480)
                .onReceive(NotificationCenter.default.publisher(for: .openChat)) { n in
                    if let sid = n.object as? String { store.selected = sid }
                }
                .onReceive(NotificationCenter.default.publisher(for: .jumpToNeedsYou)) { _ in store.jumpToNeedsYou() }
                .onAppear { VoiceControl.shared.store = store }
                .onChange(of: store.selected, initial: true) { _, sid in OpenChatLog.note(sid: sid, front: NSApp.isActive) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    OpenChatLog.note(sid: store.selected, front: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    OpenChatLog.note(sid: store.selected, front: false)
                }
                .modifier(FullScreenToolbar())
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat…") { store.newChat() }.keyboardShortcut("n")
                Button("New Shell…") { store.newChat(agent: "shell") }.keyboardShortcut("n", modifiers: [.command, .shift])
                Menu("New Chat With") {
                    ForEach(store.agents) { a in Button(a.name + "…") { store.newChat(agent: a.id) } }
                }
                Button("End Chat…") { if let sid = store.selected { store.confirmEnd(sid) } }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(store.selected == nil)
            }
            CommandMenu("Chats") {
                DeskMenuItem()
                Button("Next Waiting Chat") { store.nextWaiting() }.keyboardShortcut("j")
                Button("Next Tab") { store.selectTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Tab") { store.selectTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                Button("Rename Chat…") { if let sid = store.selected { store.rename(sid) } }
                    .keyboardShortcut("r").disabled(store.selected == nil)
                Button("Search All Chats…") { store.showSearch = true }.keyboardShortcut("f")
                DictateItem(store: store)
                Button("Listen / Stop Listening") { store.listen() }
                    .keyboardShortcut("l")
                Toggle("Read Replies Aloud When Claude Finishes", isOn: Binding(get: { autoRead }, set: { Store.setAutoRead($0) }))
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Chats Without a Live Terminal", isOn: $showPlainTabs)
            }
        }

        Window("Mac Health", id: "health") { HealthView() }
            .defaultSize(width: 640, height: 720)
            .commandsRemoved()  // our own menu item below has the shortcut
            .commands { CommandGroup(after: .windowArrangement) { HealthMenuButton() } }

        Window("Voice History", id: "voice-history") { VoiceHistoryView() }
        Window("Desk", id: "desk") { DeskView().environmentObject(store) }
            .defaultSize(width: 620, height: 680)
            .commandsRemoved()  // the Chats menu has it, with its shortcut
        Settings { SettingsView() }

        MenuBarExtra(isInserted: $menuBar) {
            MenuBarList().environmentObject(store)
        } label: {
            MenuBarLabel(count: store.needsYou.count)
        }
    }
}

extension Notification.Name {
    static let openChat = Notification.Name("hailback.openChat")
    static let jumpToNeedsYou = Notification.Name("hailback.jumpToNeedsYou")
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        Prefs.registerDefaults()
        NSApp.appearance = Theme.nsAppearance  // your theme choice; nil follows the system
        HotKey.shared.onPress = {
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .jumpToNeedsYou, object: nil)
        }
        if UserDefaults.standard.bool(forKey: Prefs.hotkeyOn) { HotKey.shared.register() }
        VoiceControl.shared.sync()
        Prefs.watchFullScreen()
        Health.shared.start()
    }
    func applicationWillTerminate(_ n: Notification) { AvatarPanel.setFlag(false) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }  // stays in the menu bar
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = r.notification.request.content.userInfo
        let id = r.actionIdentifier
        if let sid = info["sid"] as? String, id == "reply" || id.hasPrefix("key:") || id.hasPrefix("choose:") {
            let text = (r as? UNTextInputNotificationResponse)?.userText ?? ""
            let tty = info["tty"] as? String ?? ""
            Task {  // answered from the notification: the app stays where it is
                let res: [String: Any]?
                if id == "reply" {
                    res = text.isEmpty ? ["ok": true] : try? await HailbackAPI.shared.post("api/send", ["tty": tty, "text": text])
                } else if id.hasPrefix("key:") {
                    res = try? await HailbackAPI.shared.post("api/key", ["sid": sid, "key": String(id.dropFirst(4)), "print": info["print"] as? String ?? ""])
                } else {
                    res = try? await HailbackAPI.shared.post("api/screen-choose", ["sid": sid, "index": Int(id.dropFirst(7)) ?? 0, "print": info["print"] as? String ?? ""])
                }
                let ok = (res?["ok"] as? Bool) == true
                Store.log("notification action \(id) for \(sid.prefix(8)): \(ok ? "ok" : res?["error"] as? String ?? "no answer")")
                if !ok {
                    let n = UNMutableNotificationContent()
                    n.title = "Not sent"
                    n.body = (res?["error"] as? String).map { $0 == "changed" ? "It's asking something else now. Open the chat and check." : $0 } ?? "No answer from Hailback. Open the chat and try there."
                    n.userInfo = ["sid": sid]
                    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
                }
                done()
            }
            return
        }
        if info["health"] as? Bool == true {
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .openHealth, object: nil)
            done()
            return
        }
        if let sid = info["sid"] as? String {
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .openChat, object: sid)
        }
        done()
    }
}

/// The menu bar icon. It's drawn at launch, so it also opens the main window when SwiftUI started without one
/// (it does that when the app was quit with its window closed).
struct MenuBarLabel: View {
    let count: Int
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Label(count == 0 ? "Hailback" : "\(count)", systemImage: count == 0 ? "terminal" : "exclamationmark.bubble.fill")
            .onReceive(NotificationCenter.default.publisher(for: .openHealth)) { _ in openWindow(id: "health") }
            .onReceive(NotificationCenter.default.publisher(for: .openDesk)) { _ in openWindow(id: "desk"); NSApp.activate(ignoringOtherApps: true) }
            .onReceive(NotificationCenter.default.publisher(for: .openVoiceHistory)) { _ in openWindow(id: "voice-history"); NSApp.activate(ignoringOtherApps: true) }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
    }
}

struct MenuBarList: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.showAvatar) private var showAvatar = false
    @AppStorage(Prefs.desk) private var desk = false

    var body: some View {
        if store.needsYou.isEmpty { Text("Nothing needs you") }
        ForEach(store.needsYou) { s in
            Button("\(s.title) — \(s.state == "approval" ? "needs approval" : "needs you")") { open(s.id) }
        }
        Divider()
        Button("Open Hailback") { open(nil) }.keyboardShortcut("o")
        if desk { Button("Desk") { openWindow(id: "desk"); NSApp.activate(ignoringOtherApps: true) } }
        Button("New Chat…") { NSApp.activate(ignoringOtherApps: true); store.newChat() }
        Toggle("Show Avatar", isOn: $showAvatar)
        MenuBarHealth()
        SettingsLink { Text("Settings…") }.keyboardShortcut(",")
        Divider()
        Button("Quit Hailback") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func open(_ sid: String?) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        if let sid { store.selected = sid }
    }
}

/// Full screen: the toolbar shows only while the pointer is at the top edge (Settings → Appearance).
struct FullScreenToolbar: ViewModifier {
    @AppStorage(Prefs.fullScreenHideToolbar) private var hide = true
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.windowToolbarFullScreenVisibility(hide ? .onHover : .automatic)
        } else {
            content
        }
    }
}

/// "Mac Health" in the menu bar menu, with what needs attention.
struct MenuBarHealth: View {
    @ObservedObject var h = Health.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(h.problems.first.map { "Mac Health — \($0.title)" } ?? "Mac Health") {
            openWindow(id: "health"); NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// Speak instead of typing: your exact words land in the open chat, and you press Enter.
private struct DictateItem: View {
    @ObservedObject var store: Store
    @ObservedObject private var dictation = Dictation.shared
    var body: some View {
        Button(dictation.phase == .recording ? "Stop Dictating" : "Dictate Into This Chat") { dictation.toggle(store) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(dictation.phase == .transcribing || (dictation.phase == .idle && !store.canDictate))
    }
}
