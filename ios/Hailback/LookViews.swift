import SwiftUI

/// The iPhone's lists and forms in Hailback's look (rules in DESIGN.md): near-black or white layers and hairlines.
extension View {
    func lookList() -> some View {
        scrollContentBackground(.hidden).background(Look.surface.ignoresSafeArea())
            .toolbarBackground(Look.surface, for: .navigationBar)
    }

    func lookRow() -> some View { listRowBackground(Look.card).listRowSeparatorTint(Look.hairline) }
}

struct LookForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { Form { Group { content }.lookRow() }.lookList() }
}
