import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selected) {
                section("Needs you", store.needsYou)
                section("Working", store.working)
                section("Idle", store.idle)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .toolbar {
                ToolbarItem {
                    Button { store.newChat() } label: { Label("New Chat", systemImage: "plus") }.help("New chat (⌘N)")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let e = store.error { Text(e).font(.caption).foregroundStyle(.red).padding(8) }
            }
        } detail: {
            if let sid = store.selected, let s = store.sessions.first(where: { $0.id == sid }) {
                if s.hasTerminal {
                    VStack(spacing: 0) {
                        TerminalPane(controller: store.terminal, sid: sid)
                        if !store.status.isEmpty {
                            Text(store.status).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                    .navigationTitle(s.title)
                    .navigationSubtitle(s.folder)
                    .toolbar {
                        ToolbarItem {
                            Button(role: .destructive) { store.end(sid) } label: { Label("End Chat", systemImage: "xmark.circle") }
                                .help("End this chat and close its tab")
                        }
                    }
                } else {
                    ContentUnavailableView("No terminal for this chat",
                                           systemImage: "terminal",
                                           description: Text("It runs in a plain Terminal tab, not in tmux. Chats you start with New Chat (⌘N) open here."))
                }
            } else {
                ContentUnavailableView("Pick a chat", systemImage: "terminal",
                                       description: Text("Or start one with New Chat (⌘N)."))
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ list: [Session]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list) { s in
                    HStack(spacing: 8) {
                        Circle().fill(s.needsYou ? Color.orange : s.working ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title).lineLimit(1)
                            Text(s.hasTerminal ? s.folder : "Terminal tab · no live view").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .tag(s.id)
                    .opacity(s.hasTerminal ? 1 : 0.55)
                }
            }
        }
    }
}
