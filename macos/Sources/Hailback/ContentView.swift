import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Prefs.showStrip) private var showStrip = true

    var body: some View {
        let calm: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.18)
        return NavigationSplitView {
            List(selection: $store.selected) {
                section("Needs you", store.needsYou)
                section("Working", store.working)
                section("Idle", store.idle)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .animation(calm, value: store.sessions.map { $0.id + ($0.state ?? "") })
            .toolbar {
                ToolbarItem {
                    NewChatButton()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let e = store.error { Text(e).font(.caption).foregroundStyle(.red).padding(8) }
                else if store.today.count > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Waited for you today: \(WaitStats.short(store.today.total)) · \(store.today.count)×")
                        Text("Longest \(WaitStats.short(store.today.longest)) · \(store.today.longestTitle)").lineLimit(1)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .help("How long chats sat waiting for you after asking or finishing, until you opened them")
                }
            }
        } detail: {
          VStack(spacing: 0) {
            if showStrip { ChatStrip()
                .animation(calm, value: store.sessions.map { $0.id + ($0.state ?? "") + (store.selected ?? "") }) }
            if let sid = store.selected, let s = store.sessions.first(where: { $0.id == sid }) {
                if s.hasTerminal {
                    VStack(spacing: 0) {
                        ApprovalBar(session: s)
                        TerminalPane(controller: store.terminal, sid: sid)
                            .onAppear { store.screen.close() }
                            .overlay(alignment: .topTrailing) { TerminalTools() }  // top: clear of the agent's input box
                        if !store.status.isEmpty {
                            Text(store.status).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                    .navigationTitle(s.title)
                    .navigationSubtitle(s.folder)
                    .toolbar {
                        ToolbarItem {
                            Button { store.rename(sid) } label: { Label("Rename", systemImage: "pencil") }
                                .help("Rename this chat (⌘R)")
                                .keyboardShortcut("r")
                        }
                        ToolbarItem {
                            Button { store.attach() } label: { Label("Attach File", systemImage: "paperclip") }
                                .help("Upload a file and type its path into the chat (⌘O)")
                                .keyboardShortcut("o")
                        }
                        ToolbarItem {
                            Button(role: .destructive) { store.confirmEnd(sid) } label: { Label("End Chat", systemImage: "xmark.circle") }
                                .help("End this chat and close its tab (⇧⌘W)")
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        ApprovalBar(session: s)
                        ScreenPane(controller: store.screen, session: s)
                    }
                    .toolbar {
                        ToolbarItem {
                            Button { store.rename(sid) } label: { Label("Rename", systemImage: "pencil") }
                                .help("Rename this chat (⌘R)")
                                .keyboardShortcut("r")
                        }
                        ToolbarItem {
                            Button(role: .destructive) { store.confirmEnd(sid) } label: { Label("End Chat", systemImage: "xmark.circle") }
                                .help("End this chat and close its tab (⇧⌘W)")
                        }
                    }
                        .navigationTitle(s.title)
                        .navigationSubtitle(s.folder)
                        .onAppear { store.terminal.close() }
                }
            } else if let f = store.starting {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Starting a chat in \(f)…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Pick a chat", systemImage: "terminal",
                                       description: Text("Or start one with New Chat (⌘N)."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)  // the strip stays at the top
          .toolbarBackground(.visible, for: .windowToolbar)  // solid when it slides down over the tabs in full screen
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
                            Text(s.hasTerminal ? s.folder : "Terminal tab · " + s.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .tag(s.id)
                    .contextMenu {
                        Button("Rename…") { store.rename(s.id) }
                        Button("End Chat…", role: .destructive) { store.confirmEnd(s.id) }
                    }
                }
            }
        }
    }
}
