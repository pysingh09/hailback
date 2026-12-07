import SwiftUI

/// A strip of every chat across the top of the chat pane: status dot, name, and an orange badge on the ones
/// that need you. Visible with the sidebar closed, so you can see what finished or needs you and switch with a click.
struct ChatStrip: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let list = store.needsYou + store.working + store.idle
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(list) { s in chip(s) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func chip(_ s: Session) -> some View {
        let on = store.selected == s.id
        return Button { store.selected = s.id } label: {
            HStack(spacing: 5) {
                Circle().fill(s.needsYou ? Color.orange : s.working ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(s.title).lineLimit(1).frame(maxWidth: 150)
                if s.needsYou {
                    Text(s.state == "approval" ? "approve" : "you").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange)).foregroundStyle(.white)
                }
            }
            .font(.callout)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.accentColor.opacity(0.18) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(s.folder)
        .contextMenu {
            Button("Rename…") { store.rename(s.id) }
            Button("End Chat…", role: .destructive) { store.confirmEnd(s.id) }
        }
    }
}
