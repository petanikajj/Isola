import AppKit
import SwiftUI

/// Borderless panel that floats over the menu bar. Nothing in it takes text, so it only becomes key if a control
/// asks for it: hovering the notch must not take the keyboard away from the app being typed in.
private final class NotchPanel: NSPanel {
    weak var model: IslandModel?
    override var canBecomeKey: Bool { model?.state == .expanded }
    override var canBecomeMain: Bool { false }
}

/// Buttons work on the first click although the panel isn't key.
private final class IslandHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class NotchWindowController {
    private let model: IslandModel
    private let preferences: Preferences
    private let media: MediaService
    private let panel = NotchPanel(contentRect: .zero,
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
    private var screen: NSScreen?
    private var geometry: NotchGeometry?
    private var tokens: [Any] = []          // event monitors + notification observers (live for app lifetime)
    private var hoverTask: Task<Void, Never>?
    private var hoverHapticTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var visibilityTask: Task<Void, Never>?
    private var dragChangeCount = 0         // drag pasteboard count at mouse-down
    private var isFileDrag = false
    private var dragStartedInside = false
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var snapStart: CGPoint?         // mouse-down that may turn into a window drag
    private var windowDrag: WindowDrag?
    private var otherWindows: Task<[SnapWindow], Never>?   // looked up while picking, so they are there at the drop
    private var swipe = IslandSwipe()
    private var swipeActive = false         // a two-finger gesture that began on the island is going on
    /// How long the cursor rests on an idle pretend notch before the island opens: long enough to click a menu under it.
    private static let pretendDwell = 0.5
    private var hoverBlocked = false       // a swipe closed or used the island: no hover-open until the cursor leaves
    /// The second click of a double-click on an alert mustn't open the island.
    private var alertClicked = Date.distantPast

    init(model: IslandModel, preferences: Preferences, media: MediaService, rootView: AnyView) {
        self.model = model
        self.preferences = preferences
        self.media = media

        panel.model = model
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true   // the mouse monitors turn this off when the cursor reaches the island

        let host = IslandHostingView(rootView: rootView)
        host.sizingOptions = []
        // The panel is rarely key; without an always-active tracking area it gets no mouseMoved events,
        // so the local monitor would miss the mouse leaving and leave a click-blocking dead zone.
        panel.acceptsMouseMovedEvents = true
        host.addTrackingArea(NSTrackingArea(rect: .zero,
                                            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: host, userInfo: nil))
        panel.contentView = host
    }

    func start() {
        reposition()
        installMouseMonitors()

        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleVisibilityUpdate() }
            })
        }
        model.style = preferences.islandStyle
        model.fillSnap = { [weak self] in self?.fillSnap(with: $0) }
        observePreferences()
    }

    // MARK: Geometry

    private func reposition() {
        guard let (screen, geometry) = NotchGeometry.current() else {
            self.screen = nil
            self.geometry = nil
            hide()
            return
        }
        self.screen = screen
        self.geometry = geometry
        model.notchSize = geometry.notchRect.size
        model.hasNotch = !geometry.isPretend

        let size = CGSize(width: IslandModel.maxExpandedWidth(notchHeight: geometry.notchRect.height) + 80,
                          height: IslandModel.maxExpandedHeight(notchHeight: geometry.notchRect.height) + 40)
        panel.setFrame(CGRect(x: geometry.notchRect.midX - size.width / 2,
                              y: geometry.screenFrame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
        updateVisibility()
        if let hit = hitRects() { panel.ignoresMouseEvents = !(isInside(hit) || model.isFileDragActive) }
    }

    // MARK: Mouse

    private func installMouseMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .mouseExited, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        tokens.append(NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handleMouse(type) }
        } as Any)
        tokens.append(NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handleMouse(type) }
            return event
        } as Any)
        tokens.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            nonisolated(unsafe) let scroll = event
            return MainActor.assumeIsolated { self?.swallowsScroll(scroll) == true } ? nil : event
        } as Any)
    }

    /// Where the cursor counts as "on the island". Usually one padded rect; for the open Floating card it is
    /// the card plus a notch-wide bridge, so the empty menu-bar strip beside the notch stays clickable.
    private func hitRects() -> [CGRect]? {
        guard let geometry else { return nil }
        let island = geometry.islandRect(size: model.size)
        if model.style == .floating, model.state == .expanded {
            let inset = model.notchSize.height + 6
            let card = CGRect(x: island.minX - 12, y: island.minY - 12,
                              width: island.width + 24, height: island.height - inset + 12)
            let bridge = CGRect(x: geometry.notchRect.minX - 6, y: card.maxY,
                                width: geometry.notchRect.width + 12, height: inset)
            return [card, bridge]
        }
        // 8 pt covers the hover "squish" growth (4 pt tall, a little more with spring overshoot).
        let pad: CGFloat = model.state == .expanded ? 12 : 8
        return [island.insetBy(dx: -pad, dy: -pad)]
    }

    private func isInside(_ rects: [CGRect], at p: CGPoint = NSEvent.mouseLocation) -> Bool {
        rects.contains { $0.contains(p) }
    }

    private func handleMouse(_ type: NSEvent.EventType) {
        guard panel.isVisible, let hit = hitRects() else { return }
        trackFileDrag(type)
        if trackWindowDrag(type) { return }
        // A drag that began on the island (the seek bar, a Shelf file) stays with it wherever the cursor goes.
        let dragging = dragStartedInside && NSEvent.pressedMouseButtons & 1 != 0
        let inside = isInside(hit) || model.isFileDragActive || dragging
        // Idle on a pretend notch the island is invisible and app menus may sit under it: clicks go to them, and
        // only resting there opens it. (With open-on-hover off a click still has to, or nothing could.)
        let passThrough = model.idleHidden && preferences.openOnHover
        let tookClicks = !panel.ignoresMouseEvents
        panel.ignoresMouseEvents = !inside || passThrough
        // An alert that a click answers. Only looked up over the island: this runs on every mouse move.
        let target = inside ? model.clickTarget(isRunning: DevActivities.isRunning) : nil
        let hovering = inside && model.state != .expanded
        if model.isHovering != hovering {
            model.isHovering = hovering
            hoverHapticTask?.cancel()
            // Only tick if the cursor rests on the island for a moment, not when it sweeps past the notch
            // on its way across the menu bar (and never for a file drag).
            if hovering, !model.isFileDragActive, !passThrough {
                hoverHapticTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, let self, self.model.isHovering else { return }
                    Haptics.play(.hover, self.preferences)
                }
            }
        }

        if type == .leftMouseDown, passThrough, inside {
            cancelHover()
            hoverBlocked = true   // the click was for a menu; don't open over it
        } else if type == .leftMouseDown {
            if inside {
                // Not when the click went to the app below: an alert can appear under a resting pointer.
                if tookClicks, let target, let id = model.current?.id, DevActivities.bringForward(target) {
                    alertClicked = .now
                    model.dismiss(id: id)
                    cancelHover()
                    hoverBlocked = true   // don't open under the pointer that just clicked
                } else if preferences.openOnClick, model.state != .expanded,
                          -alertClicked.timeIntervalSinceNow > NSEvent.doubleClickInterval { expand() }
            } else if model.state == .expanded {
                collapse()
                return
            }
        }

        if inside {
            cancelClose()
            model.isPinnedOpen = false
            // No opening on hover over a clickable alert: the island would be open before the click.
            if model.state != .expanded, preferences.openOnHover, hoverTask == nil, !swipeActive, !hoverBlocked,
               target == nil {
                hoverTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(passThrough ? Self.pretendDwell : self?.preferences.hoverDelay ?? 0.15))
                    guard !Task.isCancelled, let self else { return }
                    self.hoverTask = nil
                    // Asked again: an alert can arrive while the pointer is already resting here.
                    guard self.model.clickTarget(isRunning: DevActivities.isRunning) == nil else { return }
                    if self.model.state != .expanded { self.expand() }
                }
            }
        } else {
            cancelHover()
            hoverBlocked = false
            if swipeActive { swipeActive = false; media.pull = 0 }   // the gesture's end went to another window
            if model.state == .expanded, !model.isFileDragActive, !model.isPinnedOpen, closeTask == nil {
                closeTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(0.35))
                    guard !Task.isCancelled, let self else { return }
                    self.closeTask = nil
                    if !self.model.isPinnedOpen { self.collapse() }
                }
            }
        }
    }

    /// A file drag started elsewhere: the drag pasteboard changed since mouse-down and carries file URLs.
    /// Never relies on seeing the mouse-up: a drop or Esc inside a drag session swallows it, so the
    /// button state is checked on every event instead (otherwise the drop zone could get stuck open).
    private func trackFileDrag(_ type: NSEvent.EventType) {
        let drag = dragPasteboard
        if type == .leftMouseDown {
            dragChangeCount = drag.changeCount
            isFileDrag = false
            // A drag that starts on the island is a Shelf file being dragged out, not an incoming one.
            dragStartedInside = hitRects().map { isInside($0) } ?? false
        }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            isFileDrag = false
            if model.isFileDragActive { model.isFileDragActive = false }
            return
        }
        guard type == .leftMouseDragged else { return }
        if !isFileDrag, !dragStartedInside, drag.changeCount != dragChangeCount, drag.types?.contains(.fileURL) == true {
            isFileDrag = true
        }
        let near = isFileDrag && preferences.isEnabled(.shelf)
            && (geometry?.islandRect(size: model.size).insetBy(dx: -40, dy: -40).contains(NSEvent.mouseLocation) ?? false)
        if model.isFileDragActive != near { model.isFileDragActive = near }
        guard near else { return }
        panel.ignoresMouseEvents = false
        cancelClose()
        model.snap = nil   // the drop zone goes over the widgets, not over an offer of windows
        if model.state != .expanded { expand() }
    }

    // MARK: Window snapping

    /// Shows the layouts while another app's window is dragged into the notch, and snaps it when it is let go on one.
    /// True while a window is being dragged: nothing else in the island should react to the mouse then.
    private func trackWindowDrag(_ type: NSEvent.EventType) -> Bool {
        let point = NSEvent.mouseLocation
        if type == .leftMouseDown {
            windowDrag = nil
            snapStart = preferences.isEnabled(.windowSnap) && !dragStartedInside && Permissions.accessibility ? point : nil
            return false
        }
        guard type != .leftMouseUp, NSEvent.pressedMouseButtons & 1 != 0 else {
            let dragged = windowDrag
            windowDrag = nil
            snapStart = nil
            guard case .picking = model.snap else { return false }
            // A mouse-up that never came here isn't a drop.
            if type == .leftMouseUp, let dragged, let spot = snapSpot(at: point) {
                drop(dragged, at: spot)
            } else {
                endSnap()
            }
            return true
        }
        guard type == .leftMouseDragged, !isFileDrag else { return windowDrag?.isMoving == true }
        if let start = snapStart {   // the first move: looked up now, so plain clicks cost nothing
            snapStart = nil
            windowDrag = WindowSnapper.dragStarting(at: start)
        }
        windowDrag?.sample()
        guard windowDrag?.isMoving == true, let geometry else { return false }
        if case let .picking(old) = model.snap {
            if hitRects().map({ isInside($0, at: point) }) == true {
                let spot = snapSpot(at: point)
                if spot != old {
                    model.snap = .picking(spot)
                    if spot != nil { Haptics.play(.hover, preferences) }
                }
            } else {
                collapse()   // dragged away again
            }
        } else if geometry.snapTrigger.contains(point) {
            cancelClose()
            model.snap = .picking(nil)
            if let id = windowDrag?.id { otherWindows = Task { await WindowSnapper.others(than: id) } }
            expand()
        }
        return true
    }

    private func snapSpot(at point: CGPoint) -> SnapSpot? {
        guard let geometry else { return nil }
        let island = geometry.islandRect(size: model.size), origin = model.contentOrigin
        return SnapPicker.spot(at: CGPoint(x: point.x - island.minX - origin.x, y: island.maxY - point.y - origin.y))
    }

    private func drop(_ window: WindowDrag, at spot: SnapSpot) {
        guard let screen else { return endSnap() }
        let area = WindowSnapper.area(of: screen), filled = [spot.cell], others = otherWindows
        let placing = Task { await WindowSnapper.place(window.id, pid: window.pid, at: spot, in: area) }
        guard SnapPhase.nextCell(spot.layout, filled: filled) != nil else { return endSnap() }
        // The layout slides over at once; the windows follow when they are known, usually right away.
        let waiting = SnapPhase.offering(spot.layout, filled: filled, windows: [])
        model.snap = waiting
        panel.ignoresMouseEvents = false   // the pointer is on the island and may click before it moves again
        Task {
            let windows = await others?.value ?? []
            if model.snap == waiting { offer(spot.layout, filled: filled, windows: windows) }
            if await !placing.value, case .offering(spot.layout, filled, _) = model.snap { endSnap() }
        }
    }

    /// A click on an offered window. The island moves on without waiting for it: the list only has windows that can move.
    private func fillSnap(with window: SnapWindow) {
        guard let screen, case .offering(let layout, var filled, let windows) = model.snap,
              let cell = SnapPhase.nextCell(layout, filled: filled) else { return }
        let area = WindowSnapper.area(of: screen), spot = SnapSpot(layout: layout, cell: cell)
        Task { await WindowSnapper.place(window.id, pid: window.pid, at: spot, in: area, raise: true) }
        filled.append(cell)
        offer(layout, filled: filled, windows: windows.filter { $0.id != window.id })
    }

    private func offer(_ layout: SnapLayout, filled: [Int], windows: [SnapWindow]) {
        guard let phase = SnapPhase.offer(layout, filled: filled, windows: windows) else { return endSnap() }
        model.snap = phase
    }

    /// Walks through a snap without a mouse: the layouts, the app's front window on the right half, then the offer,
    /// filled with the same app's next window.
    func testSnap(app name: String) async {
        let mine = { NSRunningApplication(processIdentifier: $0)?.localizedName == name }
        guard let window = WindowSnapper.windows().first(where: { mine($0.pid) }) else { return }
        model.snap = .picking(SnapSpot(layout: .halves, cell: 1))
        model.isPinnedOpen = true
        otherWindows = Task { await WindowSnapper.others(than: window.id) }
        expand()
        try? await Task.sleep(for: .seconds(4))
        drop(WindowDrag(id: window.id, pid: window.pid, frame: window.frame), at: SnapSpot(layout: .halves, cell: 1))
        try? await Task.sleep(for: .seconds(4))
        if case let .offering(_, _, windows)? = model.snap, let next = windows.first(where: { mine($0.pid) }) { fillSnap(with: next) }
    }

    private func endSnap() {
        collapse()
        hoverBlocked = true   // the pointer still rests on the notch; don't open again under it
    }

    // MARK: Swipes

    /// Two-finger swipes arrive as scroll events, and the panel gets them while the cursor is over the island.
    /// True keeps the event from the views: a gesture is the island's from its first event on. If the widget strip
    /// saw the start, AppKit would let it track the rest by itself and no more events would come by here.
    private func swallowsScroll(_ event: NSEvent) -> Bool {
        // The offered windows scroll sideways.
        guard model.snap == nil, preferences.swipeGestures, event.hasPreciseScrollingDeltas, event.window === panel else { return false }
        guard event.momentumPhase == [], !event.phase.contains(.mayBegin) else { return true }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swipeActive = false
            media.pull = 0
            return true
        }
        guard panel.isVisible, NSEvent.pressedMouseButtons == 0, !model.isFileDragActive, !isFileDrag,
              let hit = hitRects(), isInside(hit, at: panel.convertPoint(toScreen: event.locationInWindow)) else { return false }
        if event.phase.contains(.began) {
            swipe.begin()
            swipeActive = true
            cancelHover()   // resting on the notch opens it; a swipe should decide instead
            return true
        }
        guard swipeActive, event.phase.contains(.changed) else { return false }
        let canSkip = preferences.isEnabled(.media) && media.nowPlaying != nil
        let direction = swipe.move(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                   inverted: event.isDirectionInvertedFromDevice)
        // The cover follows the fingers; when the swipe counts it leaves from where they are, exactly as after a click.
        if direction == nil { media.pull = canSkip && !media.coverGone ? swipe.pull : 0 }
        guard let direction, let action = IslandSwipe.action(for: direction, state: model.state, canSkip: canSkip) else { return true }
        // Without this the cursor, still resting on the island, would open it again a moment later.
        if action == .close || action != .open && model.state != .expanded { hoverBlocked = true }
        switch action {
        case .open: expand()
        case .close: collapse()
        case .next: media.next()
        case .previous: media.previous()
        }
        return true
    }

    private func cancelHover() { hoverTask?.cancel(); hoverTask = nil }
    private func cancelClose() { closeTask?.cancel(); closeTask = nil }

    private func expand() {
        cancelHover()
        model.expand()
    }

    private func collapse() {
        cancelHover()
        cancelClose()
        model.collapse()
        // The island just shrank; let clicks pass through if the mouse is no longer over it.
        if let hit = hitRects() {
            let inside = isInside(hit)
            panel.ignoresMouseEvents = !inside
            model.isHovering = inside   // no hover haptic: the cursor never left
        }
    }

    // MARK: Fullscreen visibility

    private func observePreferences() {
        withObservationTracking {
            _ = preferences.fullscreenBehavior
            _ = preferences.fullscreenAllowedBundleIDs
            _ = preferences.islandStyle
        } onChange: { [weak self] in
            // onChange fires before the new value lands, so hop to the next turn.
            Task { @MainActor [weak self] in
                self?.model.style = self?.preferences.islandStyle ?? .notch
                self?.updateVisibility()
                self?.observePreferences()
            }
        }
    }

    /// Re-check now and once more after the space/app switch animation settles.
    private func scheduleVisibilityUpdate() {
        updateVisibility()
        visibilityTask?.cancel()
        visibilityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled else { return }
            self?.updateVisibility()
        }
    }

    private func updateVisibility() {
        guard let screen else { hide(); return }
        let visible: Bool
        switch preferences.fullscreenBehavior {
        case .show: visible = true
        case .hide: visible = !fullscreen(on: screen).active
        case .perApp:
            let (active, app) = fullscreen(on: screen)
            visible = !active || (app?.bundleIdentifier).map(preferences.fullscreenAllowedBundleIDs.contains) == true
        }
        if visible {
            panel.orderFrontRegardless()
            model.isShown = true
        } else {
            hide()
        }
    }

    private func hide() {
        cancelHover()
        cancelClose()
        hoverHapticTask?.cancel()
        panel.orderOut(nil)
        panel.ignoresMouseEvents = true
        model.isShown = false
        model.isHovering = false
        model.isFileDragActive = false
        windowDrag = nil
        snapStart = nil
        swipeActive = false
        media.pull = 0
        if model.state == .expanded { model.collapse() }
    }

    /// Whether something is fullscreen on `screen`, and which app. The app comes from the screen's front window, not
    /// from the frontmost app, which may be on another display.
    private func fullscreen(on screen: NSScreen) -> (active: Bool, app: NSRunningApplication?) {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        guard let primary = NSScreen.screens.first else { return (false, nil) }
        // AppKit (origin bottom-left) -> CoreGraphics (origin top-left of the primary screen).
        let cgFrame = WindowSnapper.flip(screen.frame, primaryHeight: primary.frame.maxY)
        let front = list.lazy.compactMap { info -> (pid: pid_t, bounds: CGRect)? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, info[kCGWindowLayer as String] as? Int == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return nil }
            return (pid, bounds)
        }.first { Self.covers($0.bounds, cgFrame) }
        // Fullscreen windows start below the notch, so their frame looks like a zoomed window's: ask the space.
        // Games may instead cover the whole screen with a borderless window in a normal space.
        return (FullscreenSpace.isCurrent(on: screen) || front?.bounds == cgFrame,
                front.flatMap { NSRunningApplication(processIdentifier: $0.pid) } ?? NSWorkspace.shared.frontmostApplication)
    }

    /// At least a third of the screen: one side of a split view counts, a toolbar strip doesn't.
    static func covers(_ window: CGRect, _ screen: CGRect) -> Bool {
        let common = window.intersection(screen)
        return !common.isNull && common.width * common.height >= screen.width * screen.height / 3
    }
}

/// Asks the window server (private, so looked up at runtime) whether a screen's current space is a fullscreen one.
enum FullscreenSpace {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Spaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    static func isCurrent(on screen: NSScreen) -> Bool {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let connection = dlsym(handle, "CGSMainConnectionID"), let copy = dlsym(handle, "CGSCopyManagedDisplaySpaces"),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
              let displays = unsafeBitCast(copy, to: Spaces.self)(unsafeBitCast(connection, to: Connection.self)())?
                  .takeRetainedValue() as? [[String: Any]] else { return false }
        return isFullscreen(displays, displayID: CFUUIDCreateString(nil, uuid) as String)
    }

    /// Type 4 is a fullscreen space. Without "Displays have separate Spaces" there is one entry, named "Main".
    static func isFullscreen(_ displays: [[String: Any]], displayID: String) -> Bool {
        let display = displays.first { $0["Display Identifier"] as? String == displayID }
            ?? displays.first { $0["Display Identifier"] as? String == "Main" }
        return (display?["Current Space"] as? [String: Any])?["type"] as? Int == 4
    }
}
