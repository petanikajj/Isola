import AppKit
import SwiftUI

/// The Isola menu bar icon. A click toggles a panel with every widget that does not live in the island.
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let preferences: Preferences
    private let onOpenSettings: () -> Void
    /// Gives the panel the same service instances as the island; set by AppDelegate once they exist.
    var withServices: (AnyView) -> AnyView = { $0 }
    /// Last tab shown, remembered for this session.
    private var selected: Feature?

    init(preferences: Preferences, onOpenSettings: @escaping () -> Void) {
        self.preferences = preferences
        self.onOpenSettings = onOpenSettings
        super.init()

        statusItem.button?.image = IsolaMark.templateImage()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)   // the widgets are styled white-on-black
    }

    func close() { popover.performClose(nil) }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) } else { show() }
    }

    /// Opens the panel (or switches it) to `feature`, or to the remembered tab.
    func show(_ feature: Feature? = nil) {
        if let feature { selected = feature }
        guard let button = statusItem.button else { return }
        let panel = ExtrasPanel(preferences: preferences, selection: selected,
                                onSelect: { [weak self] in self?.selected = $0 },
                                onOpenSettings: { [weak self] in
                                    self?.popover.performClose(nil)
                                    self?.onOpenSettings()
                                })
        let host = NSHostingController(rootView: withServices(AnyView(panel)))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        if !popover.isShown { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
        NSApp.activate()   // so the text fields (Reminders, AI, Translate) get keyboard focus
    }

    /// Closing only orders the window out; dropping the host runs the widgets' onDisappear
    /// (camera off, port watch off, timers stop).
    func popoverDidClose(_ notification: Notification) { popover.contentViewController = nil }
}
