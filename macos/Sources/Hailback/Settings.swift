import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// Settings keys, defaults and the quiet-hours rule.
enum Prefs {
    static let notifyNeeds = "notifyNeeds"
    static let notifyDone = "notifyDone"
    static let quietOn = "quietOn"
    static let quietFrom = "quietFrom"   // hour 0-23
    static let quietTo = "quietTo"
    static let hotkeyOn = "hotkeyOn"
    // sounds bundled in the app (copied from the system sounds at build time)
    static let needsSound = "Glass.aiff"
    static let doneSound = "Hero.aiff"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [notifyNeeds: true, notifyDone: true, quietOn: false,
                                                  quietFrom: 23, quietTo: 8, hotkeyOn: true])
    }

    static func inQuietHours(_ date: Date = Date()) -> Bool {
        let d = UserDefaults.standard
        guard d.bool(forKey: quietOn) else { return false }
        let h = Calendar.current.component(.hour, from: date), from = d.integer(forKey: quietFrom), to = d.integer(forKey: quietTo)
        return from == to ? false : from < to ? (h >= from && h < to) : (h >= from || h < to)
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.notifyNeeds) private var notifyNeeds = true
    @AppStorage(Prefs.notifyDone) private var notifyDone = true
    @AppStorage(Prefs.quietOn) private var quietOn = false
    @AppStorage(Prefs.quietFrom) private var quietFrom = 23
    @AppStorage(Prefs.quietTo) private var quietTo = 8
    @AppStorage(Prefs.hotkeyOn) private var hotkeyOn = true
    @AppStorage(Theme.appearanceKey) private var appearance = "system"
    @AppStorage(Theme.fontSizeKey) private var fontSize = 13.0
    @AppStorage(Theme.blinkKey) private var blink = false
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var loginNote = ""

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    Text("Follow system").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, _ in themeChanged() }
                Stepper("Terminal text size: \(Int(fontSize)) pt", value: $fontSize, in: 10...20, step: 1)
                    .onChange(of: fontSize) { _, _ in themeChanged() }
                Toggle("Blinking cursor", isOn: $blink).onChange(of: blink) { _, _ in themeChanged() }
                Text("Soft, low-glare colours in both themes: no pure black or white.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("When a chat needs you", isOn: $notifyNeeds)
                HStack { Text("Sound: Glass").foregroundStyle(.secondary); Button("Play") { play(Prefs.needsSound) } }
                Toggle("When a chat finishes", isOn: $notifyDone)
                HStack { Text("Sound: Hero").foregroundStyle(.secondary); Button("Play") { play(Prefs.doneSound) } }
                Toggle("Quiet hours (no sound, banner only)", isOn: $quietOn)
                if quietOn {
                    Picker("From", selection: $quietFrom) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } }
                    Picker("To", selection: $quietTo) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)) } }
                }
                Button("Notification settings in System Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
            Section("Shortcut") {
                Toggle("⌥Space brings Hailback forward (on the chat that needs you)", isOn: $hotkeyOn)
                    .onChange(of: hotkeyOn) { _, on in on ? HotKey.shared.register() : HotKey.shared.unregister() }
            }
            Section("Startup") {
                Toggle("Open Hailback at login", isOn: $atLogin)
                    .onChange(of: atLogin) { _, on in setLogin(on) }
                if !loginNote.isEmpty { Text(loginNote).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
    }

    private func themeChanged() {
        NSApp.appearance = Theme.nsAppearance
        NotificationCenter.default.post(name: .themeChanged, object: nil)
    }

    private func play(_ name: String) {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(name)")
        (NSSound(contentsOf: url, byReference: true) ?? NSSound(named: NSSound.Name((name as NSString).deletingPathExtension)))?.play()
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginNote = ""
        } catch {
            loginNote = "Couldn't change it: \(error.localizedDescription)"
            atLogin = SMAppService.mainApp.status == .enabled
        }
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
