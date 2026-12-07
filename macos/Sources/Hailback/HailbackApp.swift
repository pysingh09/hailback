import AppKit
import SwiftUI
import UserNotifications

@main
struct HailbackApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("Hailback", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 820, minHeight: 480)
                .onReceive(NotificationCenter.default.publisher(for: .openChat)) { n in
                    if let sid = n.object as? String { store.selected = sid }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat…") { store.newChat() }.keyboardShortcut("n")
            }
        }

        MenuBarExtra {
            MenuBarList().environmentObject(store)
        } label: {
            Label(store.needsYou.isEmpty ? "Hailback" : "\(store.needsYou.count)",
                  systemImage: store.needsYou.isEmpty ? "terminal" : "exclamationmark.bubble.fill")
        }
    }
}

extension Notification.Name { static let openChat = Notification.Name("hailback.openChat") }

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }  // stays in the menu bar
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if let sid = r.notification.request.content.userInfo["sid"] as? String {
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .openChat, object: sid)
        }
        done()
    }
}

struct MenuBarList: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if store.needsYou.isEmpty { Text("Nothing needs you") }
        ForEach(store.needsYou) { s in
            Button("\(s.title) — \(s.state == "approval" ? "needs approval" : "needs you")") { open(s.id) }
        }
        Divider()
        Button("Open Hailback") { open(nil) }.keyboardShortcut("o")
        Button("New Chat…") { NSApp.activate(ignoringOtherApps: true); store.newChat() }
        Divider()
        Button("Quit Hailback") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func open(_ sid: String?) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        if let sid { store.selected = sid }
    }
}
