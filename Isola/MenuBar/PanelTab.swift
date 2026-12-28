import Foundation

/// The panel's tabs. Widgets that belong together share one; a widget without company keeps its own name and icon.
enum PanelTab: String, CaseIterable, Identifiable {
    case today, weather, clipboard, assistant, tools, system, sound, developer

    var id: String { rawValue }

    /// In the order they are stacked.
    var features: [Feature] {
        switch self {
        case .today: [.calendar, .reminders]
        case .weather: [.liveInfo]
        case .clipboard: [.clipboard]
        case .assistant: [.ai, .translate]
        case .tools: [.keepAwake, .focusCoach, .cameraMirror]
        case .system: [.menuBarStats, .macCare]
        case .sound: [.appVolume]
        case .developer: [.devActivities]
        }
    }

    init?(containing feature: Feature) {
        guard let tab = Self.allCases.first(where: { $0.features.contains(feature) }) else { return nil }
        self = tab
    }

    func title(_ shown: [Feature]) -> String {
        if shown.count == 1 { return shown[0].panelTitle }
        return switch self {
        case .today: "Today"
        case .assistant: "Assistant"
        case .tools: "Tools"
        case .system: "System"
        case .weather, .clipboard, .sound, .developer: shown.first?.panelTitle ?? ""
        }
    }

    func symbol(_ shown: [Feature]) -> String {
        shown.count > 1 && self == .tools ? "switch.2" : shown.first?.symbol ?? "square"
    }
}

extension Preferences {
    /// The open island's widgets, left to right, as chosen under Settings → Island → Layout.
    var islandWidgets: [Feature] { (shelfOnLeft ? [.shelf, .media] : [.media, .shelf]).filter(isEnabled) }

    /// A card dropped on the island's other card swaps the two, which is the Layout setting.
    /// Only strings that are an island card's raw value count, so stray text drops are ignored.
    func dropIslandCard(_ items: [String], onto target: Feature) -> Bool {
        let shown = islandWidgets
        guard let dragged = items.compactMap(Feature.init(rawValue:)).first, dragged != target,
              shown.contains(dragged), shown.contains(target) else { return false }
        shelfOnLeft.toggle()
        return true
    }

    /// Enabled widgets that open from the menu bar panel, in panel order.
    var panelWidgets: [Feature] { visibleWidgets.filter { !$0.livesInIsland } }

    /// The panel's tabs: each where its first widget is.
    var panelTabs: [PanelTab] {
        panelWidgets.compactMap(PanelTab.init(containing:)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The tab's widgets that are on, as they are stacked.
    func panelFeatures(of tab: PanelTab) -> [Feature] { tab.features.filter(isEnabled) }

    /// Reorders the panel's tabs; island and disabled widgets keep their slots in `widgetOrder`.
    func movePanelTabs(from source: IndexSet, to destination: Int) {
        var tabs = panelTabs
        tabs.move(fromOffsets: source, toOffset: destination)
        var next = tabs.flatMap(panelFeatures).makeIterator()
        let slots = Set(panelWidgets)
        widgetOrder = widgetOrder.map { slots.contains($0) ? (next.next() ?? $0) : $0 }
    }

    /// A tab dropped on another takes its place; the ones between shift over.
    func movePanelTab(_ dragged: PanelTab, onto target: PanelTab) {
        let tabs = panelTabs
        guard let from = tabs.firstIndex(of: dragged), let to = tabs.firstIndex(of: target), from != to else { return }
        movePanelTabs(from: [from], to: to > from ? to + 1 : to)
    }
}
