import AppKit
import SwiftUI

// The Mac app's shared page parts (Settings, Mac Health, Search), in the look of Look.swift and DESIGN.md.

/// A scrolling page of cards.
struct Page<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(LookButton()).toggleStyle(LookToggle()).tint(Look.newsDot)
        .background(Look.surface, ignoresSafeAreaEdges: [])  // never over the title bar and its buttons
    }
}

/// A titled card whose rows are split by hairlines.
struct Card<C: View>: View {
    var title: String?
    @ViewBuilder let content: C
    init(_ title: String? = nil, @ViewBuilder content: () -> C) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { SectionTitle(title) }
            rows.frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Look.box, style: .continuous).fill(Look.card))
                .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
        }
    }

    @ViewBuilder private var rows: some View {
        if #available(macOS 15, *) {
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { all in
                    ForEach(all) { row in
                        if row.id != all.first?.id { Rectangle().fill(Look.hairline).frame(height: 1) }
                        pad(row)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) { content }.padding(12)
        }
    }

    private func pad(_ v: some View) -> some View {
        v.padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Look.muted).accessibilityAddTraits(.isHeader)
    }
}

/// A label on the left, its control on the right.
struct Row<C: View>: View {
    let label: String
    @ViewBuilder let control: C
    init(_ label: String, @ViewBuilder control: () -> C) { self.label = label; self.control = control() }
    var body: some View {
        HStack(spacing: 8) { Text(label); Spacer(minLength: 12); control.labelsHidden().fixedSize() }
    }
}

/// The label on the left, a small switch on the right.
struct LookToggle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        HStack(spacing: 12) {
            c.label.frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            Toggle(isOn: c.$isOn) { c.label }.toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

/// A few choices side by side; the picked one is raised.
struct Segments<T: Hashable>: View {
    @Binding var pick: T
    let choices: [(T, String)]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { value, name in
                let on = pick == value
                Button { pick = value } label: {
                    Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? Look.ink : Look.muted)
                        .padding(.horizontal, 12).padding(.vertical, 3.5)
                        .background(RoundedRectangle(cornerRadius: Look.small + 1, style: .continuous).fill(on ? Look.raised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: Look.row + 1, style: .continuous).strokeBorder(Look.hairline))
        .fixedSize()
    }
}

/// A one-line text box.
struct LookField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Look.row, style: .continuous).fill(Look.raised))
            .overlay(RoundedRectangle(cornerRadius: Look.row, style: .continuous).strokeBorder(Look.hairline))
    }
}

/// Gives a window the surface colour up to its top edge.
struct WindowLook: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            paint()
            DispatchQueue.main.async { [weak self] in self?.paint() }  // SwiftUI sets the title bar up after this
        }
        func paint() {
            window?.titlebarAppearsTransparent = true
            window?.backgroundColor = NSColor(Look.surface)
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.paint() }
}
