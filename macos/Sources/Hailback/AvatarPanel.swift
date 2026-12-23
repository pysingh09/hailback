import AppKit
import MetalKit

/// The floating window the avatar lives in: above other windows, on every Space, never takes the keyboard.
@MainActor
final class AvatarPanel: NSObject {
    static let shared = AvatarPanel()
    private static let side = 200.0
    private var panel: NSPanel?
    private var view: AvatarView?
    private var renderer: AvatarRenderer?
    private var mind = AvatarMind()
    private(set) var state = AvatarState()
    private var failed = false
    private var flagAt = 0.0
    private var timer: Timer?
    private var asking = false

    /// Shows or hides it, per the Show Avatar switch.
    func sync() {
        let on = UserDefaults.standard.bool(forKey: Prefs.showAvatar)
        if on, panel == nil, !failed { show() } else if !on, panel != nil { hide() }
        Self.setFlag(on && panel != nil)
    }

    /// While the avatar shows, ~/.config/hailback/avatar-on tells the Claude Code hook (tools/voice_hook.py) to ask
    /// Claude to set its expression; hidden, the file goes and the hook adds nothing.
    nonisolated static func setFlag(_ on: Bool) {
        let fm = FileManager.default, f = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback/avatar-on")
        guard on != fm.fileExists(atPath: f.path) else { return }
        if on {
            try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: f.path, contents: Data("Hailback: the avatar is on screen\n".utf8))
        } else { try? fm.removeItem(at: f) }
    }

    /// Asks the server what every Claude chat is doing, once a second while the avatar shows.
    private func poll() {
        guard !asking, view?.isPaused == false else { return }
        asking = true
        Task {
            let chats = (try? await HailbackAPI.shared.avatarChats()) ?? []  // server not answering: it rests
            asking = false
            update(chats)
        }
    }

    func update(_ chats: [AvatarChat]) {
        state = mind.update(chats, now: Date().timeIntervalSince1970)
        guard let renderer else { return }
        let now = Date().timeIntervalSince1970
        if now - flagAt > 300 {  // the hook ignores a flag older than 15 minutes (Hailback crashed)
            flagAt = now
            let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback/avatar-on")
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        }
        renderer.state = state
        let h = Calendar.current.component(.hour, from: Date())
        renderer.dim = h >= 20 || h < 7 ? 0.7 : 1
    }

    /// A click: Hailback, on the chat the avatar is reacting to.
    func open() {
        let chat = state.chat, hasWindow = NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
        NSApp.activate(ignoringOtherApps: true)
        if !hasWindow { NSWorkspace.shared.open(Bundle.main.bundleURL) }  // like clicking the Dock icon: makes the window
        guard let chat else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (hasWindow ? 0 : 0.6)) { NotificationCenter.default.post(name: .openChat, object: chat) }
    }

    @objc func close() { UserDefaults.standard.set(false, forKey: Prefs.showAvatar); sync() }
    @objc private func openFromMenu() { open() }

    var menu: NSMenu {
        let m = NSMenu()
        for (t, a) in [("Open Chat", #selector(openFromMenu)), ("Hide Avatar", #selector(close))] {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; m.addItem(i)
        }
        return m
    }

    private func show() {
        guard let r = AvatarRenderer.make() else { failed = true; Store.log("avatar: this Mac can't draw it (Metal)"); return }
        let s = Self.side, frame = NSRect(x: 0, y: 0, width: s, height: s)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .floating
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isExcludedFromWindowsMenu = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Avatar")
        let v = AvatarView(frame: frame, device: r.dev)
        v.colorPixelFormat = .bgra8Unorm; v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); v.layer?.isOpaque = false
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.delegate = r; v.preferredFramesPerSecond = 30; v.renderer = r
        p.contentView = v
        p.setFrameOrigin(origin()); p.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(occlusion), name: NSWindow.didChangeOcclusionStateNotification, object: p)
        r.state = state
        panel = p; view = v; renderer = r
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
    }

    private func hide() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        timer?.invalidate(); timer = nil
        view?.isPaused = true; view?.delegate = nil; panel?.orderOut(nil)
        panel = nil; view = nil; renderer = nil
    }

    /// Covered, or the screen is off: stop drawing.
    @objc private func occlusion() { if let panel { view?.isPaused = !panel.occlusionState.contains(.visible) } }

    /// Where you left it, if that's still on a screen; else the bottom right of the main one.
    private func origin() -> NSPoint {
        if let t = UserDefaults.standard.string(forKey: Prefs.avatarOrigin) {
            let o = NSPointFromString(t), mid = NSPoint(x: o.x + Self.side / 2, y: o.y + Self.side / 2)
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(mid) }) { return o }
        }
        let f = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: f.maxX - Self.side - 16, y: f.minY + 16)
    }
}

/// Drag to move, click to open, right-click for the menu, ✕ while the pointer is over it.
final class AvatarView: MTKView {
    weak var renderer: AvatarRenderer?
    private var from = NSPoint.zero, origin = NSPoint.zero, moved = false
    private lazy var closeButton: NSButton = {
        let b = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Hide avatar") ?? NSImage(), target: AvatarPanel.shared, action: #selector(AvatarPanel.close))
        b.isBordered = false; b.contentTintColor = .secondaryLabelColor; b.isHidden = true
        b.frame = NSRect(x: bounds.maxX - 30, y: bounds.maxY - 30, width: 22, height: 22)
        addSubview(b)
        return b
    }()

    private func screenPoint(_ e: NSEvent) -> NSPoint { window?.convertPoint(toScreen: e.locationInWindow) ?? .zero }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { from = screenPoint(e); origin = window?.frame.origin ?? .zero; moved = false }
    override func mouseDragged(with e: NSEvent) {
        let p = screenPoint(e)
        if hypot(p.x - from.x, p.y - from.y) > 3 { moved = true }
        guard moved else { return }
        window?.setFrameOrigin(NSPoint(x: origin.x + p.x - from.x, y: origin.y + p.y - from.y))
        if let r = renderer { r.swing = max(-0.5, min(0.5, r.swing - e.deltaX * 0.02)) }
    }
    override func mouseUp(with e: NSEvent) {
        if moved, let o = window?.frame.origin { UserDefaults.standard.set(NSStringFromPoint(o), forKey: Prefs.avatarOrigin) }
        else { AvatarPanel.shared.open() }
    }
    override func menu(for e: NSEvent) -> NSMenu? { AvatarPanel.shared.menu }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with e: NSEvent) { closeButton.isHidden = true }
}
