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
    /// While you talk with Hailback it shows that conversation: it listens, thinks and speaks, and stays put.
    var talk: AvatarMood? { didSet { if talk != oldValue { show(state) } } }
    var onMove: (() -> Void)?
    // What goes with it (AvatarBar): every answer of the server, every frame with the pointer, and when it's hidden
    var onChats: (([AvatarChat]) -> Void)?, onTick: ((NSPoint) -> Void)?, onHide: (() -> Void)?
    /// The pointer is on the figure, and it takes the click.
    private(set) var over = false
    var dragging: Bool { view?.dragging == true }
    /// The figure itself, on the screen.
    var figure: NSRect? { place.map { AvatarLook.figure.offsetBy(dx: $0.minX, dy: $0.minY) } }
    static var dodges: Bool { UserDefaults.standard.bool(forKey: Prefs.avatarDodges) }
    /// Where it is, for the conversation panel to open beside it; nil when it isn't on screen.
    var place: NSRect? { panel.flatMap { p in p.isVisible ? NSRect(x: dodge.home.x - Self.side / 2, y: dodge.home.y - Self.side / 2, width: Self.side, height: Self.side) : nil } }
    private func show(_ s: AvatarState) {
        var s = s
        if let talk { s.mood = talk; s.feeling = nil; s.strength = 0 }
        renderer?.state = s
    }
    /// Another look was picked: draw it anew.
    func restyle() { if panel != nil { hide(); show() } }
    private(set) var dodge = AvatarDodge(home: .zero)
    /// Where the pointer is, and whether ⌥ is down (the checks put their own here).
    var pointer: () -> (NSPoint, Bool) = { (NSEvent.mouseLocation, NSEvent.modifierFlags.contains(.option)) }

    /// It's in the Desk's window now, so not here as well.
    var elsewhere = false { didSet { if elsewhere != oldValue { sync() } } }

    /// Shows or hides it, per the Show Avatar switch.
    func sync() {
        let on = UserDefaults.standard.bool(forKey: Prefs.showAvatar) && !elsewhere
        if on, panel == nil, !failed { show() } else if !on, panel != nil { hide() }
        Self.setFlag(elsewhere || (on && panel != nil))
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

    static func touchFlag() {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hailback/avatar-on")
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
    }

    /// Asks the server what every Claude chat is doing, once a second while the avatar shows.
    private func poll() {
        guard !asking, view?.isPaused == false else { return }
        asking = true
        Task {
            let chats = try? await HailbackAPI.shared.avatarChats()
            asking = false
            update(chats ?? [])  // server not answering: it rests
            if let chats, panel != nil { onChats?(chats) }
        }
    }

    func update(_ chats: [AvatarChat]) {
        state = mind.update(chats, now: Date().timeIntervalSince1970)
        guard let renderer else { return }
        let now = Date().timeIntervalSince1970
        if now - flagAt > 300 {  // the hook ignores a flag older than 15 minutes (Hailback crashed)
            flagAt = now
            Self.touchFlag()
        }
        show(state)
        let h = Calendar.current.component(.hour, from: Date())
        renderer.dim = h >= 20 || h < 7 ? 0.7 : 1
    }

    /// Every frame. It stays where you put it and takes clicks on the figure only; what's around it lets them through.
    /// With "moves out of the pointer's way" on, clicks go through all of it, unless you hold ⌥ to grab it.
    private func frame(_ dt: Double) {
        guard let panel, let view, let renderer else { return }
        let (m, option) = pointer(), dodges = Self.dodges, half = Self.side / 2
        let held = view.pressed || (dodges ? option && panel.frame.contains(m) : AvatarLook.figure.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY).contains(m))
        over = held
        if panel.ignoresMouseEvents == held { panel.ignoresMouseEvents = !held }
        view.showClose(held && option)
        defer { onTick?(m) }
        if view.pressed { return }  // you're dragging it
        guard let area = NSScreen.screens.first(where: { $0.frame.contains(dodge.home) })?.visibleFrame else {  // that screen is gone
            let o = origin(); dodge.settle(at: NSPoint(x: o.x + half, y: o.y + half)); return
        }
        // ⌥ anywhere keeps it from running away while you reach for it
        dodge.step(dt, pointer: m, held: option && dodges, area: area, still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                   on: talk == nil && dodges)
        let o = NSPoint(x: dodge.pos.x - half, y: dodge.pos.y - half)
        if o != panel.frame.origin { panel.setFrameOrigin(o) }
        if abs(panel.alphaValue - dodge.alpha) > 0.004 { panel.alphaValue = dodge.alpha }
        renderer.pop = dodge.pop
        if dodge.moving { renderer.swing = max(-0.3, min(0.3, dodge.vel.x * 0.0003)) }  // leans into it
        let fps = dodge.moving ? 60 : 30
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
    }

    /// You dropped it here: remember the place.
    func dropped() {
        guard let f = panel?.frame else { return }
        dodge.settle(at: NSPoint(x: f.midX, y: f.midY))
        UserDefaults.standard.set(NSStringFromPoint(f.origin), forKey: Prefs.avatarOrigin)
        onMove?()
    }

    /// A double-click: Hailback, on the chat the avatar is reacting to.
    func open() { open(state.chat) }
    func open(_ chat: String?) {
        let hasWindow = NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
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
        p.ignoresMouseEvents = true
        p.setFrameOrigin(origin()); dodge = AvatarDodge(home: NSPoint(x: p.frame.midX, y: p.frame.midY)); p.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(occlusion), name: NSWindow.didChangeOcclusionStateNotification, object: p)
        r.state = state; r.day = Self.isDay(p)
        r.onFrame = { [weak self] dt in MainActor.assumeIsolated { self?.frame(dt) } }
        panel = p; view = v; renderer = r
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
    }

    /// The app's theme (Auto follows the Mac), so the avatar suits it.
    static func isDay(_ w: NSWindow) -> Bool { w.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua }

    private func hide() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        timer?.invalidate(); timer = nil
        view?.isPaused = true; view?.delegate = nil; panel?.orderOut(nil)
        panel = nil; view = nil; renderer = nil; over = false; onHide?()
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

/// Press and hold to talk (voice control), drag to move, double-click to open, right-click for the menu; ✕ to hide shows while you hold ⌥.
/// A click makes it hop. When it moves out of the pointer's way, hold ⌥ for all of this.
final class AvatarView: MTKView {
    weak var renderer: AvatarRenderer?
    private var from = NSPoint.zero, origin = NSPoint.zero, moved = false
    private(set) var pressed = false
    var dragging: Bool { pressed && moved }
    private lazy var closeButton: NSButton = {
        let b = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Hide avatar") ?? NSImage(), target: AvatarPanel.shared, action: #selector(AvatarPanel.close))
        b.isBordered = false; b.contentTintColor = .secondaryLabelColor; b.isHidden = true
        b.frame = NSRect(x: bounds.maxX - 30, y: bounds.maxY - 30, width: 22, height: 22)
        addSubview(b)
        return b
    }()

    private func screenPoint(_ e: NSEvent) -> NSPoint { window?.convertPoint(toScreen: e.locationInWindow) ?? .zero }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let w = window { renderer?.day = AvatarPanel.isDay(w) }
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    private var talking = false
    override func mouseDown(with e: NSEvent) {
        from = screenPoint(e); origin = window?.frame.origin ?? .zero; moved = false; pressed = true; presses += 1
        guard VoiceControl.on, e.clickCount == 1 else { return }
        let me = presses
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in  // held still: talk, like the key
            guard let self, self.pressed, !self.moved, self.presses == me else { return }
            self.talking = true; VoiceControl.shared.press()
        }
    }
    private var presses = 0
    override func mouseDragged(with e: NSEvent) {
        let p = screenPoint(e)
        if hypot(p.x - from.x, p.y - from.y) > 3 { moved = true }
        guard moved else { return }
        if talking { talking = false; VoiceControl.shared.cancel() }  // moving it, not talking
        window?.setFrameOrigin(NSPoint(x: origin.x + p.x - from.x, y: origin.y + p.y - from.y))
        if let r = renderer { r.swing = max(-0.5, min(0.5, r.swing - e.deltaX * 0.02)) }
    }
    override func mouseUp(with e: NSEvent) {
        pressed = false
        if talking { talking = false; VoiceControl.shared.release(); return }
        if moved { AvatarPanel.shared.dropped() } else if e.clickCount == 2 { AvatarPanel.shared.open() } else { renderer?.jump() }
    }
    override func menu(for e: NSEvent) -> NSMenu? { AvatarPanel.shared.menu }
    func showClose(_ on: Bool) { if closeButton.isHidden == on { closeButton.isHidden = !on } }
}
