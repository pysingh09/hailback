import SwiftUI

/// Search across chats (⌘F): your messages and Claude's replies in every chat, running or not. A result in a
/// running chat opens its tab; any message can be read in full and listened to.
struct SearchView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SearchChat] = []
    @State private var picked: Pick?
    @State private var busy = false
    @State private var note = ""
    @FocusState private var focused: Bool

    struct Pick: Hashable { let chat: SearchChat; let hit: SearchChat.Hit }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search all chats", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($focused)
                    .onSubmit { openPicked() }
                if busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            HSplitView {
                list.frame(minWidth: 320, idealWidth: 380)
                detail.frame(minWidth: 320)
            }
        }
        .frame(minWidth: 860, idealWidth: 960, minHeight: 520, idealHeight: 620)
        .onAppear { focused = true }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; picked = nil; note = ""; return }
            try? await Task.sleep(nanoseconds: 250_000_000)  // wait for you to stop typing
            if Task.isCancelled { return }
            busy = true
            defer { busy = false }
            do {
                let r = try await HailbackAPI.shared.search(q)
                if Task.isCancelled { return }
                results = r
                note = r.isEmpty ? "Nothing found for “\(q)”." : ""
                if let c = r.first, let h = c.hits.first { picked = Pick(chat: c, hit: h) } else { picked = nil }
            } catch {
                note = "Search failed: \(error.localizedDescription)"
            }
        }
    }

    private var list: some View {
        List(selection: $picked) {
            if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
            ForEach(results) { c in
                Section {
                    ForEach(c.hits, id: \.self) { h in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: h.role == "you" ? "person.fill" : "sparkle")
                                .foregroundStyle(h.role == "you" ? Color.secondary : Color.orange).frame(width: 14)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(highlight(h.snippet)).lineLimit(3)
                                Text(when(h.ts)).font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                        .tag(Pick(chat: c, hit: h))
                    }
                    if c.count > c.hits.count {
                        Text("and \(c.count - c.hits.count) more in this chat").font(.caption).foregroundStyle(.tertiary)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text(c.title).lineLimit(1)
                        if c.open {
                            Text("open").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.green.opacity(0.2), in: Capsule())
                        }
                        Spacer()
                        Text(folder(c.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
            }
        }
        .contextMenu(forSelectionType: Pick.self, menu: { _ in }) { sel in  // double-click or Return opens the chat
            if let p = sel.first { picked = p; openPicked() }
        }
    }

    @ViewBuilder private var detail: some View {
        if let p = picked {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.hit.role == "you" ? "You" : "Claude").font(.headline)
                        Text("\(p.chat.title) · \(when(p.hit.ts))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    ListenButton(id: "search:\(p.chat.id):\(p.hit.ts)") { p.hit.text }
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.hit.text, forType: .string) } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    if p.chat.open {
                        Button { openPicked() } label: { Label("Open Chat", systemImage: "arrow.up.forward.square") }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(12)
                Divider()
                ScrollView {
                    Text(markdown(p.hit.text)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                if !p.chat.open {
                    Text("This chat isn't running, so it can't open as a tab.").font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.bottom, 8)
                }
            }
        } else {
            ContentUnavailableView("Search your chats", systemImage: "text.magnifyingglass",
                                   description: Text("Finds what you wrote and what Claude replied, in every chat, open or not."))
        }
    }

    private func openPicked() {
        guard let p = picked, p.chat.open, store.sessions.contains(where: { $0.id == p.chat.id }) else { return }
        store.selected = p.chat.id
        dismiss()
    }

    private func highlight(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return a }
        var from = a.startIndex
        while from < a.endIndex, let r = a[from...].range(of: q, options: .caseInsensitive) {
            a[r].font = .body.bold()
            a[r].backgroundColor = .yellow.opacity(0.35)
            from = r.upperBound
        }
        return a
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private func folder(_ cwd: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
    }

    private func when(_ ts: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: ts) ?? ISO8601DateFormatter().date(from: ts) else { return "" }
        return d.formatted(.relative(presentation: .named))
    }
}
