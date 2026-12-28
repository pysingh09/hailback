import AppKit
import SwiftUI

/// Dragging over several messages in the Desk selects them, as in other chat apps; ⌘C copies them. Shift-click selects up to
/// a message. Inside one message you select words as usual.
@MainActor
final class DeskSelect: ObservableObject {
    @Published private(set) var picked: Set<Int> = []
    private var rows: [Int: Row] = [:], anchor: Int?, monitor: Any?, follow: Timer?
    var pointer: () -> (at: NSPoint, down: Bool) = { (NSEvent.mouseLocation, NSEvent.pressedMouseButtons & 1 == 1) }  // a check puts its own here
    private struct Row { weak var view: NSView? }

    fileprivate func add(_ id: Int, _ v: NSView) { rows[id] = Row(view: v) }
    func clear() { if !picked.isEmpty { picked = [] }; follow?.invalidate(); follow = nil }

    private let watched = NSHashTable<NSWindow>.weakObjects()
    func watch(_ w: NSWindow) {
        watched.add(w)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            guard let self, let w = e.window, self.watched.contains(w) else { return e }
            return MainActor.assumeIsolated { self.down(e, w) } ? nil : e
        }
    }
    /// True: the click was only for selecting.
    private func down(_ e: NSEvent, _ panel: NSWindow) -> Bool {
        let hit = row(at: e.locationInWindow, nearest: false)
        if e.modifierFlags.contains(.shift), let a = anchor, let hit, rows[a]?.view != nil { pick(a, hit); panel.makeFirstResponder(nil); return true }
        guard hit != nil || !inButtons(e) else { return false }  // the Copy button under the box needs what's selected
        clear(); anchor = hit
        guard let start = hit else { return false }
        // text keeps the mouse to itself while you drag over it, so the pointer is looked at instead
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self, weak panel] t in
            MainActor.assumeIsolated {
                guard let self, let panel, self.pointer().down else {
                    t.invalidate()
                    if let self, !self.picked.isEmpty { panel?.makeFirstResponder(nil) }  // the words selected on the way are let go
                    return
                }
                let p = panel.convertPoint(fromScreen: self.pointer().at)
                self.scroll(start, p)
                if let now = self.row(at: p, nearest: true), now != start || !self.picked.isEmpty { self.pick(start, now) }
            }
        }
        follow = t; RunLoop.main.add(t, forMode: .common)
        return false
    }
    private func inButtons(_ e: NSEvent) -> Bool {
        guard let v = rows.values.compactMap(\.view).first?.enclosingScrollView else { return false }
        return e.locationInWindow.y < v.convert(v.bounds, to: nil).minY
    }
    private func pick(_ a: Int, _ b: Int) {
        // between the two on the screen: a task moves to where its last news is, so the numbers aren't in order
        func y(_ id: Int) -> CGFloat? { rows[id]?.view.flatMap { $0.window == nil ? nil : $0.convert($0.bounds, to: nil).midY } }
        guard let from = y(a), let to = y(b) else { return }
        let ids = Set(rows.keys.filter { id in y(id).map { min(from, to)...max(from, to) ~= $0 } == true })
        if ids != picked { picked = ids }
    }
    private func row(at p: NSPoint, nearest: Bool) -> Int? {
        let all = rows.compactMap { id, r -> (id: Int, frame: NSRect)? in
            guard let v = r.view, v.window != nil else { return nil }
            if !nearest, let s = v.enclosingScrollView, !s.convert(s.bounds, to: nil).contains(p) { return nil }  // scrolled out of sight
            return (id, v.convert(v.bounds, to: nil))
        }
        if let hit = all.first(where: { $0.frame.minY...$0.frame.maxY ~= p.y }) { return hit.id }
        guard nearest else { return nil }
        return all.min { abs($0.frame.midY - p.y) - $0.frame.height / 2 < abs($1.frame.midY - p.y) - $1.frame.height / 2 }?.id
    }
    /// Past the top or bottom edge, it scrolls on.
    private func scroll(_ id: Int, _ p: NSPoint) {
        guard let s = rows[id]?.view?.enclosingScrollView, let doc = s.documentView else { return }
        let f = s.convert(s.bounds, to: nil), over = p.y > f.maxY ? p.y - f.maxY : p.y < f.minY ? p.y - f.minY : 0
        guard over != 0 else { return }
        let clip = s.contentView, step = max(-24, min(24, over / 2)) * (doc.isFlipped ? -1 : 1)
        let y = max(0, min(doc.frame.height - clip.bounds.height, clip.bounds.origin.y + step))
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y)); s.reflectScrolledClipView(clip)
    }
}

/// Lies behind one message: says where it is, and keeps a drag that starts beside its words from moving the Desk.
struct DeskRow: NSViewRepresentable {
    let id: Int, select: DeskSelect
    func makeNSView(context: Context) -> NSView { let v = Under(); select.add(id, v); return v }
    func updateNSView(_ v: NSView, context: Context) { select.add(id, v) }
    private final class Under: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
    }
}
