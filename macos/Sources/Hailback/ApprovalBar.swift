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
                if let d = content.detail { Text(d).font(.callout.monospaced()).foregroundStyle(Look.ink).lineLimit(8).textSelection(.enabled) }
                ScrollView(.horizontal, showsIndicators: false) {  // long option lists scroll on a phone
                    HStack(spacing: 6) {
                        ForEach(0..<content.options.count, id: \.self) { i in optionButton(content.options[i], number: i + 1) }
                    }
                }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Look.bad) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.card)
            .overlay(alignment: .leading) { Rectangle().fill(Look.needsDot).frame(width: 2) }
            .overlay(alignment: .bottom) { Rectangle().fill(Look.hairline).frame(height: 1) }
        }
    }

    private func optionButton(_ o: Opt, number: Int) -> some View {
        let b = Button { answer(o.action) } label: {
            #if os(macOS)
            HStack(spacing: 6) { Text(o.label); if number <= 9 { Text("⌘\(number)").font(.system(size: 10.5)).opacity(0.55) } }
            #else
            Text(o.label)
            #endif
        }.buttonStyle(LookButton(main: o.main)).disabled(busy)
        return Group {
            if number <= 9 { b.keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command).help("⌘\(number)") }
            else { b }
        }
    }

    private enum Action { case choose(Int), key(Int) }
    private struct Opt { let label: String; let action: Action; var main = false }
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
                           options: [Opt(label: "Yes", action: .key(1), main: true)]
                               + (pt.second == "" ? [] : [Opt(label: pt.second ?? "Yes, don't ask again", action: .key(2))])
                               + [Opt(label: "No", action: .key(3))])
        }
        return nil
    }

    private func answer(_ a: Action) {
        busy = true; note = ""
        Task {
            let r: [String: Any]?
            switch a {
            case .choose(let i): r = try? await HailbackAPI.shared.post("api/screen-choose", ["sid": session.id, "index": i, "print": session.pending_print ?? ""])
            case .key(let n): r = try? await HailbackAPI.shared.post("api/key", ["sid": session.id, "key": String(n), "print": session.pending_print ?? ""])
            }
            busy = false
            if (r?["ok"] as? Bool) != true { note = r?["error"] as? String == "changed" ? "It's asking something else now: check and answer again" : "Not answered: \(r?["error"] as? String ?? "no answer from the server")" }
        }
    }
}
