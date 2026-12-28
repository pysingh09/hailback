import AppKit
import SwiftTerm
import SwiftUI

/// A chat in a plain Terminal tab (not tmux): Terminal.app only gives Hailback the tab's text, so this shows that
/// screen, refreshed every second (GET /api/screen), with a reply line that types into the tab (POST /api/send).
final class ScreenController: NSObject, TerminalViewDelegate {
    let view: TerminalView
    private var sid = ""
    private var tty = ""
    private var timer: Timer?
    private var last = ""
    private var lastCols = 0
    var onStatus: ((String) -> Void)?

    override init() {
        view = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.terminalDelegate = self
        view.allowMouseReporting = false
        Theme.apply(to: view)
        // follow light/dark switches (system or Settings) and font changes
        NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            if let v = self?.view { Theme.apply(to: v) }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if let v = self?.view { Theme.apply(to: v) } }
        }
    }

    func open(sid: String, tty: String) {
        guard sid != self.sid else { return }
        self.sid = sid; self.tty = tty; last = ""
        view.resetToInitialState()
        timer?.invalidate()
        refresh()
        let every = max(0.5, UserDefaults.standard.double(forKey: Prefs.plainRefresh))
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func close() { timer?.invalidate(); timer = nil; sid = "" }

    private func refresh() {
        let sid = self.sid
        guard !sid.isEmpty else { return }
        var c = URLComponents(url: HailbackAPI.shared.base.appendingPathComponent("api/screen"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "sid", value: sid)]
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: c.url!),
                  let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            let text = (j["ansi"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (j["text"] as? String ?? "")
            let cols = j["cols"] as? Int ?? 0
            await MainActor.run {
                guard let self, self.sid == sid, text != self.last else { return }
                self.last = text
                self.lastCols = cols
                self.render(text, cols: cols)
            }
        }
    }

    /// Draws the tab's text: blank lines at the ends trimmed, only the last screenful, no wrapping (the tab's own
    /// line breaks), from the top-left of a cleared screen. Redrawn whenever the view's size changes.
    private func render(_ text: String, cols: Int) {
        fit(cols: cols, text: text)
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        while let l = lines.first, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        let rows = max(1, view.terminalDimensions.rows)
        if lines.count > rows { lines = Array(lines.suffix(rows)) }
        view.feed(text: "\u{1B}[0m\u{1B}[?7l\u{1B}[3J\u{1B}[2J\u{1B}[H" + lines.joined(separator: "\r\n"))
    }

    /// Shows the tab at its own width: the font shrinks so its columns fit the pane (between 8 and 13 pt).
    private func fit(cols: Int, text: String) {
        let n = cols > 0 ? cols : max(40, text.split(separator: "\n").map(\.count).max() ?? 80)
        let probe = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let cw = ("M" as NSString).size(withAttributes: [.font: probe]).width / 13  // per point  // width per point of font size
        let size = max(8, min(Theme.fontSize, floor((view.bounds.width - 16) / (CGFloat(n) * cw) * 2) / 2))
        if abs(view.font.pointSize - size) > 0.01 { view.font = Theme.font(size: size) }
    }

    /// Types a reply into the tab and presses Enter (the same as the web app's reply box).
    func send(_ text: String) {
        let (tty, sid) = (self.tty, self.sid)
        Task { [weak self] in
            let r = try? await HailbackAPI.shared.post("api/send", ["tty": tty, "text": text])
            await MainActor.run {
                guard let self, self.sid == sid else { return }
                self.onStatus?((r?["ok"] as? Bool) == true ? "" : "Not sent: \(r?["error"] as? String ?? "no answer from the server")")
                self.refresh()
            }
        }
    }

    // read-only view: keys typed into it aren't sent (use the reply line)
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        let t = last
        guard !t.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.render(t, cols: self?.lastCols ?? 0) }
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let u = URL(string: link) { NSWorkspace.shared.open(u) }
    }
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

struct ScreenPane: View {
    let controller: ScreenController
    let session: Session
    @State private var reply = ""

    var body: some View {
        VStack(spacing: 0) {
            ScreenView(controller: controller, session: session)
            HStack(spacing: 8) {
                TextField("Reply to \(session.title) (Enter sends)", text: $reply)
                    .modifier(LookField())
                    .onSubmit { send() }
                Button("Send") { send() }.buttonStyle(LookButton(main: true)).disabled(reply.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(8)
            Text("Plain Terminal tab: its live text, refreshed live. Chats you start with New Chat get the full terminal.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 6)
        }
        .background(Look.surface)
    }

    private func send() {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        controller.send(t)
        reply = ""
    }
}

private struct ScreenView: NSViewRepresentable {
    let controller: ScreenController
    let session: Session
    func makeNSView(context: Context) -> TerminalView { controller.view }
    func updateNSView(_ v: TerminalView, context: Context) { controller.open(sid: session.id, tty: session.tty ?? "") }
}
