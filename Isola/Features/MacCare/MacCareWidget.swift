import AppKit
import SwiftUI

/// The Mac Care tab's actions. Each closes the menu bar panel first, then opens its own full screen or window.
@Observable final class MacCare {
    @ObservationIgnored let cleaningMode = CleaningMode()
    @ObservationIgnored let uninstaller = Uninstaller()
    @ObservationIgnored let cleaner = Cleaner()
    /// Closes the menu bar panel; set by AppDelegate.
    @ObservationIgnored var closePanel: () -> Void = {}
    /// Shows an activity in the island; set by AppDelegate.
    @ObservationIgnored var post: (IslandActivity) -> Void = { _ in }
    var tab: MacCareTab = .uninstall
    @ObservationIgnored private var window: NSWindow?

    func startCleaningMode() {
        closePanel()
        cleaningMode.start()
    }

    func openUninstaller() { show(.uninstall) }

    func openCleaner() { show(.clean) }

    init() {
        uninstaller.onFinished = { [weak self] in self?.finish($0, $1) }
        cleaner.onFinished = { [weak self] in self?.finish($0, $1) }
    }

    /// A cleanup that moved everything it was asked to: the window goes away and the island says what was done.
    /// (Anything that couldn't be moved keeps the window open, with the reason in it.)
    private func finish(_ title: String, _ detail: String) {
        window?.close()
        post(IslandActivity(id: "maccare.done", priority: 40, duration: 2.5,
                            kind: .message(symbol: "trash.fill", title: title, subtitle: "\(detail) moved to the Trash"),
                            tint: .green, mark: .check))
    }

    /// The "Isola Mac Care" window, on the given tab.
    func show(_ tab: MacCareTab) {
        closePanel()
        self.tab = tab
        if window == nil {
            let host = NSHostingController(rootView: MacCareView(care: self))
            host.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = "Isola Mac Care"   // hidden, but still named in the Window menu and Mission Control
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.appearance = NSAppearance(named: .darkAqua)   // styled white-on-black, like the panel
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 620, height: 520))
            if !window.setFrameUsingName("IsolaMacCare") { window.center() }
            window.setFrameAutosaveName("IsolaMacCare")
            // Nothing keeps walking the disk once the window is gone.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.cleaner.close()
                    if self?.uninstaller.working == false { self?.uninstaller.reset() }   // a running move still has to report
                }
            }
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// The menu bar panel's Mac Care tab: cleaning mode, app uninstaller and cleanup.
struct MacCareWidget: View {
    @Environment(MacCare.self) private var care
    /// Titles only (the hints are tooltips) when it shares the panel's tab.
    @Environment(\.sharesPanelTab) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            row("Cleaning mode", symbol: "keyboard",
                hint: "Locks the keyboard so you can wipe it.",
                action: "Start", perform: care.startCleaningMode)
                .staggered(0)
            Divider()
            row("Uninstall apps", symbol: "trash", hint: "Remove an app and the files it leaves behind.",
                action: "Choose…", perform: care.openUninstaller)
                .staggered(1)
            Divider()
            row("Clean up", symbol: "bubbles.and.sparkles", hint: "Find caches, logs and leftovers you can remove.",
                action: "Scan…", perform: care.openCleaner)
                .staggered(2)
        }
        .padding(12)
    }

    private func row(_ title: String, symbol: String, hint: String, action: String,
                     perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                if !compact {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Button(action: perform) { Text(action).frame(minWidth: 52) }
                .buttonStyle(CapsuleButton())
        }
        .help(hint)
    }
}
