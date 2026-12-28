import Foundation
import Observation

nonisolated enum IslandState: Equatable { case compact, peek, expanded }

enum ActivityTint: Equatable { case white, orange, green, red, yellow, mint, blue, purple, accent }

struct IslandActivity: Identifiable, Equatable {
    let id: String                 // stable key; posting the same id replaces the old one
    var priority: Int              // higher wins
    var duration: TimeInterval?    // nil = stays until dismissed
    var kind: Kind
    var tint: ActivityTint = .white
    /// The picture on the right; nil: the left one says it all.
    var mark: PopupMark? = nil
    /// App icon for the left side instead of the symbol.
    var appPath: String? = nil
    /// Bundle id of the app a click brings forward.
    var opens: String? = nil

    /// Turns a device card back into the plain peek.
    mutating func dropCard() {
        if case var .device(event) = kind, event.card { event.card = false; kind = .device(event) }
    }

    enum Kind: Equatable {
        case hud(symbol: String, value: Double?, label: String)      // value 0...1 draws a level bar
        case message(symbol: String, title: String, subtitle: String?)
        case nowPlaying                                              // drawn by the island from MediaService
        case device(DeviceEvent)                                     // Bluetooth connect/disconnect

        /// Something new to tell the user (pulse + haptic every time), as opposed to a level that repeats.
        var announces: Bool {
            switch self {
            case .message, .device: true
            case .hud, .nowPlaying: false
            }
        }
    }
}

@Observable final class IslandModel {
    static let peekWing: CGFloat = 56
    /// Width the widget strip is designed for: Now Playing + 8 + Shelf (352 pt).
    static let contentWidth: CGFloat = IslandLayout.largeCard + 8 + IslandLayout.smallCard
    /// Gap between the notch strip and the cards.
    static let topGap: CGFloat = 2

    /// Gap between the cards and the island's visible edge (measured from the shape's body, not the frame).
    static let contentPadding: CGFloat = 12

    static func sideInset(style: IslandStyle, notchHeight: CGFloat) -> CGFloat {
        shapeParams(style: style, state: .expanded, notchHeight: notchHeight).ear + contentPadding
    }

    /// Widest the island ever gets across styles; sizes the window panel.
    static func maxExpandedWidth(notchHeight: CGFloat) -> CGFloat {
        IslandStyle.allCases.map { contentWidth + 2 * sideInset(style: $0, notchHeight: notchHeight) }.max() ?? 460
    }

    /// True while a file is being dragged near the island; the window controller keeps it expanded.
    var isFileDragActive = false
    /// Window snapping takes over the open island: picking a spot, then offering windows for the rest.
    var snap: SnapPhase?
    /// Puts a window in the next empty spot (set by the window controller).
    @ObservationIgnored var fillSnap: ((SnapWindow) -> Void)?
    var notchSize = CGSize(width: 185, height: 32)
    private(set) var state: IslandState = .compact
    /// Sorted by priority desc, then most recently posted first.
    private(set) var activities: [IslandActivity] = []
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]

    var current: IslandActivity? { activities.first }

    /// The app a click on the closed island brings forward; nil when a click just opens the island.
    func clickTarget(isRunning: (String) -> Bool) -> String? {
        guard state != .expanded, let id = current?.opens, isRunning(id) else { return nil }
        return id
    }

    /// One picture each side.
    static let pictureWing: CGFloat = 46

    /// Now Playing only shows the artwork and the bars, so its wings are narrower than a HUD's.
    static let mediaWing: CGFloat = 40

    static func wing(for activity: IslandActivity?) -> CGFloat {
        switch activity?.kind {
        case .message: pictureWing
        case .nowPlaying: mediaWing
        case let .device(event): event.card ? deviceCardSide : pictureWing
        default: peekWing
        }
    }

    /// A connecting device's sides: its battery left of the notch, the model right of it.
    /// Less the shape's ear and the margins, the model gets about 32 pt.
    static let deviceCardSide: CGFloat = 46

    /// The current activity is a connecting device and the island isn't open: battery and model flank the notch.
    var showsDeviceCard: Bool {
        guard state == .peek, case let .device(event)? = current?.kind else { return false }
        return event.card
    }

    /// Pill/floating extras, kept here so tests can check them without UI.
    static let floatingGap: CGFloat = 6
    /// Top row 22 + gap + cards + bottom padding.
    static let floatingCardHeight: CGFloat = floatingTopRow + topGap + IslandLayout.cardHeight + contentPadding

    var style: IslandStyle = .notch
    /// Cursor is over the closed/peek island (set by the window controller).
    var isHovering = false
    /// The panel is on screen; false while hidden in fullscreen (set by the window controller).
    var isShown = true
    /// False on a screen without a notch, where the island sits on a pretend one (set by the window controller).
    var hasNotch = true
    /// Without a notch the idle shape would cover app menus, so it shows only while something is happening.
    var idleHidden: Bool { !hasNotch && state == .compact && !isFileDragActive }

    /// Tallest the island ever gets across styles; sizes the window panel.
    static func maxExpandedHeight(notchHeight: CGFloat) -> CGFloat {
        IslandStyle.allCases.map { expandedHeight(style: $0, notchHeight: notchHeight) }.max() ?? 200
    }

    /// Notch strip + gap + cards + bottom padding (floating: the card hangs below the notch).
    static func expandedHeight(style: IslandStyle, notchHeight: CGFloat) -> CGFloat {
        style == .floating ? notchHeight + floatingGap + floatingCardHeight
                           : notchHeight + topGap + IslandLayout.cardHeight + contentPadding
    }

    /// Top row of the open Floating card; the other styles have the notch strip there.
    static let floatingTopRow: CGFloat = 22

    /// Where the open island's content (contentWidth x cardHeight) starts, from the island's top left corner.
    var contentOrigin: CGPoint {
        let open = Self.size(style: style, state: .expanded, notchSize: notchSize, wing: Self.wing(for: current))
        let top = style == .floating ? notchSize.height + Self.floatingGap + Self.floatingTopRow : notchSize.height
        return CGPoint(x: (open.width - Self.contentWidth) / 2, y: top + Self.topGap)
    }

    static func size(style: IslandStyle, state: IslandState, notchSize: CGSize, wing: CGFloat) -> CGSize {
        let pillExtra = style == .pill ? notchSize.height : 0   // round ends reach past the notch
        let peekWidth = notchSize.width + 2 * wing + pillExtra
        switch state {
        case .compact: return CGSize(width: notchSize.width + pillExtra, height: notchSize.height)
        case .peek: return CGSize(width: peekWidth, height: notchSize.height)
        case .expanded:
            let height = expandedHeight(style: style, notchHeight: notchSize.height)
            let width = contentWidth + 2 * sideInset(style: style, notchHeight: notchSize.height)
            return CGSize(width: max(width, peekWidth), height: height)
        }
    }

    static func shapeParams(style: IslandStyle, state: IslandState,
                            notchHeight: CGFloat) -> (ear: CGFloat, top: CGFloat, bottom: CGFloat, inset: CGFloat) {
        let notch: (CGFloat, CGFloat, CGFloat, CGFloat) = switch state {
        case .compact: (6, 0, 10, 0)
        case .peek: (6, 0, 12, 0)
        case .expanded: (6, 0, 22, 0)   // small ears: each point of ear costs 2 pt of width
        }
        switch (style, state) {
        case (.notch, _), (.floating, .compact), (.floating, .peek): return notch
        case (.pill, .expanded): return (0, 30, 30, 0)
        case (.pill, _): return (0, notchHeight / 2, notchHeight / 2, 0)
        case (.floating, .expanded): return (0, 26, 26, notchHeight + floatingGap)
        }
    }

    var size: CGSize {
        Self.size(style: style, state: state, notchSize: notchSize, wing: Self.wing(for: current))
    }

    var shapeParams: (ear: CGFloat, top: CGFloat, bottom: CGFloat, inset: CGFloat) {
        Self.shapeParams(style: style, state: state, notchHeight: notchSize.height)
    }

    /// Bumped on every post (even a re-post of the same id), so the view can react to "something new
    /// arrived" rather than to the current id changing — which also happens when an old one resurfaces.
    private(set) var postSerial = 0
    private(set) var lastPosted: IslandActivity?

    /// Id of the current activity just before the latest post (nil if there was none).
    private(set) var previousCurrentID: String?

    /// Bloop only for something that is actually new: not while expanded, and not for a HUD that is
    /// already showing (key repeats). Messages always pulse.
    static func shouldPulse(posted: IslandActivity, previousCurrentID: String?, state: IslandState) -> Bool {
        guard state != .expanded else { return false }
        // The device card already springs open; a bloop on top of that reads as a stutter.
        if case let .device(event) = posted.kind, event.card { return false }
        if posted.kind.announces { return true }
        return posted.id != previousCurrentID
    }

    func post(_ activity: IslandActivity) {
        var activity = activity
        if state == .expanded { activity.dropCard() }   // the open island already shows it; no card on collapse
        previousCurrentID = current?.id
        postSerial += 1
        lastPosted = activity
        timers.removeValue(forKey: activity.id)?.cancel()
        activities.removeAll { $0.id == activity.id }
        // Insert ahead of everything with equal or lower priority => newest first within a priority.
        let index = activities.firstIndex { $0.priority <= activity.priority } ?? activities.endIndex
        activities.insert(activity, at: index)
        // Outranked, the card ends: when it resurfaces it's the plain peek, not a second spin-in.
        if index == 0 { for i in activities.indices.dropFirst() { activities[i].dropCard() } }
        if state == .compact { state = .peek }

        if let duration = activity.duration {
            let id = activity.id
            timers[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.dismiss(id: id)
            }
        }
    }

    /// Changes a popup that is up without announcing it again.
    func update(_ activity: IslandActivity) {
        guard let i = activities.firstIndex(where: { $0.id == activity.id }) else { return post(activity) }
        activities[i] = activity
    }

    func dismiss(id: String) {
        timers.removeValue(forKey: id)?.cancel()
        activities.removeAll { $0.id == id }
        if activities.isEmpty && state == .peek { state = .compact }
    }

    func expand() {
        state = .expanded
        // Opening the island ends the device card; collapsing again shows the plain peek, not the card.
        for i in activities.indices { activities[i].dropCard() }
    }

    /// Widget the strip should scroll to; IslandView clears it once it has.
    var spotlight: Feature?
    /// Opened by a hotkey with the cursor elsewhere: skip the hover-out collapse until the cursor
    /// enters the island or the island collapses.
    var isPinnedOpen = false

    /// Opens a widget that lives in the menu bar panel instead of the island (set by AppDelegate).
    @ObservationIgnored var openExtra: ((Feature) -> Void)?

    func show(_ feature: Feature) {
        guard feature.livesInIsland else { openExtra?(feature); return }
        spotlight = feature
        isPinnedOpen = true
        expand()
    }

    func collapse() {
        isPinnedOpen = false
        spotlight = nil
        snap = nil
        state = activities.isEmpty ? .compact : .peek
    }
}
