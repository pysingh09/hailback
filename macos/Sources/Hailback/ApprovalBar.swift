import SwiftUI

/// Buttons for what a chat is asking, so you can answer without finding the right key: the menu on screen
/// (POST /api/screen-choose), a question's options or a permission prompt (POST /api/key with the option number).
struct ApprovalBar: View {
    let session: Session
    @State private var busy = false
    @State private var note = ""

    var body: some View {
        if let pt = session.pending_tool, session.needsYou, let content = buttons(pt) {
            VStack(alignment: .leading, spacing: 6) {
                Text(content.title).font(.callout.weight(.semibold)).lineLimit(3)
                if let d = content.detail { Text(d).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2) }
                ScrollView(.horizontal, showsIndicators: false) {  // long option lists scroll on a phone
                    HStack(spacing: 6) {
                        ForEach(0..<content.options.count, id: \.self) { i in optionButton(content.options[i], number: i + 1) }
                    }
                }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.red) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
        }
    }

    private func optionButton(_ o: Opt, number: Int) -> some View {
        let b = Button(o.label) { answer(o.action) }.buttonStyle(.bordered).tint(o.tint).disabled(busy)
        return Group {
            if number <= 9 { b.keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command).help("⌘\(number)") }
            else { b }
        }
    }

    private enum Action { case choose(Int), key(Int) }
    private struct Opt { let label: String; let action: Action; var tint: Color? = nil }
    private struct Content { let title: String; let detail: String?; let options: [Opt] }

    private func buttons(_ pt: PendingTool) -> Content? {
        if let m = pt.screen_menu, !m.options.isEmpty {
            let title = (session.starting == true ? "Asking before it starts: " : "") + (m.question ?? "Menu in the tab")
            return Content(title: title, detail: nil, options: m.options.enumerated().map { Opt(label: $1, action: .choose($0)) })
        }
        if let q = pt.questions?.first, pt.questions?.count == 1, q.multi != true, !q.options.isEmpty {
            return Content(title: q.question, detail: nil, options: q.options.enumerated().map { Opt(label: $1.label, action: .key($0 + 1)) })
        }
        if pt.name != nil {
            return Content(title: "Wants permission to run:", detail: pt.brief,
                           options: [Opt(label: "Yes", action: .key(1), tint: .green),
                                     Opt(label: "Yes, don't ask again", action: .key(2)),
                                     Opt(label: "No", action: .key(3), tint: .red)])
        }
        return nil
    }

    private func answer(_ a: Action) {
        busy = true; note = ""
        Task {
            let r: [String: Any]?
            switch a {
            case .choose(let i): r = try? await HailbackAPI.shared.post("api/screen-choose", ["sid": session.id, "index": i])
            case .key(let n): r = try? await HailbackAPI.shared.post("api/key", ["sid": session.id, "key": String(n)])
            }
            busy = false
            if (r?["ok"] as? Bool) != true { note = "Not answered: \(r?["error"] as? String ?? "no answer from the server")" }
        }
    }
}
