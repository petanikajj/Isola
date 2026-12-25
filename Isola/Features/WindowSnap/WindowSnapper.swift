import AppKit
import ApplicationServices

/// Tells a window drag from every other drag. All frames have their origin at the top left of the primary screen.
struct WindowDrag {
    let id: CGWindowID
    let pid: pid_t
    private(set) var frame: CGRect
    private(set) var isMoving = false
    private var sampled = Date.distantPast

    init(id: CGWindowID, pid: pid_t, frame: CGRect) { self.id = id; self.pid = pid; self.frame = frame }

    /// The origin changed and the size didn't since the last look. Not since the start: a tiled window gets its old
    /// size back as the drag begins.
    mutating func update(_ new: CGRect) {
        if new.size == frame.size, new.origin != frame.origin { isMoving = true }
        frame = new
    }

    /// Looks at the window again, at most 20 times a second, until it has moved.
    mutating func sample() {
        guard !isMoving, -sampled.timeIntervalSinceNow > 0.05 else { return }
        sampled = .now
        if let new = WindowSnapper.windows(.optionIncludingWindow, id).first?.frame { update(new) }
    }
}

/// Finds and moves other apps' windows. Moving them needs Accessibility, and waits for the other app to answer: that
/// happens off the main thread, or the island would stutter just as it changes.
nonisolated enum WindowSnapper {
    struct Info { let id: CGWindowID, pid: pid_t, frame: CGRect }

    /// Ordinary windows of other apps, front to back.
    static func windows(_ options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements],
                        _ relative: CGWindowID = kCGNullWindowID) -> [Info] {
        let list = CGWindowListCopyWindowInfo(options, relative) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return nil }
            return Info(id: id, pid: pid, frame: frame)
        }
    }

    /// Turns AppKit coordinates (origin bottom-left of the primary screen) into the window server's (top-left), and back.
    static func flip(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    @MainActor static func dragStarting(at point: CGPoint) -> WindowDrag? {
        guard let primary = NSScreen.screens.first else { return nil }
        let p = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        return windows().first { $0.frame.contains(p) }.map { WindowDrag(id: $0.id, pid: $0.pid, frame: $0.frame) }
    }

    /// The part of `screen` windows may cover: without the menu bar and the Dock.
    @MainActor static func area(of screen: NSScreen) -> CGRect {
        flip(screen.visibleFrame, primaryHeight: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY)
    }

    /// Moves a window to a spot in `area`; false if it can't be moved. `raise` also brings it forward.
    @concurrent @discardableResult
    static func place(_ id: CGWindowID, pid: pid_t, at spot: SnapSpot, in area: CGRect, raise: Bool = false) async -> Bool {
        guard let window = element(id, pid: pid),
              isSettable(window, kAXPositionAttribute) else { return false }
        let target = spot.frame(in: area)

        // Chrome and Electron animate or ignore changes while this is on.
        let app = application(pid)
        let enhanced = "AXEnhancedUserInterface" as CFString
        let wasEnhanced = copy(app, enhanced as String) as? Bool == true
        if wasEnhanced { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse) }
        defer { if wasEnhanced { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) } }

        // Twice: macOS limits the size to what fits where the window is at that moment.
        let resizable = isSettable(window, kAXSizeAttribute)
        if resizable { set(size: target.size, of: window) }
        let moved = set(origin: target.origin, of: window)
        if resizable { set(size: target.size, of: window) }
        if let size = size(of: window) {
            let origin = fitted(size, at: target, in: area)
            if origin != target.origin { set(origin: origin, of: window) }
        }
        if raise {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
        return moved
    }

    /// Where a window that won't take the spot's size goes: the spot's corner, shifted to stay on screen.
    static func fitted(_ size: CGSize, at target: CGRect, in area: CGRect) -> CGPoint {
        CGPoint(x: max(area.minX, min(target.minX, area.maxX - size.width)),
                y: max(area.minY, min(target.minY, area.maxY - size.height)))
    }

    /// The other windows on screen that can be moved, front to back.
    @concurrent static func others(than placed: CGWindowID) async -> [SnapWindow] {
        let listed = windows().filter { $0.id != placed }
        var apps: [pid_t: [(id: CGWindowID?, frame: CGRect?, element: AXUIElement)]] = [:]
        return listed.compactMap { info in
            guard let app = NSRunningApplication(processIdentifier: info.pid), app.activationPolicy == .regular else { return nil }
            let known = apps[info.pid] ?? elements(of: info.pid)
            apps[info.pid] = known
            guard let window = known.first(where: { matches($0, info.id, info.frame) })?.element,
                  copy(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  isSettable(window, kAXPositionAttribute) else { return nil }
            let title = copy(window, kAXTitleAttribute) as? String ?? ""
            return SnapWindow(id: info.id, pid: info.pid, title: title.isEmpty ? app.localizedName ?? "" : title)
        }
    }

    // MARK: Accessibility

    private typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    /// Private, so looked up at run time; without it windows are matched by their frame.
    private static let windowID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: WindowID.self) }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)   // a hung app must not freeze us
        return app
    }

    private static func elements(of pid: pid_t) -> [(id: CGWindowID?, frame: CGRect?, element: AXUIElement)] {
        (copy(application(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).map { window in
            AXUIElementSetMessagingTimeout(window, 0.25)
            var id: CGWindowID = 0
            if let windowID, windowID(window, &id) == .success { return (id, nil, window) }
            guard let origin = origin(of: window), let size = size(of: window) else { return (nil, nil, window) }
            return (nil, CGRect(origin: origin, size: size), window)
        }
    }

    private static func matches(_ window: (id: CGWindowID?, frame: CGRect?, element: AXUIElement),
                                _ id: CGWindowID, _ frame: CGRect?) -> Bool {
        window.id.map { $0 == id } ?? (window.frame != nil && window.frame == frame)
    }

    private static func element(_ id: CGWindowID, pid: pid_t) -> AXUIElement? {
        let frame = windows(.optionIncludingWindow, id).first?.frame
        return elements(of: pid).first { matches($0, id, frame) }?.element
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func origin(of window: AXUIElement) -> CGPoint? {
        var point = CGPoint.zero
        guard let value = copy(window, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(of window: AXUIElement) -> CGSize? {
        var size = CGSize.zero
        guard let value = copy(window, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    @discardableResult private static func set(origin: CGPoint, of window: AXUIElement) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    private static func set(size: CGSize, of window: AXUIElement) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
}
