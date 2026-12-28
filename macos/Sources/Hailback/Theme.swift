import AppKit
import SwiftTerm
import SwiftUI

/// Terminal colours for long sessions (DESIGN.md). Dark: near-black page, soft white text at about 12:1, clear ANSI colours.
/// Light: Claude desktop's light theme (white page, #1A1A1A text; greys and colours at least 5:1). Colour mode is Auto (follows the system), Light or Dark; nothing else to tune.
enum Theme {
    static let appearanceKey = "appearance"   // "system" | "light" | "dark"
    static let fontSizeKey = "fontSize"

    static func font(size: CGFloat) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    struct Palette {
        let bg: NSColor, fg: NSColor, caret: NSColor, selection: NSColor
        let ansi: [String]  // 16 hex colours
    }

    static let dark = Palette(
        bg: hex("07080A"), fg: hex("CDCDCD"), caret: hex("F4F4F6"), selection: hex("1D3A4E"),
        ansi: ["242728", "FF6161", "59D499", "FFC533", "57C1FF", "C792EA", "5FD3D3", "CDCDCD",
               "6A6B6C", "FF8A8A", "86E3B5", "FFD670", "8AD4FF", "D9B0F2", "8FE3E3", "F4F4F6"])

    /// Light mode matches Claude desktop (measured): white page, #1A1A1A text, its blue / red / green / amber / violet.
    static let light = Palette(
        bg: hex("FFFFFF"), fg: hex("1A1A1A"), caret: hex("1757AC"), selection: hex("CCE3FD"),
        ansi: ["383838", "A42528", "006C10", "794C02", "1757AC", "5437B8", "1A6B76", "6B6B6B",
               "515151", "B62E30", "007B14", "895902", "1B64BE", "6042CD", "217A86", "6B6B6B"])  // greys at least 5:1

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
        view.feed(text: "\u{1B}[6 q")  // steady bar cursor (applied locally; nothing is sent to the pane)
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
