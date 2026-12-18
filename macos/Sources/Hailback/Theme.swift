import AppKit
import SwiftTerm
import SwiftUI

/// Terminal colours for long sessions: no pure black or white, moderate contrast (about 11:1 dark, 12:1 light; light-mode greys and blues at least 5:1),
/// muted ANSI colours, a warm off-white for light mode. Colour mode is Auto (follows the system), Light or Dark; nothing else to tune.
enum Theme {
    static let appearanceKey = "appearance"   // "system" | "light" | "dark"
    static let fontSizeKey = "fontSize"
    static let blinkKey = "cursorBlink"
    static let fontNameKey = "fontName"          // "" = system monospaced
    static let cursorShapeKey = "cursorShape"    // bar | block | underline

    /// Fixed-width fonts installed on this Mac.
    static let monospacedFonts: [String] = NSFontManager.shared.availableFontFamilies.filter { f in
        NSFont(name: f, size: 12)?.isFixedPitch == true
    }.sorted()

    static func font(size: CGFloat) -> NSFont {
        let name = UserDefaults.standard.string(forKey: fontNameKey) ?? ""
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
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
        ansi: ["3B3F47", "A63A44", "3F6E2C", "7A5C0C", "2A5BA8", "7D409F", "1A6B76", "5A5E66",
               "5A5F69", "B4474F", "4A7F35", "86680F", "2F64B8", "8A4EAD", "217A86", "60646C"])  // greys about 5.5-6:1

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
        return v >= 9 && v <= 24 ? v : 14
    }

    /// Applies the current palette, font and cursor style to a terminal view.
    static func apply(to view: TerminalView) {
        let d = UserDefaults.standard
        let p = isDark ? dark : light
        view.nativeBackgroundColor = p.bg
        view.nativeForegroundColor = p.fg
        view.caretColor = p.caret
        view.selectedTextBackgroundColor = p.selection
        view.installColors(p.ansi.map(color))
        // Every program's colours (Claude Code's 256-colour greys, a chat started before the theme was known, ...)
        // are pulled to at least 5:1 against their background, in every chat.
        view.minimumContrastRatio = 5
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

    enum Role { case fg, bg }

    /// The terminal's current text or background colour as rrggbb.
    static func hexColor(_ role: Role) -> String {
        let p = isDark ? dark : light
        let c = (role == .fg ? p.fg : p.bg).usingColorSpace(.sRGB) ?? (role == .fg ? p.fg : p.bg)
        return String(format: "%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)),
                      Int(round(c.blueComponent * 255)))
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
