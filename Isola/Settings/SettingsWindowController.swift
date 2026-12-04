import AppKit
import SwiftUI

final class SettingsWindowController {
    private let preferences: Preferences
    private let notchShare: NotchShare
    private let dev: DevActivities
    private let weather: WeatherService
    private let onTestActivity: () -> Void
    private let onClearClipboard: () -> Void
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    /// Last page shown, kept while the window is closed.
    private var page = "general"

    init(preferences: Preferences, notchShare: NotchShare, dev: DevActivities, weather: WeatherService, onTestActivity: @escaping () -> Void, onClearClipboard: @escaping () -> Void) {
        self.preferences = preferences
        self.notchShare = notchShare
        self.dev = dev
        self.weather = weather
        self.onTestActivity = onTestActivity
        self.onClearClipboard = onClearClipboard
    }

    /// `tab` (test hook, a `SettingsPage` raw value) rebuilds the window on that page.
    func show(tab: String? = nil) {
        if let tab {
            window?.close()
            build(tab: tab)
        } else if window == nil {
            build(tab: page)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func build(tab: String) {
        let host = NSHostingController(rootView: SettingsView(preferences: preferences, notchShare: notchShare, dev: dev, tab: tab,
                                                            onTestActivity: onTestActivity, onClearClipboard: onClearClipboard,
                                                            onPageChange: { [weak self] in
                                                                self?.page = $0.rawValue
                                                                self?.window?.title = $0.title
                                                            })
            .environment(weather))
        host.sizingOptions = [.minSize]   // SwiftUI sets the minimum; the user sizes the window
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // The split view needs a window toolbar for the sidebar-under-titlebar look; the title comes from the page.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.title = (SettingsPage(rawValue: tab) ?? .general).title   // onPageChange keeps it current
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 660, height: 460)
        window.setContentSize(NSSize(width: 720, height: 560))
        if !window.setFrameUsingName("IsolaSettings") { window.center() }
        window.setFrameAutosaveName("IsolaSettings")
        // A closed window's views keep updating (the Permissions page polls), so the window goes away with them.
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                               queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                window?.setFrameAutosaveName("")   // free the name for the rebuilt window
                window?.contentViewController = nil
                if self?.window === window { self?.window = nil }
            }
        }
        self.window = window
    }
}
