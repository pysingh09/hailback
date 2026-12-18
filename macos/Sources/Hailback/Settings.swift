import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// Settings keys, defaults and the quiet-hours rule.
enum Prefs {
    // general
    static let serverURL = "serverURL"
    static let hotkeyOn = "hotkeyOn"
    static let menuBar = "showMenuBar"
    static let dockBadge = "dockBadge"
    static let dockBounce = "dockBounce"
    static let refreshSec = "refreshSec"
    // chats
    static let showStrip = "showStrip"
    static let showIdle = "showIdle"
    static let showPlainTabs = "showPlainTabs"  // chats without a live terminal: plain Terminal tabs, Claude desktop
    static let sortOrder = "sortOrder"          // "activity" | "name"
    static let confirmEnd = "confirmEnd"
    static let defaultAgent = "defaultAgent"
    static let defaultFolder = "defaultFolder"  // "" = ask each time
    // notifications
    static let notifyNeeds = "notifyNeeds"
    static let notifyDone = "notifyDone"
    static let notifyFront = "notifyFront"      // also while Hailback is the front app
    static let needsSoundName = "needsSoundName"
    static let doneSoundName = "doneSoundName"
    static let quietOn = "quietOn"
    static let quietFrom = "quietFrom"          // hour 0-23
    static let quietTo = "quietTo"
    // terminal
    static let optionMeta = "optionAsMeta"
    static let copyOnSelect = "copyOnSelect"
    static let wheelSpeed = "wheelSpeed"        // 1, 2 or 3
    static let plainRefresh = "plainRefresh"    // seconds
    static let fullScreenHideToolbar = "fullScreenHideToolbar"
    static let showTools = "showTools"          // floating buttons over the terminal
    static let toolsX = "toolsX"                // where you dragged them (from the top-right corner)
    static let toolsY = "toolsY"
    static let toolsFolded = "toolsFolded"
    // voice (Listen)
    static let speechVoice = "speechVoice"      // voice identifier; "" = automatic (Australian female, natural)
    static let speechRate = "speechRate"        // 0...1, 0.5 = normal
    static let autoRead = "autoRead"            // read a reply aloud when Claude finishes
    static let autoReadLength = "autoReadLength"  // "short" (opening + any question) | "full"
    static let autoReadWhich = "autoReadWhich"  // "open" (the chat you're viewing) | "all"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            serverURL: "http://127.0.0.1:7788", hotkeyOn: true, menuBar: true, dockBadge: true, dockBounce: true, refreshSec: 2.0,
            showStrip: true, showIdle: true, showPlainTabs: false, sortOrder: "activity", confirmEnd: true, defaultAgent: "claude-code", defaultFolder: "",
            notifyNeeds: true, notifyDone: true, notifyFront: true, needsSoundName: "Glass", doneSoundName: "Hero",
            quietOn: false, quietFrom: 23, quietTo: 8,
            optionMeta: true, copyOnSelect: false, wheelSpeed: 1, plainRefresh: 1.0, fullScreenHideToolbar: true,
            speechVoice: "", speechRate: 0.5, autoRead: false, autoReadLength: "short", autoReadWhich: "all", showTools: true, toolsX: 0.0, toolsY: 0.0, toolsFolded: false,
            Theme.appearanceKey: "system", Theme.fontSizeKey: 14.0, Theme.blinkKey: false,
            Theme.fontNameKey: "", Theme.cursorShapeKey: "bar", Theme.customColorsKey: false, Theme.contrastKey: 5.0])
    }

    /// macOS only reads the full-screen toolbar setting when a window enters full screen. So a window brought back
    /// already in full screen at launch, or the setting changed while in full screen, leaves and re-enters it once.
    private static var reenter: NSWindow?

    static func refreshFullScreen(_ w: NSWindow? = nil) {
        guard let w = w ?? NSApp.windows.first(where: { $0.styleMask.contains(.fullScreen) }),
              w.styleMask.contains(.fullScreen), reenter == nil else { return }
        Store.log("full screen: re-entering so the toolbar setting applies")
        reenter = w
        w.toggleFullScreen(nil)
    }

    static func watchFullScreen() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, w === reenter else { return }
            reenter = nil
            w.toggleFullScreen(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let fs = NSApp.windows.first(where: { $0.styleMask.contains(.fullScreen) })
            if UserDefaults.standard.bool(forKey: fullScreenHideToolbar) { refreshFullScreen(fs) }
        }
    }

    static func inQuietHours(_ date: Date = Date()) -> Bool {
        let d = UserDefaults.standard
        guard d.bool(forKey: quietOn) else { return false }
        let h = Calendar.current.component(.hour, from: date), from = d.integer(forKey: quietFrom), to = d.integer(forKey: quietTo)
        return from == to ? false : from < to ? (h >= from && h < to) : (h >= from || h < to)
    }

    /// macOS system sounds you can pick for notifications.
    static let systemSounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop",
                               "Purr", "Sosumi", "Submarine", "Tink"]

    /// A notification sound by name: copied to ~/Library/Sounds once (where notifications look for it).
    static func soundFile(_ name: String) -> String {
        let file = "Hailback-\(name).aiff"
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds")
        let dst = dir.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: dst.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff"), to: dst)
        }
        return file
    }

    static func notifyTheme() { NotificationCenter.default.post(name: .themeChanged, object: nil) }
}

// MARK: - Settings window (⌘,)

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            ChatsTab().tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
            NotificationsTab().tabItem { Label("Notifications", systemImage: "bell.badge") }
            AppearanceTab().tabItem { Label("Appearance", systemImage: "paintpalette") }
            TerminalTab().tabItem { Label("Terminal", systemImage: "terminal") }
            VoiceTab().tabItem { Label("Voice", systemImage: "speaker.wave.2") }
        }
        .frame(width: 560, height: 600)
        .padding(.vertical, 4)
    }
}

private struct GeneralTab: View {
    @AppStorage(Prefs.serverURL) private var server = "http://127.0.0.1:7788"
    @AppStorage(Prefs.hotkeyOn) private var hotkeyOn = true
    @AppStorage(Prefs.menuBar) private var menuBar = true
    @AppStorage(Prefs.dockBadge) private var dockBadge = true
    @AppStorage(Prefs.dockBounce) private var dockBounce = true
    @AppStorage(Prefs.refreshSec) private var refresh = 2.0
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var note = ""

    var body: some View {
        Form {
            Section("Hailback server") {
                TextField("Address", text: $server).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Test connection") { test() }
                    Button("Use this computer") { server = "http://127.0.0.1:7788" }
                    Text(note).font(.caption).foregroundStyle(note.hasPrefix("OK") ? .green : .red)
                }
                Picker("Refresh the chat list every", selection: $refresh) {
                    Text("1 second").tag(1.0); Text("2 seconds").tag(2.0); Text("5 seconds").tag(5.0)
                }
            }
            Section("Startup and access") {
                Toggle("Open Hailback at login", isOn: $atLogin).onChange(of: atLogin) { _, on in setLogin(on) }
                Toggle("⌥Space brings Hailback forward (on the chat that needs you)", isOn: $hotkeyOn)
                    .onChange(of: hotkeyOn) { _, on in on ? HotKey.shared.register() : HotKey.shared.unregister() }
                Toggle("Show in the menu bar", isOn: $menuBar)
                Toggle("Dock icon shows how many chats need you", isOn: $dockBadge)
                Toggle("Dock icon bounces once when a chat starts needing you", isOn: $dockBounce)
            }
        }
        .formStyle(.grouped)
    }

    private func test() {
        note = "…"
        guard let u = URL(string: server.trimmingCharacters(in: .whitespaces) + "/api/ping") else { note = "Not a valid address"; return }
        Task {
            do {
                let (_, r) = try await URLSession.shared.data(from: u)
                note = (r as? HTTPURLResponse)?.statusCode == 200 ? "OK: connected" : "Answered \((r as? HTTPURLResponse)?.statusCode ?? 0)"
            } catch { note = "Can't reach it: \(error.localizedDescription)" }
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            note = ""
        } catch {
            note = "Couldn't change login item: \(error.localizedDescription)"
            atLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct ChatsTab: View {
    @AppStorage(Prefs.showStrip) private var showStrip = true
    @AppStorage(Prefs.showIdle) private var showIdle = true
    @AppStorage(Prefs.showPlainTabs) private var showPlainTabs = false
    @AppStorage(Prefs.sortOrder) private var sort = "activity"
    @AppStorage(Prefs.confirmEnd) private var confirmEnd = true
    @AppStorage(Prefs.defaultAgent) private var agent = "claude-code"
    @AppStorage(Prefs.defaultFolder) private var folder = ""
    @State private var agents: [(id: String, name: String)] = [("claude-code", "Claude Code")]

    var body: some View {
        Form {
            Section("List") {
                Toggle("Show chat tabs across the top", isOn: $showStrip)
                Toggle("Show idle chats", isOn: $showIdle)
                Toggle("Show chats without a live terminal", isOn: $showPlainTabs)
                    .help("Plain Terminal tabs and Claude desktop chats: Hailback can only show their text. Chats you start with New Chat always show.")
                Picker("Sort", selection: $sort) { Text("Most recent first").tag("activity"); Text("By name").tag("name") }
                Toggle("Ask before ending a chat", isOn: $confirmEnd)
            }
            Section("New Chat (⌘N)") {
                Picker("Agent", selection: $agent) { ForEach(agents, id: \.id) { Text($0.name).tag($0.id) } }
                HStack {
                    Text("Folder")
                    Spacer()
                    Text(folder.isEmpty ? "Ask each time" : (folder as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { pick() }
                    if !folder.isEmpty { Button("Ask each time") { folder = "" } }
                }
            }
        }
        .formStyle(.grouped)
        .task { await loadAgents() }
    }

    private func pick() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Use this folder"
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }

    private func loadAgents() async {
        guard let (data, _) = try? await URLSession.shared.data(from: HailbackAPI.shared.base.appendingPathComponent("api/agents")),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = j["agents"] as? [[String: Any]] else { return }
        let a = list.compactMap { d -> (String, String)? in
            guard let id = d["id"] as? String, let n = d["name"] as? String else { return nil }
            return (id, n)
        }
        if !a.isEmpty { agents = a.map { (id: $0.0, name: $0.1) } }
    }
}

private struct NotificationsTab: View {
    @AppStorage(Prefs.notifyNeeds) private var needs = true
    @AppStorage(Prefs.notifyDone) private var done = true
    @AppStorage(Prefs.notifyFront) private var front = true
    @AppStorage(Prefs.needsSoundName) private var needsSound = "Glass"
    @AppStorage(Prefs.doneSoundName) private var doneSound = "Hero"
    @AppStorage(Prefs.quietOn) private var quietOn = false
    @AppStorage(Prefs.quietFrom) private var quietFrom = 23
    @AppStorage(Prefs.quietTo) private var quietTo = 8

    var body: some View {
        Form {
            Section("When") {
                Toggle("A chat needs you (approval, question)", isOn: $needs)
                soundRow("Sound", $needsSound).disabled(!needs)
                Toggle("A chat finishes", isOn: $done)
                soundRow("Sound", $doneSound).disabled(!done)
                Toggle("Also while Hailback is in front (not for the chat you're looking at)", isOn: $front)
            }
            Section("Quiet hours") {
                Toggle("Banner without sound during quiet hours", isOn: $quietOn)
                if quietOn {
                    Picker("From", selection: $quietFrom) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } }
                    Picker("To", selection: $quietTo) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } }
                }
            }
            Section {
                Button("Banner style and permission in System Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func soundRow(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Picker(label, selection: value) { ForEach(Prefs.systemSounds, id: \.self) { Text($0).tag($0) } }
                .onChange(of: value.wrappedValue) { _, n in NSSound(named: NSSound.Name(n))?.play() }
            Button { NSSound(named: NSSound.Name(value.wrappedValue))?.play() } label: { Image(systemName: "play.fill") }
                .help("Play")
        }
    }
}

private struct AppearanceTab: View {
    @AppStorage(Theme.appearanceKey) private var appearance = "system"
    @AppStorage(Theme.fontSizeKey) private var fontSize = 14.0
    @AppStorage(Theme.fontNameKey) private var fontName = ""
    @AppStorage(Theme.cursorShapeKey) private var cursor = "bar"
    @AppStorage(Theme.contrastKey) private var contrast = 5.0
    @AppStorage(Theme.blinkKey) private var blink = false
    @AppStorage(Theme.customColorsKey) private var custom = false
    @AppStorage(Prefs.fullScreenHideToolbar) private var hideToolbar = true
    @State private var bg = Color(Theme.dark.bg)
    @State private var fg = Color(Theme.dark.fg)

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Theme", selection: $appearance) {
                    Text("Follow system").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, _ in NSApp.appearance = Theme.nsAppearance; Prefs.notifyTheme() }
                Toggle("Hide the toolbar in full screen (point at the top edge to show it)", isOn: $hideToolbar)
                    .onChange(of: hideToolbar) { _, _ in Prefs.refreshFullScreen() }
                Toggle("Own terminal colours", isOn: $custom).onChange(of: custom) { _, _ in save() }
                if custom {
                    ColorPicker("Background", selection: $bg, supportsOpacity: false).onChange(of: bg) { _, _ in save() }
                    ColorPicker("Text", selection: $fg, supportsOpacity: false).onChange(of: fg) { _, _ in save() }
                    Button("Back to the soft defaults") { custom = false; save() }
                } else {
                    Text("Soft, low-glare colours in both themes: no pure black or white.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Text and cursor") {
                Picker("Font", selection: $fontName) {
                    Text("System monospaced").tag("")
                    ForEach(Theme.monospacedFonts, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: fontName) { _, _ in Prefs.notifyTheme() }
                Stepper("Size: \(Int(fontSize)) pt", value: $fontSize, in: 9...24, step: 1)
                    .onChange(of: fontSize) { _, _ in Prefs.notifyTheme() }
                Picker("Cursor", selection: $cursor) { Text("Bar").tag("bar"); Text("Block").tag("block"); Text("Underline").tag("underline") }
                    .pickerStyle(.segmented)
                    .onChange(of: cursor) { _, _ in Prefs.notifyTheme() }
                Toggle("Blinking cursor", isOn: $blink).onChange(of: blink) { _, _ in Prefs.notifyTheme() }
                Picker("Minimum text contrast", selection: $contrast) {
                    Text("Off").tag(1.0); Text("4.5:1").tag(4.5); Text("5:1 (default)").tag(5.0); Text("7:1 (strongest)").tag(7.0)
                }
                .onChange(of: contrast) { _, _ in Prefs.notifyTheme() }
                .help("Faint text from any program is darkened (light mode) or lightened (dark mode) until it reads this clearly.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let p = Theme.isDark ? Theme.dark : Theme.light
            bg = Color(Theme.customColor(Theme.customBgKey) ?? p.bg)
            fg = Color(Theme.customColor(Theme.customFgKey) ?? p.fg)
        }
    }

    private func save() {
        Theme.setCustomColor(Theme.customBgKey, NSColor(bg))
        Theme.setCustomColor(Theme.customFgKey, NSColor(fg))
        Prefs.notifyTheme()
    }
}

private struct TerminalTab: View {
    @AppStorage(Prefs.optionMeta) private var optionMeta = true
    @AppStorage(Prefs.copyOnSelect) private var copyOnSelect = false
    @AppStorage(Prefs.wheelSpeed) private var wheelSpeed = 1
    @AppStorage(Prefs.plainRefresh) private var plainRefresh = 1.0
    @AppStorage(Prefs.showTools) private var showTools = true
    @AppStorage(Prefs.toolsX) private var toolsX = 0.0
    @AppStorage(Prefs.toolsY) private var toolsY = 0.0

    var body: some View {
        Form {
            Section("Floating buttons (dictate, paste, copy, listen)") {
                Toggle("Show floating buttons over the terminal", isOn: $showTools)
                HStack {
                    Text("Drag the grip to move them; the chevron folds them to one button.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Put Back") { toolsX = 0; toolsY = 0 }.disabled(toolsX == 0 && toolsY == 0)
                }
            }
            Section("Keys and mouse") {
                Toggle("Option key works as Meta (Alt) in the terminal", isOn: $optionMeta).onChange(of: optionMeta) { _, _ in Prefs.notifyTheme() }
                Toggle("Copy text when you select it", isOn: $copyOnSelect).onChange(of: copyOnSelect) { _, _ in Prefs.notifyTheme() }
                Picker("Scroll speed in full-screen apps (Claude Code)", selection: $wheelSpeed) {
                    Text("Normal").tag(1); Text("Fast").tag(2); Text("Faster").tag(3)
                }
            }
            Section("Plain Terminal tab chats") {
                Picker("Refresh their screen every", selection: $plainRefresh) {
                    Text("½ second").tag(0.5); Text("1 second").tag(1.0); Text("2 seconds").tag(2.0)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// ⌥Space from anywhere (Carbon hot key: no Accessibility permission needed).
final class HotKey {
    static let shared = HotKey()
    var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var installed = false

    func register() {
        guard ref == nil else { return }
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
                DispatchQueue.main.async { HotKey.shared.onPress?() }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        let id = EventHotKeyID(signature: OSType(0x48424B31), id: 1)  // "HBK1"
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

// MARK: - Voice (Listen: reads Claude's replies aloud)

private struct VoiceTab: View {
    @AppStorage(Prefs.speechVoice) private var voice = ""
    @AppStorage(Prefs.speechRate) private var rate = 0.5
    @State private var voices = Speaker.choices()
    @State private var natural: [String] = []
    @AppStorage(Prefs.autoRead) private var autoRead = false
    @AppStorage(Prefs.autoReadLength) private var autoLength = "short"
    @AppStorage(Prefs.autoReadWhich) private var autoWhich = "open"
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        Form {
            Section("Voice") {
                Picker("Voice", selection: $voice) {
                    Section("Natural (Kokoro, on this Mac)") {
                        ForEach(natural.isEmpty ? ["bf_emma"] : natural, id: \.self) { v in
                            Text(Speaker.kokoroLabel(v) + (v == "bf_emma" ? " (default)" : "")).tag(v == "bf_emma" ? "" : "kokoro:" + v)
                        }
                    }
                    Section("Mac voices") {
                        Text("Mac's System Voice (can be Siri)").tag("system")
                        ForEach(voices, id: \.identifier) { Text(Speaker.label($0)).tag($0.identifier) }
                    }
                }
                if !speaker.note.isEmpty { Text(speaker.note).font(.caption).foregroundStyle(.orange) }
                else if natural.isEmpty && (voice.isEmpty || voice.hasPrefix("kokoro:")) {
                    Text("The natural voice service isn't running on the Hailback computer, so the System Voice is used. Set it up with tools/kokoro_setup.sh (free, about 110 MB).")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Text("Speed")
                    Slider(value: $rate, in: 0.3...0.65) { Text("Speed") } minimumValueLabel: { Text("Slower") } maximumValueLabel: { Text("Faster") }
                        .labelsHidden()
                    Button("Normal") { rate = 0.5 }.disabled(abs(rate - 0.5) < 0.001)
                }
                HStack {
                    Spacer()
                    ListenButton(id: "voice-preview") {
                        "Hi, I'm the voice that reads Claude's replies to you. The tests passed, and the change is ready for you to look at."
                    }
                }
            }
            Section("Read replies aloud (⇧⌘L)") {
                Toggle("When Claude finishes, read its reply", isOn: Binding(get: { autoRead }, set: { Store.setAutoRead($0) }))
                Picker("What", selection: $autoLength) {
                    Text("The opening and any question").tag("short")
                    Text("The whole reply").tag("full")
                }.disabled(!autoRead)
                Picker("Chats", selection: $autoWhich) {
                    Text("The chat you're viewing").tag("open")
                    Text("All chats (says the chat's name first)").tag("all")
                }.disabled(!autoRead)
                Text("Replies that come in while one is being read wait their turn. Nothing is read while you dictate or in quiet hours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("Listen (⌘L, or the speaker button) reads Claude's latest reply in the open chat. In search (⌘F), any message can be read aloud.")
Text("All voices are free and run on your computer. Natural voices come from the Kokoro voice model (tools/kokoro_setup.sh). For a Siri voice, pick it in System Settings → Accessibility → Spoken Content → System voice, then choose “Mac's System Voice” here.")
                    .foregroundStyle(.secondary)
                Button("Open Spoken Content Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent")!)
                }
            }
            .font(.callout)
        }
        .formStyle(.grouped)
        .onAppear { voices = Speaker.choices() }
        .task { natural = await HailbackAPI.shared.ttsVoices() }
    }
}
