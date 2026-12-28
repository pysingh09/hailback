import AppKit
import SwiftTerm
import SwiftUI

/// A native terminal mirroring one chat's tmux pane, the same protocol as the web Terminal view:
/// GET /api/term/stream (hello, history, data, mode, end) in; /api/term/input, /resize and /wheel out.
final class TermController: NSObject, TerminalViewDelegate {
    let view: HailTerminalView
    private(set) var sid = ""  // the open chat
    private var vid = ""
    private var mode = "local"           // local: own scrollback; mouse / keys: the app in the pane scrolls itself
    private var streamTask: Task<Void, Never>?
    private var filter = QueryFilter()
    private var inBuf: [UInt8] = []
    private var sending = false
    private var resizeWork: DispatchWorkItem?
    private var wheelAcc: Double = 0
    private var wheelBusy = false
    var onStatus: ((String) -> Void)?

    override init() {
        view = HailTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.terminalDelegate = self
        view.controller = self
        view.allowMouseReporting = false  // clicks select text; only the wheel is passed on (see wheel())
        view.changeScrollback(5000)  // like the web view; SwiftTerm's default (500) cut most of tmux's history
        Theme.apply(to: view)
        // follow light/dark switches (system or Settings) and font changes
        NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            if let v = self?.view { Theme.apply(to: v) }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if let v = self?.view { Theme.apply(to: v) } }
        }
    }

    // MARK: stream

    func open(sid: String) {
        guard sid != self.sid else { return }
        close()
        self.sid = sid
        view.resetToInitialState()
        view.feed(text: "\u{1B}[2J\u{1B}[H")
        // connect once the view has its real size, so history and screen are captured at the same width
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.sid == sid, self.streamTask == nil else { return }
            self.connect(attempt: 0)
        }
    }

    func close() {
        streamTask?.cancel()
        streamTask = nil
        sid = ""; vid = ""; inBuf = []; filter = QueryFilter()
    }

    private func connect(attempt: Int) {
        let sid = self.sid
        Store.log("term \(sid.prefix(8)): connect attempt \(attempt)")
        let term = view.terminalDimensions
        let req = HailbackAPI.shared.termStreamRequest(sid: sid, cols: term.cols, rows: term.rows,
                                                       fg: Theme.hexColor(.fg), bg: Theme.hexColor(.bg))
        streamTask = Task { [weak self] in
            var ended = false
            do {
                let t0 = Date()
                let (bytes, resp) = try await HailbackAPI.shared.streamSession.bytes(for: req)
                Store.log("term \(sid.prefix(8)): answered \((resp as? HTTPURLResponse)?.statusCode ?? 0) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                    await MainActor.run { self?.onStatus?(h.statusCode == 404 ? "This chat has no terminal view (start it with New chat)." : "The server answered \(h.statusCode).") }
                    return
                }
                // one "event:" line then one "data:" line per event (the server never splits data); comments (": k")
                // are keep-alives. Read whole lines: per-byte reading stalled inside the app.
                var event = ""
                for try await l in bytes.lines {
                    if Task.isCancelled { return }
                    if l.hasPrefix("event:") {
                        event = l.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if l.hasPrefix("data:") {
                        let (e, d) = (event.isEmpty ? "message" : event, String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                        event = ""
                        if e == "end" { ended = true }
                        await MainActor.run { self?.handle(event: e, data: d, sid: sid) }
                    }
                }
                Store.log("term \(sid.prefix(8)): stream closed by the server")
            } catch {
                if Task.isCancelled { return }
                Store.log("term \(sid.prefix(8)): stream error \(error.localizedDescription)")
            }
            if !ended, !Task.isCancelled, attempt < 3 {  // dropped: try again shortly, like the web view
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 * (attempt + 1)))
                await MainActor.run { if let self, self.sid == sid { self.vid = ""; self.connect(attempt: attempt + 1) } }
            }
        }
    }

    private var fed = 0
    @MainActor private func handle(event: String, data: String, sid: String) {
        guard sid == self.sid else { Store.log("term: dropped \(event) for old chat"); return }
        if event != "data" || fed < 3 {
            Store.log("term \(sid.prefix(8)): \(event) \(data.count) chars, view \(Int(view.bounds.width))x\(Int(view.bounds.height)) dims \(view.terminalDimensions.cols)x\(view.terminalDimensions.rows)")
        }
        if event == "data" { fed += 1 }
        switch event {
        case "hello":
            let j = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
            vid = j["vid"] as? String ?? ""
            mode = j["mode"] as? String ?? "local"
            // the history comes next: start empty, or a reconnect would add it below the old copy
            filter = QueryFilter()
            view.resetToInitialState()
            view.scrollTo(row: .max)  // follow the latest line: a reset keeps "scrolled up" from the chat before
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

    // MARK: input (typed keys, paste) -> the pane, in order, one request at a time

    /// Types text into the pane as if typed, without pressing Enter (attached file paths). False when no chat is open.
    @discardableResult
    func type(_ text: String) -> Bool {
        guard !sid.isEmpty else { return false }
        inBuf.append(contentsOf: Array(text.utf8))
        flushInput()
        view.window?.makeFirstResponder(view)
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

    // MARK: wheel: the app in the pane scrolls itself (mouse / keys mode); else the terminal's own scrollback

    func wheel(_ e: NSEvent) -> Bool {
        guard mode != "local", !vid.isEmpty else { return false }
        let speed = Double(max(1, UserDefaults.standard.integer(forKey: Prefs.wheelSpeed)))
        let step = (e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 16 : e.scrollingDeltaY) * speed
        wheelAcc += step
        let lines = Int(wheelAcc.magnitude)
        guard lines >= 1, !wheelBusy else { return true }
        let up = wheelAcc > 0
        wheelAcc -= Double(up ? lines : -lines)
        let p = view.convert(e.locationInWindow, from: nil)
        let term = view.terminalDimensions
        let cw = max(1, view.bounds.width / CGFloat(max(1, term.cols))), ch = max(1, view.bounds.height / CGFloat(max(1, term.rows)))
        let col = max(1, min(term.cols, Int(p.x / cw) + 1)), row = max(1, min(term.rows, Int((view.bounds.height - p.y) / ch) + 1))
        wheelBusy = true
        let (sid, vid) = (self.sid, self.vid)
        Task { [weak self] in
            let r = try? await HailbackAPI.shared.post("api/term/wheel", ["sid": sid, "vid": vid, "dir": up ? "up" : "down",
                                                                           "lines": min(lines, 20), "col": col, "row": row])
            await MainActor.run {
                guard let self else { return }
                self.wheelBusy = false
                if let m = r?["mode"] as? String { self.mode = m }
            }
        }
        return true
    }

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
            if self.mode == "local" {
                // a shell keeps its own scrollback: take history and screen again at the new size, or lines
                // tmux moves between them while reflowing would be missing or doubled
                self.streamTask?.cancel(); self.streamTask = nil; self.vid = ""; self.filter = QueryFilter()
                self.view.resetToInitialState()
                self.connect(attempt: 0)
                return
            }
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

/// SwiftTerm's view. The wheel over it goes to the app in the pane when that app scrolls itself (an event
/// monitor, since the view's own scrollWheel can't be overridden).
final class HailTerminalView: TerminalView {
    weak var controller: TermController?
    private var monitor: Any?
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)  // inside SwiftUI a click doesn't focus the terminal by itself
        super.mouseDown(with: event)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window === self.window,
                      self.bounds.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
                return self.controller?.wheel(e) == true ? nil : e
            }
        }
    }
}

/// The terminal in SwiftUI. One controller is kept and switched between chats.
struct TerminalPane: NSViewRepresentable {
    let controller: TermController
    let sid: String

    func makeNSView(context: Context) -> HailTerminalView { controller.view }
    func updateNSView(_ v: HailTerminalView, context: Context) {
        guard controller.sid != sid else { return }
        controller.open(sid: sid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { v.window?.makeFirstResponder(v) }  // type at once
    }
}
