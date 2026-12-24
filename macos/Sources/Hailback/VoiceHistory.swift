import SwiftUI

/// What you said by voice and what Hailback answered (POST /api/voice/history), newest first. Kept by the server in
/// ~/.config/hailback/voice-history.jsonl, only while the switch in Settings is on.
struct VoiceHistoryView: View {
    private struct Entry: Identifiable { let id: Int; let when: Date; let heard, does, chat, answer: String }
    @State private var rows: [Entry] = []
    @State private var note = "Loading…"
    @State private var asking = false
    @State private var copied = ""

    var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text(note).foregroundStyle(Look.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(rows) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(r.when, format: .dateTime.day().month().hour().minute())
                            Text(r.does)
                            if !r.chat.isEmpty { Text(r.chat).lineLimit(1) }
                        }.font(.system(size: 11)).foregroundStyle(Look.muted)
                        if !r.heard.isEmpty { Text("“\(r.heard)”").foregroundStyle(Look.ink) }
                        if !r.answer.isEmpty { Text(r.answer).foregroundStyle(r.heard.isEmpty ? Look.ink : Look.muted) }
                    }
                    .textSelection(.enabled).padding(.vertical, 5)
                    .listRowBackground(Color.clear).listRowSeparatorTint(Look.hairline)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            }
            Rectangle().fill(Look.hairline).frame(height: 1)
            HStack {
                Text("Only on this Mac.").font(.system(size: 11)).foregroundStyle(Look.muted)
                Spacer()
                if !copied.isEmpty { Text(copied).font(.system(size: 11)).foregroundStyle(Look.muted) }
                Button("Copy Latest") { copy(latest, "Copied the latest conversation") }.disabled(rows.isEmpty)
                    .help("The last things you said and what it answered, up to the last pause of 3 minutes or more")
                Button("Copy All") { copy(rows, "Copied everything") }.disabled(rows.isEmpty)
                Button("Refresh") { load() }
                Button("Clear…", role: .destructive) { asking = true }.disabled(rows.isEmpty)
            }.padding(10).buttonStyle(LookButton())
        }
        .frame(minWidth: 460, minHeight: 360)
        .background(Look.surface, ignoresSafeAreaEdges: []).background(WindowLook())
        .toolbarBackground(Look.surface, for: .windowToolbar).toolbarBackground(.visible, for: .windowToolbar)
        .onAppear { load() }
        .confirmationDialog("Delete the whole voice history?", isPresented: $asking) {
            Button("Delete", role: .destructive) {
                Task { _ = try? await HailbackAPI.shared.post("api/voice/clear-history", [:]); load() }
            }
        }
    }

    /// The newest entries (rows are newest first), back to the first gap of 3 minutes.
    private var latest: [Entry] {
        var out: [Entry] = []
        for r in rows {
            if let last = out.last, last.when.timeIntervalSince(r.when) >= 180 { break }
            out.append(r)
        }
        return out
    }

    /// As plain text, oldest first, to paste into a chat.
    private func copy(_ list: [Entry], _ done: String) {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm:ss"
        let text = list.reversed().map { r in
            var lines = [f.string(from: r.when) + (r.chat.isEmpty ? "" : " · \(r.chat)")]
            if !r.heard.isEmpty { lines.append("Me (as heard): \(r.heard)") }
            if !r.answer.isEmpty || !r.heard.isEmpty { lines.append("Hailback (\(r.does)): \(r.answer.isEmpty ? "no words" : r.answer)") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = done
        Task { try? await Task.sleep(for: .seconds(3)); copied = "" }
    }

    private func load() {
        Task {
            guard let r = try? await HailbackAPI.shared.post("api/voice/history", [:]), let list = r["history"] as? [[String: Any]] else {
                note = "Hailback's server didn't answer."; return
            }
            rows = list.enumerated().map { i, e in
                Entry(id: i, when: Date(timeIntervalSince1970: e["ts"] as? Double ?? 0), heard: e["heard"] as? String ?? "",
                      does: e["do"] as? String ?? "", chat: e["chat"] as? String ?? "", answer: e["answer"] as? String ?? "")
            }
            note = "Nothing yet. Turn on “Keep a voice history” in Settings, then hold ⌥` and talk."
        }
    }
}
