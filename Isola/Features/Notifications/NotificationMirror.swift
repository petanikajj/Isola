import AppKit
import ApplicationServices
import os

/// Experimental: watches the NotificationCenter UI process via Accessibility and mirrors banners.
final class NotificationMirror {
    private let model: IslandModel
    private let preferences: Preferences
    private let log = Logger(subsystem: "app.isola", category: "notifications")
    nonisolated private static let bundleID = "com.apple.notificationcenterui"
    private var observer: AXObserver?
    private var terminateToken: NSObjectProtocol?
    private var pollTimer: Timer?
    /// Identifiers of banners already mirrored, oldest first.
    private var seen: [String] = []
    private var pending: [AXUIElement] = []
    private var flushTask: Task<Void, Never>?
    private var started = false

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    func start() {
        guard !started else { return }
        started = true
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated { self?.attach() }
        }
        syncWithPreference()
    }

    /// Off by default: no polling, no observer on another process unless the user turned the feature on.
    private func syncWithPreference() {
        withObservationTracking {
            if preferences.isEnabled(.notifications) { attach() } else { detach() }
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncWithPreference() }
        }
    }

    private func detach() {
        pollTimer?.invalidate()
        pollTimer = nil
        dropObserver()
        flushTask?.cancel()
        pending = []
    }

    private func dropObserver() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        if let terminateToken { NSWorkspace.shared.notificationCenter.removeObserver(terminateToken) }
        terminateToken = nil
    }

    private func attach() {
        guard preferences.isEnabled(.notifications) else { return }
        // Accessibility can be granted later, or revoked and granted again, which silently kills the observer.
        if pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.attach() }
            }
        }
        guard AXIsProcessTrusted() else { return dropObserver() }
        guard observer == nil else { return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else { return }
        let pid = app.processIdentifier
        var obs: AXObserver?
        guard AXObserverCreate(pid, notificationCallback, &obs) == .success, let obs else {
            log.error("AXObserverCreate failed"); return
        }
        let element = AXUIElementCreateApplication(pid)
        // A hung NotificationCenter must not stall our main thread on AX IPC.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
            let err = AXObserverAddNotification(obs, element, name as CFString, refcon)
            if err != .success { log.error("AddNotification \(name) failed: \(err.rawValue)") }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        seen += Self.banners(in: element).compactMap { Self.text($0, kAXIdentifierAttribute) }   // already up: not news
        // Drop the observer if the process dies so a relaunch can re-attach.
        terminateToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let a = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard a?.processIdentifier == pid else { return }
            MainActor.assumeIsolated { self?.dropObserver() }
        }
    }

    /// The first banner opens a window the size of the screen; later ones only change its layout. The texts are
    /// filled in a moment later. So: note where something happened, coalesce for 250 ms, then read the new banners.
    fileprivate func handle(_ element: AXUIElement) {
        guard preferences.isEnabled(.notifications) else { return }
        // Desktop widgets live in the same process and change all the time: only banners and their window count.
        let subrole = Self.text(element, kAXSubroleAttribute)
        guard Self.isBanner(subrole) || subrole == kAXSystemDialogSubrole
                || Self.window(of: element).map({ Self.text($0, kAXSubroleAttribute) == kAXSystemDialogSubrole }) == true
        else { return }
        if !pending.contains(where: { CFEqual($0, element) }) { pending.append(element) }
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            let found = self.pending.flatMap { Self.banners(in: $0) }
            self.pending = []
            self.mirror(found)
        }
    }

    private static func window(of element: AXUIElement) -> AXUIElement? {
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    private static func text(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }

    nonisolated static func isBanner(_ subrole: String?) -> Bool {
        subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert"
    }

    private static func banners(in element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        if isBanner(text(element, kAXSubroleAttribute)) { return [element] }
        guard depth < 8 else { return [] }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        return ((children as? [AXUIElement]) ?? []).flatMap { banners(in: $0, depth: depth + 1) }
    }

    /// Banners not seen before. Many at once is the opened Notification Center showing its history, not news.
    /// ponytail: up to 3 old ones would still be mirrored if they arrived before Isola ran; each only once.
    static func fresh(_ ids: [String], seen: [String]) -> [String] {
        var new: [String] = []
        for id in ids where !seen.contains(id) && !new.contains(id) { new.append(id) }
        return Set(ids).count > 3 ? [] : new
    }

    private func mirror(_ banners: [AXUIElement]) {
        let byID = Dictionary(banners.compactMap { b in Self.text(b, kAXIdentifierAttribute).map { ($0, b) } },
                              uniquingKeysWith: { first, _ in first })
        let new = Self.fresh(banners.compactMap { Self.text($0, kAXIdentifierAttribute) }, seen: seen)
        seen = (seen + byID.keys.filter { !seen.contains($0) }).suffix(500)
        for id in new {
            guard let banner = byID[id] else { continue }
            var texts: [String] = []
            var count = 0
            collect(banner, depth: 0, count: &count, into: &texts)
            guard let parsed = Self.parse(texts: texts) else { continue }
            let icon = AppLookup.path(named: parsed.app)
            model.post(IslandActivity(
                id: "notification.\(id)", priority: 35, duration: 5,
                kind: .message(symbol: "bell.fill", title: parsed.app ?? parsed.title,
                               subtitle: parsed.app == nil ? parsed.body : (parsed.body.map { "\(parsed.title): \($0)" } ?? parsed.title)),
                tint: .white, mark: .symbol(icon == nil ? "ellipsis.bubble.fill" : "bell.fill"), appPath: icon))
        }
    }

    private func collect(_ el: AXUIElement, depth: Int, count: inout Int, into texts: inout [String]) {
        guard depth < 12, count < 200 else { return }
        count += 1
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
        if role as? String == kAXStaticTextRole {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v)
            if let s = v as? String { texts.append(s) }
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &children)
        for child in (children as? [AXUIElement]) ?? [] { collect(child, depth: depth + 1, count: &count, into: &texts) }
    }

    private static let chrome: Set<String> = ["notification center", "options", "close", "clear", "clear all", "show", "show less", "show more"]

    static func parse(texts: [String], appNames: Set<String> = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName)))
        -> (app: String?, title: String, body: String?)? {
        var seen = Set<String>()
        var items: [String] = []
        for raw in texts {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !chrome.contains(t.lowercased()), seen.insert(t).inserted else { continue }
            items.append(t)
        }
        guard !items.isEmpty else { return nil }
        var app: String?
        if items.count > 1, appNames.contains(items[0]) { app = items.removeFirst() }
        return (app, items[0], items.count > 1 ? items[1...].joined(separator: " ") : nil)
    }
}

nonisolated private func notificationCallback(_ observer: AXObserver, _ element: AXUIElement, _ name: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let mirror = Unmanaged<NotificationMirror>.fromOpaque(refcon).takeUnretainedValue()
    // Observer source is added to the main run loop, so we are on the main thread.
    nonisolated(unsafe) let el = element
    MainActor.assumeIsolated { mirror.handle(el) }
}
