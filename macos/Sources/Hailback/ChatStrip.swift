import SwiftUI

/// Safari/Chrome-style tabs across the top of the chat pane, one per chat. Tabs share the width equally
/// (between 120 and 240 pt; the row scrolls when they don't fit). Each shows a status dot, the name, an orange
/// badge when the chat needs you, and a close button on hover or when selected (close = End Chat).
struct ChatStrip: View {
    @EnvironmentObject var store: Store
    static let minW: CGFloat = 120, maxW: CGFloat = 240, height: CGFloat = 34

    var body: some View {
        let list = store.needsYou + store.working + store.idle
        GeometryReader { geo in
            let avail = geo.size.width - 16 - 32  // side padding, new-tab button
            let w = list.isEmpty ? Self.maxW : min(Self.maxW, max(Self.minW, avail / CGFloat(list.count)))
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                                let next = i + 1 < list.count ? list[i + 1].id : nil
                                ChatTab(session: s, selected: store.selected == s.id,
                                        divider: store.selected != s.id && store.selected != next && next != nil)
                                    .frame(width: w).id(s.id)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .onChange(of: store.selected) { _, sid in if let sid { withAnimation { proxy.scrollTo(sid) } } }
                }
                Button { store.newChat() } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("New chat (⌘N)")
                .padding(.leading, 4)
            }
            .padding(.horizontal, 8)
        }
        .frame(height: Self.height)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct ChatTab: View {
    @EnvironmentObject var store: Store
    let session: Session
    let selected: Bool
    let divider: Bool
    @State private var hover = false
    @State private var hoverClose = false

    var body: some View {
        let s = session
        HStack(spacing: 6) {
            Circle().fill(s.needsYou ? Color.orange : s.working ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text(s.title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if s.needsYou {
                Text(s.state == "approval" ? "approve" : "you").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange)).foregroundStyle(.white)
                    .fixedSize()
            }
            Button { store.confirmEnd(s.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hoverClose ? Color.primary.opacity(0.12) : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .opacity(hover || selected ? 1 : 0)
            .onHover { hoverClose = $0 }
            .help("End chat")
        }
        .font(.system(size: 12.5))
        .padding(.leading, 10).padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.primary.opacity(0.11) : hover ? Color.primary.opacity(0.05) : .clear)
                .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 0.5)
        )
        .overlay(alignment: .trailing) {
            if divider && !hover { Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1, height: 14).offset(x: 1) }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.selected = s.id }
        .onHover { hover = $0 }
        .animation(.easeInOut(duration: 0.12), value: hover)
        .help("\(s.title) — \(s.folder)")
        .contextMenu {
            Button("Rename…") { store.rename(s.id) }
            Button("End Chat…", role: .destructive) { store.confirmEnd(s.id) }
        }
    }
}
