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
    static let showAvatar = "showAvatar"        // the floating avatar of your Claude chats
    static let deskTasks = "deskTasks"          // what you asked for on the Desk that isn't done yet
    static let deskFollows = "deskFollows"      // what you sent from the Desk, until you've seen what came of it
    static let deskOrder = "deskOrder"          // how the Desk's list of chats is sorted
    static let deskHeard = "deskHeard"          // marks of what the Desk has read out, so it isn't said twice
    static let desk = "desk"                    // the Desk window; off until you turn it on
    static let voiceControl = "voiceControl"    // hold ⌥` to talk; off until you turn it on
    static let voiceTalk = "voiceTalk"          // the microphone opens again after each answer
    static let voiceHistory = "voiceHistory"      // off; what you said by voice and what it answered, see VoiceHistory
    static let recordOpenChat = "recordOpenChat"  // off; see OpenChatLog
    static let deskSize = "deskSize"            // the size you dragged its card to; 0 is automatic
    static let deskSpot = "deskSpot"            // where you dragged its card to; none is beside the avatar
    static let avatarOrigin = "avatarOrigin"    // where you dragged it
    static let avatarDodges = "avatarDodges"    // it keeps out of the pointer's way
    static let avatarNews = "avatarNews"        // updates of your chats above it
    static let dockBadge = "dockBadge"
    static let dockBounce = "dockBounce"
    static let refreshSec = "refreshSec"
    // chats
    static let showStrip = "showStrip"
    static let showIdle = "showIdle"
    static let showPlainTabs = "showPlainTabs"  // chats without a live terminal: plain Terminal tabs, Claude desktop
    static let sortOrder = "sortOrder"          // "activity" | "name"
    static let confirmEnd = "confirmEnd"
    static let nextBar = "nextBar"              // the Next bar: the next chat waiting on you, answer it without switching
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
    static let healthAlerts = "healthAlerts"    // "critical" | "all" | "off"
    // terminal
    static let optionMeta = "optionAsMeta"
    static let copyOnSelect = "copyOnSelect"
    static let wheelSpeed = "wheelSpeed"        // 1, 2 or 3
    static let plainRefresh = "plainRefresh"    // seconds
    static let fullScreenHideToolbar = "fullScreenHideToolbar"
    // voice (Listen)
    static let speechVoice = "speechVoice"      // voice identifier; "" = automatic (Australian female, natural)
    static let speechRate = "speechRate"        // 0...1, 0.5 = normal
    static let autoRead = "autoRead"            // read a reply aloud when Claude finishes
    static let autoReadLength = "autoReadLength"  // "short" (opening + any question) | "full"
    static let autoReadWhich = "autoReadWhich"  // "open" (the chat you're viewing) | "all"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            serverURL: "http://127.0.0.1:7788", hotkeyOn: true, voiceTalk: true, menuBar: true, showAvatar: false, avatarDodges: false, avatarNews: true, dockBadge: true, dockBounce: true, refreshSec: 2.0,
            showStrip: true, nextBar: true, showIdle: true, showPlainTabs: false, sortOrder: "activity", confirmEnd: true, defaultAgent: "claude-code", defaultFolder: "",
            notifyNeeds: true, notifyDone: true, notifyFront: true, needsSoundName: "Glass", doneSoundName: "Hero",
            quietOn: false, quietFrom: 23, quietTo: 8, healthAlerts: "critical",
            optionMeta: true, copyOnSelect: false, wheelSpeed: 1, plainRefresh: 1.0, fullScreenHideToolbar: true,
            speechVoice: "", speechRate: 0.5, autoRead: false, autoReadLength: "short", autoReadWhich: "all",
            Theme.appearanceKey: "system", Theme.fontSizeKey: 14.0])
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
    private enum Tab: String, CaseIterable {
        case general = "General", chats = "Chats", notifications = "Notifications", appearance = "Appearance", terminal = "Terminal", voice = "Voice"
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .chats: return "bubble.left.and.bubble.right"
            case .notifications: return "bell"
            case .appearance: return "circle.lefthalf.filled"
            case .terminal: return "terminal"
            case .voice: return "speaker.wave.2"
            }
        }
    }
    @State private var tab = Tab.general

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Tab.allCases, id: \.self) { item($0) }
                Spacer()
            }
            .padding(10).frame(width: 170)
            Rectangle().fill(Look.hairline).frame(width: 1)
            Group {
                switch tab {
                case .general: GeneralTab()
                case .chats: ChatsTab()
                case .notifications: NotificationsTab()
                case .appearance: AppearanceTab()
                case .terminal: TerminalTab()
                case .voice: VoiceTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 740, height: 600)
        .background(Look.surface, ignoresSafeAreaEdges: [])  // never over the title bar and its buttons
        .background(WindowLook())
        .toolbarBackground(Look.surface, for: .windowToolbar).toolbarBackground(.visible, for: .windowToolbar)
    }

    private func item(_ t: Tab) -> some View {
        Button { tab = t } label: {
            HStack(spacing: 9) {
                Image(systemName: t.icon).font(.system(size: 13)).frame(width: 18)
                Text(t.rawValue)
                Spacer(minLength: 0)
            }
            .foregroundStyle(tab == t ? Look.ink : Look.muted)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Look.row, style: .continuous).fill(tab == t ? Look.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(tab == t ? .isSelected : [])
    }
}

private struct GeneralTab: View {
    @AppStorage(Prefs.serverURL) private var server = "http://127.0.0.1:7788"
    @AppStorage(Prefs.hotkeyOn) private var hotkeyOn = true
    @AppStorage(Prefs.desk) private var desk = false
    @AppStorage(Prefs.voiceControl) private var voiceControl = false
    @State private var talkKeyTaken = false
    @AppStorage(Prefs.voiceTalk) private var voiceTalk = true
    @AppStorage(Prefs.voiceHistory) private var voiceHistory = false
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.menuBar) private var menuBar = true
    @AppStorage(Prefs.showAvatar) private var showAvatar = false
    @AppStorage(AvatarLook.key) private var avatarLook = AvatarLook.buddy
    @AppStorage(Prefs.avatarDodges) private var avatarDodges = false
    @AppStorage(Prefs.avatarNews) private var avatarNews = true
    @AppStorage(Prefs.dockBadge) private var dockBadge = true
    @AppStorage(Prefs.dockBounce) private var dockBounce = true
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var note = ""

    var body: some View {
        Page {
            Card("Hailback server") {
                HStack(spacing: 12) { Text("Address"); TextField("Address", text: $server).labelsHidden().modifier(LookField()) }
                HStack {
                    Button("Test connection") { test() }
                    Button("Use this computer") { server = "http://127.0.0.1:7788" }
                    Text(note).font(.caption).foregroundStyle(note.hasPrefix("OK") ? Look.works : Look.bad)
                }
            }
            Card("Startup and access") {
                Toggle("Open Hailback at login", isOn: $atLogin).onChange(of: atLogin) { _, on in setLogin(on) }
                Toggle("⌥Space brings Hailback forward (on the chat that needs you)", isOn: $hotkeyOn)
                    .onChange(of: hotkeyOn) { _, on in if on { HotKey.shared.register() } else { HotKey.shared.unregister() } }
                Toggle("Talk to Hailback with ⌥`", isOn: $voiceControl)
                    .onChange(of: voiceControl) { _, _ in talkKeyTaken = !VoiceControl.shared.sync() }
                    .help("Tap the key (above Tab) and say what you want in any chat, or hold it while you speak. Your words become text on this Mac; the text, and what your open chats are about, go to Claude through your own Claude Code login. With the avatar on, you can also press and hold it, or point at it and click Talk.")
                if talkKeyTaken { Text("Another app is using ⌥`, so Hailback can't.").font(.caption).foregroundStyle(Look.bad) }
                Toggle("Keep the conversation going", isOn: $voiceTalk).disabled(!voiceControl)
                    .help("After each answer the microphone opens again, so you can just reply, and with the natural voice you can talk over an answer to stop it. It closes when you say you're done, after about a minute of silence (it asks first), or when you tap the key. Off: it is on only while you hold the key.")
                HStack(spacing: 12) {
                    Text("Keep a voice history on this Mac").frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                    Button("Show…") { openWindow(id: "voice-history") }
                    Toggle("Keep a voice history on this Mac", isOn: $voiceHistory).toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .disabled(!voiceControl)
                }
                .help("Saves what it heard and what it answered as text, so you can see what went wrong. Never sound, and never the command of an approval. The newest 1,000 entries.")
                Toggle("Show in the menu bar", isOn: $menuBar)
                Toggle("Desk: what needs you, beside the avatar (⌘D)", isOn: $desk)
                    .help("One card at a time for what needs you. While it's open, Claude sums up each finished answer, on your plan.")
                Toggle("Show the avatar", isOn: $showAvatar)
                    .help("A small floating figure that shows what all your Claude chats are doing and how it feels. Point at it for New Chat, Talk, reading replies aloud and Open Hailback. Press and hold it to talk, drag it anywhere, double-click to open the chat it's reacting to.")
                Picker("Avatar look", selection: $avatarLook) { ForEach(AvatarLook.names.indices, id: \.self) { Text(AvatarLook.names[$0]).tag($0) } }
                    .disabled(!showAvatar).onChange(of: avatarLook) { _, _ in AvatarPanel.shared.restyle() }
                Toggle("Show chat updates with the avatar", isOn: $avatarNews).disabled(!showAvatar)
                    .help("Above the avatar: chats that need you and chats that just finished, with their latest message. Point at one to reply or dismiss it. The names and last lines of your chats are visible over other apps.")
                Toggle("Avatar moves out of the pointer's way", isOn: $avatarDodges).disabled(!showAvatar)
                    .help("It fades as the pointer passes and slides aside if you stay. Clicks go through it; hold ⌥ to use it. Off: it stays where you put it, and only the figure takes clicks.")
                Toggle("Dock icon shows how many chats need you", isOn: $dockBadge)
                Toggle("Dock icon bounces once when a chat starts needing you", isOn: $dockBounce)
            }
        }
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
    @AppStorage(Prefs.nextBar) private var nextBar = true
    @AppStorage(Prefs.defaultAgent) private var agent = "claude-code"
    @AppStorage(Prefs.defaultFolder) private var folder = ""
    @State private var agents: [(id: String, name: String)] = [("claude-code", "Claude Code")]

    var body: some View {
        Page {
            Card("List") {
                Toggle("Show chat tabs across the top", isOn: $showStrip)
                Toggle("Show the next chat waiting on you, under the tabs", isOn: $nextBar)
                    .help("A slim bar with the chat ⌘J goes to next. Answer its permission prompt there (Yes / No) without leaving the chat you're in.")
                Toggle("Show idle chats", isOn: $showIdle)
                Toggle("Show chats without a live terminal", isOn: $showPlainTabs)
                    .help("Plain Terminal tabs and Claude desktop chats: Hailback can only show their text. Chats you start with New Chat always show.")
                Row("Sort") { Segments(pick: $sort, choices: [("activity", "Most recent"), ("name", "Name")]) }
                Toggle("Ask before ending a chat", isOn: $confirmEnd)
            }
            Card("New Chat (⌘N)") {
                Row("Agent") { Picker("Agent", selection: $agent) { ForEach(agents, id: \.id) { Text($0.name).tag($0.id) } } }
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
    @AppStorage(Prefs.healthAlerts) private var healthAlerts = "critical"

    var body: some View {
        Page {
            Card("When") {
                Toggle("A chat needs you (approval, question)", isOn: $needs)
                soundRow("Sound", $needsSound).disabled(!needs)
                Toggle("A chat finishes", isOn: $done)
                soundRow("Sound", $doneSound).disabled(!done)
                Toggle("Also while Hailback is in front (not for the chat you're looking at)", isOn: $front)
            }
            Card("Mac health") {
                Row("Alert me") {
                    Segments(pick: $healthAlerts, choices: [("critical", "Critical"), ("all", "With warnings"), ("off", "Never")])
                }
                Text("Critical: disk almost full, memory critically low, Mac too hot, battery at 10%. Warnings: low disk, tight memory, an app busy for 5 minutes, battery needs service. Details in Window → Mac Health (⇧⌘H).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card("Quiet hours") {
                Toggle("Banner without sound during quiet hours", isOn: $quietOn)
                if quietOn {
                    Row("From") { Picker("From", selection: $quietFrom) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } } }
                    Row("To") { Picker("To", selection: $quietTo) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } } }
                }
            }
            Card {
                Button("Banner style and permission in System Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
        }
    }

    private func soundRow(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label).foregroundStyle(Look.muted)
            Spacer()
            Picker(label, selection: value) { ForEach(Prefs.systemSounds, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
                .onChange(of: value.wrappedValue) { _, n in NSSound(named: NSSound.Name(n))?.play() }
            Button { NSSound(named: NSSound.Name(value.wrappedValue))?.play() } label: { Image(systemName: "play.fill") }
                .help("Play")
        }
    }
}

private struct AppearanceTab: View {
    @AppStorage(Theme.appearanceKey) private var appearance = "system"
    @AppStorage(Theme.fontSizeKey) private var fontSize = 14.0
    @AppStorage(Prefs.fullScreenHideToolbar) private var hideToolbar = true

    var body: some View {
        Page {
            Card("Theme") {
                Row("Colour mode") {
                    Segments(pick: $appearance, choices: [("system", "Auto"), ("light", "Light"), ("dark", "Dark")])
                }
                .onChange(of: appearance) { _, _ in NSApp.appearance = Theme.nsAppearance; Prefs.notifyTheme() }
                Text("Auto follows your Mac's light or dark setting. Dark is near-black with soft white text; Light is a white page. The avatar changes with it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card("Full screen") {
                Toggle("Hide the toolbar in full screen (point at the top edge to show it)", isOn: $hideToolbar)
                    .onChange(of: hideToolbar) { _, _ in Prefs.refreshFullScreen() }
            }
            Card("Text") {
                Row("Size") { Stepper("\(Int(fontSize)) pt", value: $fontSize, in: 9...24, step: 1).labelsHidden(); Text("\(Int(fontSize)) pt").monospacedDigit() }
                    .onChange(of: fontSize) { _, _ in Prefs.notifyTheme() }
            }
        }
    }
}

private struct TerminalTab: View {
    @AppStorage(Prefs.optionMeta) private var optionMeta = true
    @AppStorage(Prefs.copyOnSelect) private var copyOnSelect = false
    @AppStorage(Prefs.wheelSpeed) private var wheelSpeed = 1

    var body: some View {
        Page {
            Card("Keys and mouse") {
                Toggle("Option key works as Meta (Alt) in the terminal", isOn: $optionMeta).onChange(of: optionMeta) { _, _ in Prefs.notifyTheme() }
                Toggle("Copy text when you select it", isOn: $copyOnSelect).onChange(of: copyOnSelect) { _, _ in Prefs.notifyTheme() }
                Row("Scroll speed in full-screen apps (Claude Code)") {
                    Segments(pick: $wheelSpeed, choices: [(1, "Normal"), (2, "Fast"), (3, "Faster")])
                }
            }
        }
    }
}

/// A key that works in every app (Carbon hot key: no Accessibility permission needed), with press and release.
final class HotKey {
    static let shared = HotKey(1, kVK_Space, optionKey)        // brings Hailback forward
    static let talk = HotKey(2, kVK_ANSI_Grave, optionKey)     // hold to talk (VoiceControl)
    static let escape = HotKey(3, kVK_Escape, 0)               // only while a spoken message is about to go
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    private let id: UInt32, key: Int, mods: Int
    private var ref: EventHotKeyRef?
    private static var installed = false

    private init(_ id: UInt32, _ key: Int, _ mods: Int) { self.id = id; self.key = key; self.mods = mods }

    /// False when macOS doesn't give Hailback the key.
    @discardableResult
    func register() -> Bool {
        guard ref == nil else { return true }
        if !Self.installed {
            let spec = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
            InstallEventHandler(GetApplicationEventTarget(), { _, e, _ -> OSStatus in
                var id = EventHotKeyID()
                GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let down = GetEventKind(e) == UInt32(kEventHotKeyPressed), n = id.id
                DispatchQueue.main.async {
                    guard let k = [HotKey.shared, .talk, .escape].first(where: { $0.id == n }) else { return }
                    if down { k.onPress?() } else { k.onRelease?() }
                }
                return noErr
            }, spec.count, spec, nil, nil)
            Self.installed = true
        }
        return RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x48424B31), id: id), GetApplicationEventTarget(), 0, &ref) == noErr  // "HBK1"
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
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        Page {
            Card("Voice") {
                Row("Voice") { Picker("Voice", selection: $voice) {
                    Section("Natural (Kokoro, on this Mac)") {
                        ForEach(natural.isEmpty ? ["bf_emma"] : natural, id: \.self) { v in
                            Text(Speaker.kokoroLabel(v) + (v == "bf_emma" ? " (default)" : "")).tag(v == "bf_emma" ? "" : "kokoro:" + v)
                        }
                    }
                    Section("Mac voices") {
                        Text("Mac's System Voice (can be Siri)").tag("system")
                        ForEach(voices, id: \.identifier) { Text(Speaker.label($0)).tag($0.identifier) }
                    }
                } }
                if !speaker.note.isEmpty { Text(speaker.note).font(.caption).foregroundStyle(Look.needs) }
                else if natural.isEmpty && (voice.isEmpty || voice.hasPrefix("kokoro:")) {
                    Text("The natural voice service isn't running on the Hailback computer, so the System Voice is used. Set it up with tools/kokoro_setup.sh (free, about 110 MB).")
                        .font(.caption).foregroundStyle(Look.needs)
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
            Card("Read replies aloud (⇧⌘L)") {
                Toggle("When Claude finishes, read its reply", isOn: Binding(get: { autoRead }, set: { Store.setAutoRead($0) }))
                Row("What") {
                    Segments(pick: $autoLength, choices: [("short", "Opening and any question"), ("full", "Whole reply")])
                }.disabled(!autoRead)
                Text("Every chat's replies are read, without the chat's name. Replies that come in while one is being read wait their turn. Nothing is read while you dictate or in quiet hours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card {
                Text("Listen (⌘L, or the speaker button) reads Claude's latest reply in the open chat. In search (⌘F), any message can be read aloud.")
Text("All voices are free and run on your computer. Natural voices come from the Kokoro voice model (tools/kokoro_setup.sh). For a Siri voice, pick it in System Settings → Accessibility → Spoken Content → System voice, then choose “Mac's System Voice” here.")
                    .foregroundStyle(.secondary)
                Button("Open Spoken Content Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent")!)
                }
            }
            .font(.callout)
        }
        .onAppear { voices = Speaker.choices() }
        .task { natural = await HailbackAPI.shared.ttsVoices() }
    }
}
