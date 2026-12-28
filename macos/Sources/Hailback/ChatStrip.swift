import SwiftUI
import UniformTypeIdentifiers

/// Safari/Chrome-style tabs across the top of the chat pane, one per chat, in your order (drag a tab to move it;
/// new chats go at the end). Tabs share the width equally, between 44 and 240 pt, and the row scrolls only when
/// even the narrowest don't fit. Each shows a status dot, the name, a yellow tag (plus three
/// halo pings around the dot when it starts) when the chat needs you, and a
/// close button on hover or when selected (close = End Chat). Narrow tabs drop the badge and wait time (the dot
/// still turns yellow) and show the close button only on hover.
struct ChatStrip: View {
    @EnvironmentObject var store: Store
    static let minW: CGFloat = 44, maxW: CGFloat = 240, height: CGFloat = 34
    @State private var dragging: String?
    @AppStorage(Prefs.desk) private var desk = false
    static let deskW: CGFloat = 92

    var body: some View {
        let list = store.tabs
        GeometryReader { geo in
            let avail = geo.size.width - 16 - 32 - (desk ? Self.deskW + 7 : 0)  // side padding, new-tab button, the Desk
            let w = list.isEmpty ? Self.maxW : min(Self.maxW, max(Self.minW, (avail - 2 * CGFloat(list.count - 1)) / CGFloat(list.count)))
            HStack(spacing: 0) {
                if desk {
                    DeskTab().frame(width: Self.deskW).padding(.vertical, 3)
                    Rectangle().fill(Look.hairline).frame(width: 1, height: 14).padding(.horizontal, 3)
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                                let next = i + 1 < list.count ? list[i + 1].id : nil
                                ChatTab(session: s, selected: store.selected == s.id,
                                        divider: store.selected != s.id && store.selected != next && next != nil,
                                        compact: w < 110)
                                    .frame(width: w).id(s.id)
                                    .opacity(dragging == s.id ? 0.4 : 1)
                                    .onDrag {
                                        dragging = s.id
                                        return NSItemProvider(object: s.id as NSString)
                                    }
                                    .onDrop(of: [.text], delegate: TabDrop(target: s.id, store: store, dragging: $dragging))
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .onChange(of: store.selected) { _, sid in if let sid { withAnimation { proxy.scrollTo(sid) } } }
                    // a drop outside any tab (or a cancelled drag) still ends the drag
                    .onDrop(of: [.text], isTargeted: nil) { _ in dragging = nil; return true }
                    // a drag dropped outside the window: clear it when the pointer comes back
                    .onHover { if $0 && dragging != nil { dragging = nil } }
                }
                NewChatButton(compact: true)
                    .menuStyle(.borderlessButton).fixedSize().frame(height: 26).foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            .padding(.horizontal, 8)
        }
        .frame(height: Self.height)
        .background(Look.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Look.hairline).frame(height: 1) }
    }
}

/// The Desk's own tab: always the first, and it can't be moved or closed.
private struct DeskTab: View {
    @EnvironmentObject var store: Store
    @State private var hover = false
    var body: some View {
        let n = store.needsYou.count
        Button { store.openDesk() } label: {
            HStack(spacing: 6) {
                Image(systemName: "tray.full").font(.system(size: 11.5, weight: .medium))
                Text("Desk")
                if n > 0 { Tag(text: "\(n)", color: Look.needs) }
            }
            .font(.system(size: 12.5)).foregroundStyle(store.deskOpen ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Look.row, style: .continuous).fill(store.deskOpen ? Look.raised : hover ? Look.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help("All your chats in one place (⌘0)").accessibilityLabel(n > 0 ? "Desk, \(n) need you" : "Desk")
        .accessibilityAddTraits(store.deskOpen ? .isSelected : [])
    }
}

/// Live reordering while dragging: the dragged tab moves as soon as it passes over another one.
private struct TabDrop: DropDelegate {
    let target: String
    let store: Store
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        withAnimation(.easeInOut(duration: 0.15)) { store.moveTab(d, to: target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

private struct ChatTab: View {
    @EnvironmentObject var store: Store
    let session: Session
    let selected: Bool
    let divider: Bool
    let compact: Bool
    @State private var hover = false
    @State private var hoverClose = false
    @State private var pings = 0  // bumped when this chat starts needing you
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var unseen: Bool { store.finishedUnseen(session) }
    /// The project folder's name ("social-studio"), so same-named chats in different repos tell apart.
    private var project: String { (session.folder as NSString).lastPathComponent }

    private var label: Text {
        let title = Text(session.title).foregroundColor(selected ? Color.primary : Color.secondary)
        if compact || project.isEmpty { return title }
        let prefix = Text(project + " · ").foregroundColor(Color.secondary.opacity(selected ? 1 : 0.75))
        return prefix + title
    }

    var body: some View {
        let s = session
        HStack(spacing: compact ? 4 : 6) {
            Circle().fill(Look.state(s, unseen: unseen))
                .frame(width: 7, height: 7)
                .keyframeAnimator(initialValue: 1.0, trigger: pings) { dot, t in  // 3 halo pings, then still (no idle CPU)
                    dot.overlay(Circle().stroke(Look.needsDot, lineWidth: 1.5).scaleEffect(1 + 1.6 * t).opacity(1 - t))
                } keyframes: { _ in
                    KeyframeTrack {
                        LinearKeyframe(0.0, duration: 0.001); LinearKeyframe(1.0, duration: 0.8)
                        LinearKeyframe(0.0, duration: 0.001); LinearKeyframe(1.0, duration: 0.8)
                        LinearKeyframe(0.0, duration: 0.001); LinearKeyframe(1.0, duration: 0.8)
                    }
                }
            label
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !compact { WaitTime(since: store.waitingSince[s.id]) }
            if unseen && !compact {
                Tag(text: "new", color: Look.news)
                    .help("Finished while you were elsewhere; opening it marks it seen")
            }
            if s.needsYou && !compact {
                Tag(text: s.state == "approval" ? "approve" : "you", color: Look.needs)
            }
            if hover {  // end-chat ✕ only under the pointer, so it isn't taken for "close tab"
            Button { store.confirmEnd(s.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hoverClose ? Color.primary.opacity(0.12) : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .onHover { hoverClose = $0 }
            .help("End chat")
            }
        }
        .font(.system(size: 12.5))
        .padding(.leading, compact ? 7 : 10).padding(.trailing, compact ? 4 : 6)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Look.row, style: .continuous)
                .fill(selected ? Look.raised : hover ? Look.hover : .clear)
        )
        .overlay(alignment: .trailing) {
            if divider && !hover { Rectangle().fill(Look.hairline).frame(width: 1, height: 14).offset(x: 1) }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.selected = s.id }
        .onHover { hover = $0 }
        .onChange(of: s.needsYou) { _, now in if now && !selected && !reduceMotion { pings += 1 } }
        .animation(.easeInOut(duration: 0.12), value: hover)
        .help("\(s.title) — \(s.folder)")
        .contextMenu {
            Button("Rename…") { store.rename(s.id) }
            Button("End Chat…", role: .destructive) { store.confirmEnd(s.id) }
        }
    }
}

/// The New chat button: a click starts your default (Settings → New Chat); the arrow picks Shell, Codex, ...
struct NewChatButton: View {
    @EnvironmentObject var store: Store
    @AppStorage(Prefs.defaultAgent) private var def = "claude-code"
    var compact = false

    var body: some View {
        Menu {
            ForEach(store.agents) { a in
                Button(a.name + (a.id == def ? " (default)" : "")) { store.newChat(agent: a.id) }
            }
        } label: {
            if compact { Image(systemName: "plus").font(.system(size: 13, weight: .medium)) }
            else { Label("New Chat", systemImage: "plus") }
        } primaryAction: { store.newChat() }
        .menuIndicator(.visible)
        .help("New chat with \(store.agents.first { $0.id == def }?.name ?? "your default") (⌘N) · arrow: pick Shell, Codex, … · ⇧⌘N: Shell")
    }
}
