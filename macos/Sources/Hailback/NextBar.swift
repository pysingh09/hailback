import SwiftUI

/// "Next: <chat>" under the tabs: the chat ⌘J goes to, why it's waiting and for how long, and for a plain
/// permission prompt Yes / No right here, so a quick approval doesn't take you out of the chat you're in.
/// Settings → Chats turns it off.
struct NextBar: View {
    @EnvironmentObject var store: Store
    let session: Session
    @State private var busy = false
    @State private var note = ""

    var body: some View {
        let s = session
        let others = store.waitingQueue.filter { $0.id != s.id && $0.id != store.selected }
        HStack(spacing: 8) {
            Circle().fill(s.needsYou ? Color.orange : Color.blue).frame(width: 7, height: 7)
            Text("Next:").foregroundStyle(.secondary)
            (Text((s.folder as NSString).lastPathComponent + " · ").foregroundColor(.secondary) + Text(s.title).bold())
                .lineLimit(1)
            Text(reason).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            WaitTime(since: store.waitingSince[s.id])
            Spacer(minLength: 8)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.red).lineLimit(1) }
            if simplePermission {
                Button("Yes") { answer("1") }.tint(.green).disabled(busy).help("Allow it, without opening the chat")
                Button("No") { answer("3") }.tint(.red).disabled(busy).help("Refuse it, without opening the chat")
            }
            Button("Open") { store.selected = s.id }.help("Open this chat (⌘J)")
            if !others.isEmpty {
                Menu("+\(others.count)") {
                    ForEach(others) { o in Button(o.title + " — " + (o.needsYou ? (o.state == "approval" ? "approval" : "question") : "finished")) { store.selected = o.id } }
                }
                .menuStyle(.borderlessButton).fixedSize().help("Others waiting on you")
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(s.needsYou ? Color.orange.opacity(0.08) : Color.blue.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
    }

    /// A permission prompt with the usual Yes / Yes, don't ask again / No (not a menu or a question).
    private var simplePermission: Bool {
        guard session.state == "approval", let pt = session.pending_tool else { return false }
        return pt.name != nil && pt.screen_menu == nil && (pt.questions ?? []).isEmpty
    }

    private var reason: String {
        let s = session
        if s.state == "approval" {
            if let b = s.pending_tool?.brief, !b.isEmpty { return "wants to run " + b }
            return "wants your approval"
        }
        if s.needsYou { return "is asking you" }
        return "finished"
    }

    private func answer(_ key: String) {
        busy = true; note = ""
        Task {
            let r = try? await HailbackAPI.shared.post("api/key", ["sid": session.id, "key": key])
            busy = false
            if (r?["ok"] as? Bool) != true { note = "Not answered: \(r?["error"] as? String ?? "no answer")" }
            else { store.refresh() }
        }
    }
}
