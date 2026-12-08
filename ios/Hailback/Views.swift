import SwiftUI

/// First run: pair with a link made on the Mac (Hailback → Settings → Paired devices).
struct PairView: View {
    @EnvironmentObject var store: Store
    @State private var link = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("On the Mac, open Hailback in the browser (http://127.0.0.1:7788) → Settings → Paired devices. Enter the HTTPS address this iPhone can reach (for example your Wi-Fi address), create a link, and copy it. It works once, within five minutes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Pairing link") {
                    TextField("https://…/pair#…", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
                    PasteButton(payloadType: String.self) { s in if let s = s.first { link = s } }
                }
                Section {
                    Button { busy = true; Task { await store.pair(link: link); busy = false } } label: {
                        HStack { Text("Pair this iPhone"); if busy { Spacer(); ProgressView() } }
                    }
                    .disabled(link.isEmpty || busy)
                    if let e = store.error { Text(e).font(.callout).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Hailback")
        }
    }
}

struct ChatListView: View {
    @EnvironmentObject var store: Store
    @State private var settings = false

    var body: some View {
        NavigationStack {
            List {
                if let e = store.error { Text(e).font(.callout).foregroundStyle(.red) }
                section("Needs you", store.needsYou)
                section("Working", store.working)
                section("Idle", store.idle)
            }
            .navigationTitle("Chats")
            .navigationDestination(for: String.self) { sid in ChatView(sid: sid) }
            .refreshable { store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ConnectionChip(conn: store.conn) { settings = true } }
                ToolbarItem { Button { settings = true } label: { Image(systemName: "gearshape") } }
            }
            .sheet(isPresented: $settings) { SettingsView() }
            #if DEBUG
            .onAppear { if UserDefaults.standard.bool(forKey: "hbAccessLogin") { settings = true } }  // simulator testing
            #endif
            .overlay {
                if store.sessions.isEmpty && store.error == nil { ContentUnavailableView("No chats", systemImage: "terminal") }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ list: [Session]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list) { s in
                    NavigationLink(value: s.id) {
                        HStack(spacing: 10) {
                            Circle().fill(s.needsYou ? Color.orange : s.working ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).lineLimit(1)
                                Text(s.hasTerminal ? s.folder : "Terminal tab · " + s.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if s.needsYou {
                                Spacer()
                                Text(s.state == "approval" ? "approve" : "you").font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange)).foregroundStyle(.white)
                            }
                        }
                    }
                    .swipeActions {
                        Button("End", role: .destructive) { store.end(s.id) }
                    }
                }
            }
        }
    }
}

/// One chat: the live terminal (New chat chats) or, for plain Terminal tabs, a reply box.
struct ChatView: View {
    @EnvironmentObject var store: Store
    let sid: String
    @State private var renaming = false
    @State private var newName = ""
    @State private var ending = false
    @State private var reply = ""

    private var session: Session? {
        store.sessions.first { $0.id == (store.selected ?? sid) } ?? store.sessions.first { $0.id == sid }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let s = session {
                ApprovalBar(session: s)
                if s.hasTerminal {
                    TerminalPane(controller: store.terminal, sid: s.id)
                } else {
                    ContentUnavailableView("No live view", systemImage: "rectangle.on.rectangle.slash",
                                           description: Text("This chat is in a plain Terminal tab. Chats started with New Chat on the Mac open as a live terminal here."))
                    HStack {
                        TextField("Reply", text: $reply, axis: .vertical).textFieldStyle(.roundedBorder)
                        Button("Send") {
                            let t = reply
                            Task { if await store.send(s, t) { reply = "" } }
                        }
                        .disabled(reply.isEmpty)
                    }
                    .padding(10)
                }
                if !store.status.isEmpty {
                    Text(store.status).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4)
                }
            } else {
                ContentUnavailableView("Chat ended", systemImage: "terminal")
            }
        }
        .navigationTitle(session?.title ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(session?.title ?? "Chat").font(.headline).lineLimit(1)
                    ConnectionLine(conn: store.conn)
                }
            }
            ToolbarItem {
                Menu {
                    Button { newName = session?.title ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                    Button { store.terminal.reconnect() } label: { Label("Reload terminal", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { ending = true } label: { Label("End Chat", systemImage: "xmark.circle") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("Rename chat", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { store.rename(sid, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Leave it empty to use the tab's own title again.") }
        .confirmationDialog("End \(session?.title ?? "this chat")?", isPresented: $ending, titleVisibility: .visible) {
            Button("End Chat", role: .destructive) { store.end(sid) }
        } message: { Text("This stops the agent and closes its Terminal tab.") }
        .onAppear { store.selected = sid; store.status = "" }
        .onDisappear { store.terminal.close(); store.selected = nil }
        .onChange(of: store.active) { _, on in if on { store.terminal.reconnect() } }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var login: URL?  // Cloudflare sign-in; presented here, not from inside the list (it redraws)

    var body: some View {
        NavigationStack {
            Form {
                ConnectionSection(conn: store.conn, login: $login)
                Section {
                    Button("Unpair this iPhone", role: .destructive) { store.unpair(); dismiss() }
                }
                Section("Chats") {
                    Toggle("Show idle chats", isOn: $store.showIdle)
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .sheet(item: $login) { u in AccessLoginView(url: u) { store.conn.adoptWebCookies($0) } }
    }
}

/// Wi-Fi / Tailscale / Cloudflare / Offline, at the top of the chat list. Tap for the details in Settings.
struct ConnectionChip: View {
    @ObservedObject var conn: Connection
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            Label(conn.label, systemImage: conn.icon)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(conn.color.opacity(0.15)))
                .foregroundStyle(conn.color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Connection: \(conn.label)")
    }
}

/// The same, small, under a chat's title.
struct ConnectionLine: View {
    @ObservedObject var conn: Connection
    var body: some View {
        Label(conn.label, systemImage: conn.icon).font(.caption2).foregroundStyle(conn.color).labelStyle(.titleAndIcon)
    }
}

/// Settings → Connection: each address of the Mac, best first, and which one is in use.
struct ConnectionSection: View {
    @ObservedObject var conn: Connection
    @Binding var login: URL?

    var body: some View {
        Section {
            LabeledContent("Using") {
                Label(conn.label, systemImage: conn.icon).foregroundStyle(conn.color)
            }
            ForEach(conn.routes.isEmpty ? [ServerAddress(name: "Paired address", url: HailbackAPI.shared.base.absoluteString)] : conn.routes) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name)
                        Text(URL(string: r.url)?.host ?? r.url).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    switch conn.status[r.url] ?? .unknown {
                    case .ok: Image(systemName: conn.current == r ? "checkmark.circle.fill" : "checkmark.circle").foregroundStyle(.green)
                    case .signIn: Button("Sign in") { login = URL(string: r.url) }.buttonStyle(.bordered).controlSize(.small)
                    case .unreachable: Text("Not reachable").font(.caption).foregroundStyle(.secondary)
                    case .unknown: Text("Not tried").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button { Task { await conn.refreshRoutes(); await conn.choose() } } label: {
                HStack { Text("Check again"); if conn.checking { Spacer(); ProgressView() } }
            }
            .disabled(conn.checking)
        } header: { Text("Connection") } footer: {
            Text("Wi-Fi is used whenever the iPhone can reach the Mac directly; otherwise Tailscale, then Cloudflare. Cloudflare needs a one-time sign-in (the same as in Safari).")
        }
        #if DEBUG
        .task {
            guard UserDefaults.standard.bool(forKey: "hbAccessLogin") else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if let r = conn.routes.last { login = URL(string: r.url) }
        }
        #endif
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }
