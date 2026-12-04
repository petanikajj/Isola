import SwiftUI

/// Shared card metrics; every widget uses one of the widths below.
enum IslandLayout {
    static let cardHeight: CGFloat = 96
    static let cardRadius: CGFloat = 12
    static let smallCard: CGFloat = 84
    static let mediumCard: CGFloat = 152
    static let largeCard: CGFloat = 260
    /// In the menu bar extras panel every card has this size instead (the panel's content width).
    static let panelCardWidth: CGFloat = 288
    static let panelCardHeight: CGFloat = 180
}

extension EnvironmentValues {
    /// True inside the menu bar extras panel: cards fill the panel's card (which draws the background)
    /// instead of using their island size.
    @Entry var inMenuPanel = false
    /// Height of a card there; lower when several share a tab.
    @Entry var panelCardHeight = IslandLayout.panelCardHeight
    @Entry var sharesPanelTab = false
    /// The widget the panel was opened for; its text field gets the cursor.
    @Entry var panelOpenedFor: Feature?
}

private struct IslandCard: ViewModifier {
    let width: CGFloat
    let background: Bool
    @Environment(\.inMenuPanel) private var inPanel
    @Environment(\.panelCardHeight) private var panelHeight

    func body(content: Content) -> some View {
        content
            .frame(width: inPanel ? IslandLayout.panelCardWidth : width,
                   height: inPanel ? panelHeight : IslandLayout.cardHeight)
            .background {
                if background && !inPanel { RoundedRectangle(cornerRadius: IslandLayout.cardRadius).fill(.white.opacity(0.07)) }
            }
            .clipShape(RoundedRectangle(cornerRadius: background ? IslandLayout.cardRadius : 0))
    }
}

extension View {
    func islandCard(width: CGFloat, background: Bool = true) -> some View {
        modifier(IslandCard(width: width, background: background))
    }
}
