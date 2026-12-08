import SwiftUI

@main
struct HailbackApp: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .onChange(of: phase) { _, p in store.active = p == .active }
        }
    }
}

/// Pairing first; then the chat list.
struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if store.paired { ChatListView() } else { PairView() }
    }
}
