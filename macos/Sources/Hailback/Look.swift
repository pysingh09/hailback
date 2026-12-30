import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Hailback's colours, corners and small parts; the rules are in DESIGN.md. Every colour has a dark and a light value
/// and follows the app's Auto / Light / Dark setting by itself. Shared with the iPhone app.
enum Look {
    static let canvas = dyn(0x07080A, 0xFFFFFF)      // the terminal's page
    static let surface = dyn(0x0D0D0D, 0xF7F7F8)     // sidebar, tabs, toolbar
    static let card = dyn(0x121212, 0xFFFFFF)        // bars and cards on a surface
    static let raised = dyn(0x1B1C1E, 0xEDEDEF)      // buttons, keycaps, the open chat's tab
    static let hover = dyn(0x141516, 0xF1F1F3)
    static let hairline = dyn(0x242728, 0xE2E2E5)

    static let ink = dyn(0xF4F4F6, 0x1A1A1A)
    static let muted = dyn(0x9C9C9D, 0x626266)
    static let quiet = dyn(0x6A6B6C, 0xA6A6AB)       // idle dots only, never text

    // One meaning each: yellow waits on you, green works, blue has news, red failed.
    static let needs = dyn(0xFFC533, 0x7A4F00)
    static let works = dyn(0x59D499, 0x086A33)
    static let news = dyn(0x57C1FF, 0x1757AC)
    static let bad = dyn(0xFF6161, 0xAF2A2C)
    // The same as dots and bars: brighter in light mode, where the text shades look muddy.
    static let needsDot = dyn(0xFFC533, 0xE59A00)
    static let worksDot = dyn(0x59D499, 0x22A565)
    static let newsDot = dyn(0x57C1FF, 0x2B7DE0)

    static let action = dyn(0xFFFFFF, 0x1A1A1A)      // the one main button
    static let onAction = dyn(0x000000, 0xFFFFFF)

    // Conversations (the Desk): text you read, and layers you can tell apart. See DESIGN.md, "Reading text".
    static let prose = dyn(0xCDCDCD, 0x2E2E33)     // running text; `ink` is for names, questions and what you're agreeing to
    static let page = dyn(0x07080A, 0xF4F4F6)      // under the conversation
    static let lifted = dyn(0x1B1C1E, 0xFFFFFF)    // something that waits for you
    static let bubble = dyn(0x2B2E33, 0xE2E5EB)    // your words, and quiet buttons on `lifted`
    static let edge = dyn(0x3A3D42, 0xCFCFD6)      // the border of anything lifted
    static let read = Font.system(size: 15), strong = Font.system(size: 15, weight: .semibold)
    static let label = Font.system(size: 13), labelStrong = Font.system(size: 13, weight: .semibold), caption = Font.system(size: 12)
    static let code = Font.system(size: 13, design: .monospaced)
    static let leading: CGFloat = 4.5              // added between lines of `read`: about 1.5 in all

    static let small: CGFloat = 4, row: CGFloat = 6, box: CGFloat = 10

    static func state(_ s: Session, unseen: Bool) -> Color {
        s.needsYou ? needsDot : s.working ? worksDot : unseen ? newsDot : quiet
    }

    private static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        #if os(macOS)
        func c(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark) : c(light) })
        #else
        func c(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) })
        #endif
    }
}

/// A shortcut drawn as a key: ⌘J
struct Keycap: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View {
        Text(keys).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Look.muted)
            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 17)
            .background(RoundedRectangle(cornerRadius: Look.small, style: .continuous).fill(Look.card))
            .overlay(RoundedRectangle(cornerRadius: Look.small, style: .continuous).strokeBorder(Look.hairline))
            .fixedSize().accessibilityHidden(true)
    }
}

/// A small word on a soft tint: "approve", "new".
struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: Look.small, style: .continuous).fill(color.opacity(0.15)))
            .fixedSize()
    }
}

/// `main` is the solid button, one per bar; the rest are quiet, with a hairline.
struct LookButton: ButtonStyle {
    var main = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Look.row, style: .continuous)
        c.label.font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            .foregroundStyle(main ? Look.onAction : Look.ink)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(shape.fill(main ? Look.action : Look.raised))
            .overlay(shape.strokeBorder(main ? .clear : Look.hairline))
            .opacity(!enabled ? 0.45 : c.isPressed ? 0.75 : 1)
            .contentShape(shape)
    }
}
