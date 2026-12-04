import AppKit
import Observation
import SwiftUI

/// One NSStatusItem per enabled menu bar kind. Each click toggles a popover with the owning service's view.
final class MenuBarController: NSObject, NSPopoverDelegate {
    private final class Item {
        let kind: MenuBarItemKind
        let statusItem: NSStatusItem
        let popover = NSPopover()
        var applied: MenuBarLabel?   // skip identical redraws: each one re-renders the status item snapshot (the idle CPU cost)
        init(kind: MenuBarItemKind, statusItem: NSStatusItem) { self.kind = kind; self.statusItem = statusItem }
    }

    private let preferences: Preferences
    private let stats: SystemStats
    private let weather: WeatherService
    private let sports: SportsService
    private let stocks: StocksService
    private var items: [Item] = []

    init(preferences: Preferences, stats: SystemStats, weather: WeatherService, sports: SportsService, stocks: StocksService) {
        self.preferences = preferences
        self.stats = stats
        self.weather = weather
        self.sports = sports
        self.stocks = stocks
        super.init()
    }

    func start() { refresh() }

    private func label(for kind: MenuBarItemKind) -> MenuBarLabel? {
        switch kind {
        case .cpu, .memory, .gpu, .network, .temperature, .disk: stats.label(for: kind)
        case .weather: weather.label(for: kind)
        case .sports: sports.label(for: kind)
        case .stocks: stocks.label(for: kind)
        }
    }

    /// Reads everything it depends on inside the tracking closure, so any change re-runs it. No timer.
    /// Items come and go only with preferences; a service without a label yet shows a placeholder.
    private func refresh() {
        let labels = withObservationTracking {
            MenuBarItemKind.allCases.filter(preferences.showsMenuBarItem).map { kind in
                (kind, label(for: kind) ?? MenuBarLabel(symbol: kind.symbol, text: "–"))
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        sync(labels.map(\.0))
        for (kind, label) in labels {
            if let item = items.first(where: { $0.kind == kind }), item.applied != label {
                apply(label, to: item.statusItem, symbolChanged: item.applied?.symbol != label.symbol)
                item.applied = label
            }
        }
    }

    /// Removes items of disabled kinds and adds items for new ones; the rest (and any open popover) stay put.
    /// Status items appear right to left in creation order, so the first batch is created in reverse; later
    /// additions land at the left edge. The autosaveName lets macOS remember where the user dragged each item.
    private func sync(_ kinds: [MenuBarItemKind]) {
        for item in items where !kinds.contains(item.kind) {
            item.popover.close()
            if item.kind == .cpu { stats.endWatchingProcesses() }   // in case didClose never fires for a removed item
            NSStatusBar.system.removeStatusItem(item.statusItem)
        }
        items.removeAll { !kinds.contains($0.kind) }
        let have = Set(items.map(\.kind))
        for kind in kinds.reversed() where !have.contains(kind) {
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem.autosaveName = "isola.menubar.\(kind.rawValue)"
            statusItem.button?.target = self
            statusItem.button?.action = #selector(toggle(_:))
            statusItem.button?.tag = MenuBarItemKind.allCases.firstIndex(of: kind) ?? 0
            let item = Item(kind: kind, statusItem: statusItem)
            item.popover.delegate = self
            items.append(item)
        }
        items.sort { MenuBarItemKind.allCases.firstIndex(of: $0.kind)! < MenuBarItemKind.allCases.firstIndex(of: $1.kind)! }
    }

    private func apply(_ label: MenuBarLabel, to statusItem: NSStatusItem, symbolChanged: Bool) {
        guard let button = statusItem.button else { return }
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)]
        if let tint = label.tint { attributes[.foregroundColor] = tint }
        button.attributedTitle = NSAttributedString(string: label.text, attributes: attributes)
        guard symbolChanged else { return }
        let image = label.symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        }
        image?.isTemplate = true
        button.image = image
        button.imagePosition = image == nil ? .noImage : .imageLeading
    }

    @objc private func toggle(_ sender: NSStatusBarButton) {
        guard let item = items.first(where: { MenuBarItemKind.allCases.firstIndex(of: $0.kind) == sender.tag }) else { return }
        if item.popover.isShown {
            item.popover.close()
            return
        }
        // Only one popover at a time.
        for other in items where other.popover.isShown { other.popover.close() }
        let host = NSHostingController(rootView: popoverView(for: item.kind))
        host.sizingOptions = .preferredContentSize
        item.popover.behavior = .transient
        item.popover.contentViewController = host
        item.popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        NSApp.activate()
    }

    // The CPU popover is the only one that needs process sampling; tie it to the real popover lifecycle.
    func popoverDidShow(_ notification: Notification) {
        if items.first(where: { $0.popover === notification.object as? NSPopover })?.kind == .cpu { stats.beginWatchingProcesses() }
    }

    func popoverDidClose(_ notification: Notification) {
        // Closing only orders the window out; a kept view would go on updating with every sample.
        if let popover = notification.object as? NSPopover, !popover.isShown { popover.contentViewController = nil }
        if items.first(where: { $0.popover === notification.object as? NSPopover })?.kind == .cpu { stats.endWatchingProcesses() }
    }

    private func popoverView(for kind: MenuBarItemKind) -> AnyView {
        switch kind {
        case .cpu, .memory, .gpu, .network, .temperature, .disk:
            AnyView(SystemStatsPopover(kind: kind).environment(stats))
        case .weather: AnyView(WeatherPopover().environment(weather))
        case .sports: AnyView(SportsPopover().environment(sports))
        case .stocks: AnyView(StocksPopover().environment(stocks))
        }
    }
}
