import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Prefs.showStrip) private var showStrip = true
    @AppStorage(Prefs.nextBar) private var nextBar = true
    @AppStorage(Prefs.desk) private var desk = false
    @State private var columns = NavigationSplitViewVisibility.automatic  // kept while the Desk has the window

    var body: some View {
        let calm: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.18)
        return Group {
          if desk, store.deskOpen, store.selected == nil, store.starting == nil {  // on its own: no list, no tabs, nothing to switch to
            DeskPage().onAppear { store.terminal.close(); store.screen.close() }
                .toolbarBackground(Look.page, for: .windowToolbar).toolbarBackground(.visible, for: .windowToolbar)
          } else {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $store.selected) {
                if desk {
                    Button { store.openDesk() } label: {
                        HStack(spacing: 8) { Image(systemName: "tray.full").font(.system(size: 12, weight: .medium)); Text("Desk"); Spacer(minLength: 0) }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("All your chats in one place (⌘0)").accessibilityAddTraits(store.deskOpen ? .isSelected : [])
                        .listRowBackground(RoundedRectangle(cornerRadius: Look.row, style: .continuous).fill(store.deskOpen ? Look.raised : .clear).padding(.horizontal, 10))
                }
                section("Needs you", store.needsYou)
                section("Finished", store.unread)
                section("Working", store.working)
                section("Idle", store.idle)
            }
            .scrollContentBackground(.hidden).background(Look.surface)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .animation(calm, value: store.sessions.map { $0.id + ($0.state ?? "") })
            .toolbar {
                if !showStrip { ToolbarItem { NewChatButton() } }  // the tab row has its own +
                ToolbarItem {
                    Button { store.showSearch = true } label: { Label("Search Chats", systemImage: "magnifyingglass") }
                        .help("Search all chats (⌘F)")
                }
            }
            .safeAreaInset(edge: .bottom) {
              VStack(spacing: 0) {
                HealthNote()
                if let e = store.error { Text(e).font(.caption).foregroundStyle(Look.bad).padding(8) }
              }
            }
        } detail: {
          VStack(spacing: 0) {
            if showStrip { ChatStrip()
                .animation(calm, value: store.sessions.map { $0.id + ($0.state ?? "") + (store.selected ?? "") }) }
            if nextBar, let n = store.nextUp { NextBar(session: n).id(n.id) }
            if let sid = store.selected, let s = store.sessions.first(where: { $0.id == sid }) {
                if s.hasTerminal {
                    VStack(spacing: 0) {
                        ApprovalBar(session: s)
                        TerminalPane(controller: store.terminal, sid: sid)
                            .onAppear { store.screen.close() }
                        if !store.status.isEmpty {
                            Text(store.status).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                    .navigationTitle(s.title)
                    .navigationSubtitle(s.folder)
                    .toolbar {
                        ToolbarItem {
                            Button { store.attach() } label: { Label("Attach File", systemImage: "paperclip") }
                                .help("Upload a file and type its path into the chat (⌘O)")
                                .keyboardShortcut("o")
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        ApprovalBar(session: s)
                        if s.isDesktop { DesktopChatPane(session: s) }
                        else { ScreenPane(controller: store.screen, session: s) }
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
                ContentUnavailableView {
                    Label("Pick a chat", systemImage: "terminal")
                } description: {
                    HStack(spacing: 14) {
                        HStack(spacing: 5) { Text("New chat"); Keycap("⌘N") }
                        HStack(spacing: 5) { Text("Search"); Keycap("⌘F") }
                        HStack(spacing: 5) { Text("Next waiting"); Keycap("⌘J") }
                    }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)  // the strip stays at the top
          .background(Look.canvas)
          .toolbarBackground(Look.surface, for: .windowToolbar)
          .toolbarBackground(.visible, for: .windowToolbar)  // solid when it slides down over the tabs in full screen
        }
          }
        }
        .sheet(isPresented: $store.showSearch) { SearchView().environmentObject(store) }
    }

    @ViewBuilder private func section(_ title: String, _ list: [Session]) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { s in
                    HStack(spacing: 8) {
                        Circle().fill(Look.state(s, unseen: store.finishedUnseen(s)))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(s.title).lineLimit(1)
                                Spacer(minLength: 0)
                                WaitTime(since: store.waitingSince[s.id])
                            }
                            Text(s.hasTerminal ? s.folder : (s.isDesktop ? "Claude desktop · " : "Terminal tab · ") + s.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .tag(s.id)
                    .listRowBackground(RoundedRectangle(cornerRadius: Look.row, style: .continuous)
                        .fill(store.selected == s.id ? Look.raised : .clear).padding(.horizontal, 10))
                    .contextMenu {
                        Button("Rename…") { store.rename(s.id) }
                        Button("End Chat…", role: .destructive) { store.confirmEnd(s.id) }
                    }
                }
            } header: { SectionTitle(title) }
        }
    }
}

/// A Code chat in the Claude desktop app. It has no terminal Hailback can show or type into, so this shows its
/// latest reply (to read or listen to) and a way to switch to the Claude app.
struct DesktopChatPane: View {
    let session: Session
    @State private var reply: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow").foregroundStyle(.secondary)
                Text("This chat runs in the Claude desktop app. Hailback shows its status and latest reply; answer it in Claude.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                ListenButton(id: session.id) { reply }
                    .disabled(reply == nil)
                Button("Open Claude") {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
                        NSWorkspace.shared.openApplication(at: u, configuration: .init())
                    }
                }
            }
            .buttonStyle(LookButton())
            .padding(10).background(Look.surface)
            Rectangle().fill(Look.hairline).frame(height: 1)
            ScrollView {
                Group {
                    if let reply {
                        Text((try? AttributedString(markdown: reply, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(reply))
                    } else {
                        Text(loaded ? "No reply yet." : "Loading…").foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        }
        .task(id: "\(session.id)|\(session.last_activity ?? 0)") {  // refreshes when the chat moves on
            reply = try? await HailbackAPI.shared.lastReply(session.id)
            loaded = true
        }
    }
}

/// How long a chat has waited for you ("4m"), shown from one minute on; ticks once a minute.
struct WaitTime: View {
    let since: Date?
    var body: some View {
        if let t = since {
            TimelineView(.periodic(from: t, by: 60)) { ctx in
                if ctx.date.timeIntervalSince(t) >= 60 {
                    Text(WaitStats.short(ctx.date.timeIntervalSince(t))).font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary).fixedSize()
                        .help("Waiting for you since \(t.formatted(date: .omitted, time: .shortened))")
                }
            }.fixedSize()
        }
    }
}
