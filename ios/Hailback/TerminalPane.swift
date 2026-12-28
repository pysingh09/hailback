import SwiftTerm
import SwiftUI
import UIKit

/// A native terminal mirroring one chat's tmux pane, the same protocol as the Mac app and the web Terminal view:
/// GET /api/term/stream (hello, history, data, mode, end) in; /api/term/input, /resize and /wheel out.
/// SwiftTerm's keyboard bar above the keyboard has Esc, Ctrl, Tab and the arrow keys.
/// The terminal, whose keyboard opens only from the ⌨ button: tapping the screen to scroll or read
/// doesn't throw the keyboard over it. Typing normally goes through the message bar.
final class PhoneTerminalView: TerminalView {
    var keyboardAllowed = false
    var onKeyboard: ((Bool) -> Void)?
    override var canBecomeFirstResponder: Bool { keyboardAllowed }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onKeyboard?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        keyboardAllowed = false
        let ok = super.resignFirstResponder()
        onKeyboard?(false)
        return ok
    }
}

final class TermController: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
    let view: PhoneTerminalView
    private(set) var sid = ""
    private var vid = ""
    private var mode = "local"      // local: own scrollback; mouse / keys: the app in the pane scrolls itself
    private var streamTask: Task<Void, Never>?
    private var filter = QueryFilter()
    private var inBuf: [UInt8] = []
    private var sending = false
    private var resizeWork: DispatchWorkItem?
    private var panLast: CGFloat = 0
    private var wheelBusy = false
    var onStatus: ((String) -> Void)?

    override init() {
        view = PhoneTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        super.init()
        view.terminalDelegate = self
        view.allowMouseReporting = false
        view.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        PhoneTheme.apply(to: view)
        // a vertical drag scrolls the app in the pane when it scrolls itself (mouse / keys mode)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    func open(sid: String) {
        guard sid != self.sid else { return }
        close()
        self.sid = sid
        view.resetToInitialState()
        view.feed(text: "\u{1B}[2J\u{1B}[H")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.sid == sid, self.streamTask == nil else { return }
            self.connect(attempt: 0)
        }
    }

    /// The app left the screen: stop streaming (no network or drawing in the background); `reconnect()` resumes.
    func pause() {
        streamTask?.cancel()
        streamTask = nil
    }

    func close() {
        streamTask?.cancel()
        streamTask = nil
        sid = ""; vid = ""; inBuf = []; filter = QueryFilter()
    }

    private func connect(attempt: Int) {
        let sid = self.sid
        let t = view.terminalDimensions
        let req = HailbackAPI.shared.termStreamRequest(sid: sid, cols: t.cols, rows: t.rows)
        streamTask = Task { [weak self] in
            var ended = false, connected = false
            do {
                let (bytes, resp) = try await HailbackAPI.shared.streamSession.bytes(for: req)
                if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                    await MainActor.run { self?.onStatus?(h.statusCode == 404 ? "This chat has no terminal view (start it with New chat)." : "The server answered \(h.statusCode).") }
                    return
                }
                var event = ""
                for try await l in bytes.lines {
                    if Task.isCancelled { return }
                    if l.hasPrefix("event:") {
                        event = l.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if l.hasPrefix("data:") {
                        let (e, d) = (event.isEmpty ? "message" : event, String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                        event = ""
                        if e == "end" { ended = true }
                        if e == "hello" { connected = true }
                        await MainActor.run { self?.handle(event: e, data: d, sid: sid) }
                    }
                }
            } catch {
                if Task.isCancelled { return }
            }
            if ended || Task.isCancelled { return }
            let tries = connected ? 0 : attempt  // it worked for a while: count again from zero
            if tries < 5 {  // dropped (Wi-Fi blip): reconnect, waiting longer each time, at most 5 tries in a row
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 * (tries + 1)))
                await MainActor.run { if let self, self.sid == sid { self.vid = ""; self.reconnect(attempt: tries + 1) } }
            } else {
                await MainActor.run { self?.onStatus?("Lost the connection to the terminal. Go back and open the chat again.") }
            }
        }
    }

    /// Takes history and screen again (after a drop, a resize of a shell, or coming back to the app).
    func reconnect(attempt: Int = 0) {
        guard !sid.isEmpty else { return }
        streamTask?.cancel(); streamTask = nil; vid = ""; filter = QueryFilter()
        view.resetToInitialState()
        connect(attempt: attempt)
    }

    @MainActor private func handle(event: String, data: String, sid: String) {
        guard sid == self.sid else { return }
        switch event {
        case "hello":
            let j = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
            vid = j["vid"] as? String ?? ""
            mode = j["mode"] as? String ?? "local"
            onStatus?("")
            flushInput()
        case "history":
            if let d = Data(base64Encoded: data), !d.isEmpty {
                view.feed(byteArray: ArraySlice(filter.filter([UInt8](d))))
                view.feed(text: String(repeating: "\r\n", count: view.terminalDimensions.rows))
            }
        case "data":
            if let d = Data(base64Encoded: data) { view.feed(byteArray: ArraySlice(filter.filter([UInt8](d)))) }
        case "mode":
            let j = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
            mode = j["mode"] as? String ?? mode
        case "end":
            let j = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
            vid = ""
            view.feed(text: "\r\n\u{1B}[2m· \(j["reason"] as? String ?? "chat ended")\u{1B}[0m\r\n")
        default: break
        }
    }

    // MARK: message bar helpers

    /// Opens the terminal's own keyboard (keys go straight into the chat, with Esc/Ctrl/arrows above it).
    func showKeyboard() {
        view.keyboardAllowed = true
        _ = view.becomeFirstResponder()
    }

    func hideKeyboard() { _ = view.resignFirstResponder() }

    /// The text on screen right now, without trailing blank lines.
    func screenText() -> String {
        var lines = view.visibleRowsText(0..<view.terminalDimensions.rows)
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    // MARK: input -> the pane, in order, one request at a time

    @discardableResult
    func type(_ text: String) -> Bool {
        guard !sid.isEmpty else { return false }
        inBuf.append(contentsOf: Array(text.utf8))
        flushInput()
        return true
    }

    private func flushInput() {
        guard !sending, !vid.isEmpty, !inBuf.isEmpty else { return }
        let chunk = Array(inBuf.prefix(32768))
        inBuf.removeFirst(chunk.count)
        sending = true
        let (sid, vid) = (self.sid, self.vid)
        Task { [weak self] in
            let r = try? await HailbackAPI.shared.post("api/term/input", ["sid": sid, "vid": vid, "data": Data(chunk).base64EncodedString()])
            await MainActor.run {
                guard let self else { return }
                self.sending = false
                if (r?["ok"] as? Bool) != true { self.onStatus?("Not typed: \(r?["error"] as? String ?? "no answer from the server")") }
                self.flushInput()
            }
        }
    }

    // MARK: drag -> wheel when the pane's app scrolls itself

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard mode != "local", !vid.isEmpty else { return }
        let y = g.translation(in: view).y
        if g.state == .began { panLast = 0 }
        let ch = max(8, view.bounds.height / CGFloat(max(1, view.terminalDimensions.rows)))
        let lines = Int((y - panLast) / ch)
        guard lines != 0, !wheelBusy else { return }
        panLast += CGFloat(lines) * ch
        wheelBusy = true
        let (sid, vid) = (self.sid, self.vid)
        Task { [weak self] in
            let r = try? await HailbackAPI.shared.post("api/term/wheel", ["sid": sid, "vid": vid, "dir": lines > 0 ? "up" : "down",
                                                                           "lines": min(abs(lines), 20), "col": 1, "row": 1])
            await MainActor.run {
                self?.wheelBusy = false
                if let m = r?["mode"] as? String { self?.mode = m }
            }
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !sid.isEmpty else { return }
        inBuf.append(contentsOf: data)
        flushInput()
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard !sid.isEmpty else { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.vid.isEmpty else { return }
            if self.mode == "local" { self.reconnect(); return }
            let (sid, vid) = (self.sid, self.vid)
            Task { try? await HailbackAPI.shared.post("api/term/resize", ["sid": sid, "vid": vid, "cols": newCols, "rows": newRows]) }
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let u = URL(string: link) { UIApplication.shared.open(u) }
    }
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        UIPasteboard.general.string = String(decoding: content, as: UTF8.self)
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// The terminal in SwiftUI. One controller is kept and switched between chats.
struct TerminalPane: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme  // redraws the pane when the phone switches light / dark
    let controller: TermController
    let sid: String

    func makeUIView(context: Context) -> TerminalView { controller.view }
    func updateUIView(_ v: TerminalView, context: Context) {
        PhoneTheme.apply(to: v, dark: scheme == .dark)
        guard controller.sid != sid else { return }
        controller.open(sid: sid)
    }
}

/// The Mac app's terminal colours (macos/Sources/Hailback/Theme.swift), following the phone's light/dark setting.
enum PhoneTheme {
    static func apply(to v: TerminalView, dark: Bool = UITraitCollection.current.userInterfaceStyle == .dark) {
        v.nativeBackgroundColor = dark ? hex(0x07080A) : hex(0xFFFFFF)
        v.nativeForegroundColor = dark ? hex(0xCDCDCD) : hex(0x1A1A1A)
        v.caretColor = dark ? hex(0xF4F4F6) : hex(0x1757AC)
        v.selectedTextBackgroundColor = dark ? hex(0x1D3A4E) : hex(0xCCE3FD)
        let ansi: [UInt32] = dark
            ? [0x242728, 0xFF6161, 0x59D499, 0xFFC533, 0x57C1FF, 0xC792EA, 0x5FD3D3, 0xCDCDCD,
               0x6A6B6C, 0xFF8A8A, 0x86E3B5, 0xFFD670, 0x8AD4FF, 0xD9B0F2, 0x8FE3E3, 0xF4F4F6]
            : [0x383838, 0xA42528, 0x006C10, 0x794C02, 0x1757AC, 0x5437B8, 0x1A6B76, 0x6B6B6B,
               0x515151, 0xB62E30, 0x007B14, 0x895902, 0x1B64BE, 0x6042CD, 0x217A86, 0x6B6B6B]
        v.installColors(ansi.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 0xFF), green8: UInt16($0 >> 8 & 0xFF), blue8: UInt16($0 & 0xFF)) })
    }

    private static func hex(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
