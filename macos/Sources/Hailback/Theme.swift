import AppKit
import SwiftTerm
import SwiftUI

/// Terminal colours for long sessions: no pure black or white, moderate contrast (about 11:1 dark, 12:1 light),
/// muted ANSI colours, a warm off-white for light mode. Follows the system appearance unless you pick one.
enum Theme {
    static let appearanceKey = "appearance"   // "system" | "light" | "dark"
    static let fontSizeKey = "fontSize"
    static let blinkKey = "cursorBlink"
    static let fontNameKey = "fontName"          // "" = system monospaced
    static let cursorShapeKey = "cursorShape"    // bar | block | underline
    static let customColorsKey = "customColors"
    static let customBgKey = "customBg"
    static let customFgKey = "customFg"

    /// Fixed-width fonts installed on this Mac.
    static let monospacedFonts: [String] = NSFontManager.shared.availableFontFamilies.filter { f in
        NSFont(name: f, size: 12)?.isFixedPitch == true
    }.sorted()

    static func font(size: CGFloat) -> NSFont {
        let name = UserDefaults.standard.string(forKey: fontNameKey) ?? ""
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func customColor(_ key: String) -> NSColor? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: d)
    }

    static func setCustomColor(_ key: String, _ c: NSColor) {
        UserDefaults.standard.set(try? NSKeyedArchiver.archivedData(withRootObject: c, requiringSecureCoding: true), forKey: key)
    }

    struct Palette {
        let bg: NSColor, fg: NSColor, caret: NSColor, selection: NSColor
        let ansi: [String]  // 16 hex colours
    }

    static let dark = Palette(
        bg: hex("1E1F24"), fg: hex("D5D6DB"), caret: hex("8AB4F8"), selection: hex("3A3F4B"),
        ansi: ["2B2D33", "E06C75", "98C379", "D7BA7D", "61AFEF", "C678DD", "56B6C2", "C8CCD4",
               "5C6370", "EF8A92", "AED89A", "E5C890", "82C0F3", "D49AE6", "7CC7D1", "ECEFF4"])

    static let light = Palette(
        bg: hex("FAF8F3"), fg: hex("2E3138"), caret: hex("3B6FD8"), selection: hex("DCE6F7"),
        ansi: ["3B3F47", "B4424C", "4C7F36", "8A6A12", "2F65B8", "8A4AAE", "1F7A86", "6E727A",
               "7A7F88", "C9545E", "5E9545", "A07E1E", "4079D0", "9E5CC2", "2E8E9B", "8E9299"])

    static var isDark: Bool {
        switch UserDefaults.standard.string(forKey: appearanceKey) ?? "system" {
        case "light": return false
        case "dark": return true
        default: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    static var nsAppearance: NSAppearance? {
        switch UserDefaults.standard.string(forKey: appearanceKey) ?? "system" {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    static var fontSize: CGFloat {
        let v = UserDefaults.standard.double(forKey: fontSizeKey)
        return v >= 9 && v <= 24 ? v : 13
    }

    /// Applies the current palette, font and cursor style to a terminal view.
    static func apply(to view: TerminalView) {
        let d = UserDefaults.standard
        let p = isDark ? dark : light
        let own = d.bool(forKey: customColorsKey)
        view.nativeBackgroundColor = (own ? customColor(customBgKey) : nil) ?? p.bg
        view.nativeForegroundColor = (own ? customColor(customFgKey) : nil) ?? p.fg
        view.caretColor = p.caret
        view.selectedTextBackgroundColor = p.selection
        view.installColors(p.ansi.map(color))
        let f = font(size: fontSize)
        if view.font.fontName != f.fontName || abs(view.font.pointSize - f.pointSize) > 0.01 { view.font = f }
        view.optionAsMetaKey = d.object(forKey: "optionAsMeta") as? Bool ?? true
        view.copyOnSelect = d.bool(forKey: "copyOnSelect") ? .clipboard : .off
        // cursor shape (DECSCUSR applied locally; nothing is sent to the pane): 1/2 block, 3/4 underline, 5/6 bar
        let blink = d.bool(forKey: blinkKey)
        let code: Int
        switch d.string(forKey: cursorShapeKey) ?? "bar" {
        case "block": code = blink ? 1 : 2
        case "underline": code = blink ? 3 : 4
        default: code = blink ? 5 : 6
        }
        view.feed(text: "\u{1B}[\(code) q")
        view.needsDisplay = true
    }

    private static func hex(_ s: String) -> NSColor {
        let v = UInt32(s, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    private static func color(_ s: String) -> SwiftTerm.Color {
        let v = UInt32(s, radix: 16) ?? 0
        return SwiftTerm.Color(red8: UInt16((v >> 16) & 0xFF), green8: UInt16((v >> 8) & 0xFF), blue8: UInt16(v & 0xFF))
    }
}

extension Notification.Name { static let themeChanged = Notification.Name("hailback.themeChanged") }
