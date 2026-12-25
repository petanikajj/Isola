import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct IslandView: View {
    let model: IslandModel
    let preferences: Preferences
    let onOpenSettings: () -> Void
    @Environment(MediaService.self) private var media
    @Environment(ShelfStore.self) private var shelf
    @Environment(CalendarService.self) private var calendar
    /// Smart Context order, refreshed each time the island expands (not per frame).
    @State private var smartContext = ContextSnapshot.none

    /// What the drawn island currently looks like. Width and height are driven by separate springs
    /// so the island stretches like the iPhone's Dynamic Island.
    private struct Drawn: Equatable {
        var width: CGFloat, height: CGFloat
        var curves: Curves
    }
    private struct Curves: Equatable { var ear: CGFloat, top: CGFloat, bottom: CGFloat, inset: CGFloat }
    /// Changes that should animate; anything else (e.g. the notch size arriving at launch) snaps.
    private struct Key: Equatable {
        var state: IslandState, style: IslandStyle, activity: String?, hover: Bool, card: Bool
        /// The same activity can change its wing (a device that disconnects while its peek shows): that morphs too.
        var wing: CGFloat
    }

    // Three separate @State values on purpose: a state value carries ONE transaction per update, so width
    // and height in a single struct would both get whichever spring was applied last (no stretch).
    @State private var drawnWidth: CGFloat
    @State private var drawnHeight: CGFloat
    @State private var drawnCurves: Curves
    private var drawn: Drawn { Drawn(width: drawnWidth, height: drawnHeight, curves: drawnCurves) }
    @State private var key: Key
    @State private var pulses = 0

    init(model: IslandModel, preferences: Preferences, onOpenSettings: @escaping () -> Void) {
        self.model = model
        self.preferences = preferences
        self.onOpenSettings = onOpenSettings
        let start = Self.target(model: model, grow: false)
        _drawnWidth = State(initialValue: start.width)
        _drawnHeight = State(initialValue: start.height)
        _drawnCurves = State(initialValue: start.curves)
        _key = State(initialValue: Self.key(model: model, hover: false))
    }

    private var motion: IslandAnimation { preferences.islandAnimation }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private static let reduced = Animation.easeInOut(duration: 0.2)

    private var contentIn: Animation { reduceMotion ? Self.reduced : motion.contentIn }
    private var contentOut: Animation { reduceMotion ? Self.reduced : motion.contentOut }

    private func morph(opening: Bool) -> (width: Animation, height: Animation) {
        reduceMotion ? (Self.reduced, Self.reduced) : motion.morph(opening: opening)
    }

    private static func target(model: IslandModel, grow: Bool) -> Drawn {
        let p = model.shapeParams, s = model.size
        return Drawn(width: s.width + (grow ? 8 : 0), height: s.height + (grow ? 4 : 0),
                     curves: Curves(ear: p.ear, top: p.top, bottom: p.bottom, inset: p.inset))
    }

    private static func key(model: IslandModel, hover: Bool) -> Key {
        Key(state: model.state, style: model.style, activity: model.current?.id, hover: hover,
            card: model.showsDeviceCard, wing: IslandModel.wing(for: model.current))
    }

    /// Squish: grow slightly while hovered (anchored at the top, springs back).
    private var grows: Bool { hoverActive && preferences.hoverEffect == .squish && !reduceMotion }

    private func retarget() {
        let new = Self.target(model: model, grow: grows)
        let newKey = Self.key(model: model, hover: hoverActive)
        guard new != drawn else { key = newKey; return }
        if newKey == key {   // not a user-visible change (e.g. notch size updated): snap
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { drawnWidth = new.width; drawnHeight = new.height; drawnCurves = new.curves }
            return
        }
        let opening = newKey.style != key.style || new.width > drawn.width
            || (new.width == drawn.width && new.height >= drawn.height)
        // Closing from expanded: let the cards blur out first, then shrink (iPhone order).
        // The device card gets a little longer: it is one big piece, and shrinking under it reads as a pop.
        let closingCard = key.card && !newKey.card
        let closingCards = (key.state == .expanded && newKey.state != .expanded || closingCard) && !reduceMotion
        key = newKey
        var m = morph(opening: opening)
        if closingCards {
            let wait = closingCard ? 0.1 : 0.06
            m = (m.width.delay(wait), m.height.delay(wait))
        }
        withAnimation(m.width) { drawnWidth = new.width }
        withAnimation(m.height) { drawnHeight = new.height; drawnCurves = new.curves }
    }

    private var contentTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .modifier(active: BlurFade(radius: 10, opacity: 0, scale: 0.92), identity: .identity)
                .animation(contentIn),
            removal: .modifier(active: BlurFade(radius: 8, opacity: 0, scale: 1), identity: .identity)
                .animation(contentOut))
    }

    /// The device card shrinks a little as it blurs away, so the island closing after it doesn't cut it off.
    private var cardTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .modifier(active: BlurFade(radius: 10, opacity: 0, scale: 0.92), identity: .identity)
                .animation(contentIn),
            removal: .modifier(active: BlurFade(radius: 10, opacity: 0, scale: 0.94), identity: .identity)
                .animation(.easeOut(duration: 0.16)))
    }

    /// Wing that grows out of the camera area: `offset` is where it starts, toward the notch.
    private func wingTransition(offset: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .modifier(active: BlurFade(radius: 6, opacity: 0, offsetX: offset), identity: .identity)
                .animation(contentIn),
            removal: .modifier(active: BlurFade(radius: 6, opacity: 0), identity: .identity)
                .animation(contentOut))
    }

    /// Plain blur crossfade: one activity replacing another, banner swaps.
    private var swap: AnyTransition { wingTransition(offset: 0) }

    var body: some View {
        VStack(spacing: 0) {
            island
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Target params, used for layout; `drawn` carries the animated values for the silhouette.
    private var params: (ear: CGFloat, top: CGFloat, bottom: CGFloat, inset: CGFloat) { model.shapeParams }
    /// Horizontal room the shape's own curvature takes from the content.
    private var endInset: CGFloat { params.ear + params.top }
    private var hoverActive: Bool { model.isHovering && model.state != .expanded }
    private var isFloatingOpen: Bool { model.style == .floating && model.state == .expanded }

    private var shape: IslandShape {
        IslandShape(ear: drawnCurves.ear, topRadius: drawnCurves.top, bottomRadius: drawnCurves.bottom,
                    topInset: drawnCurves.inset)
    }

    private var island: some View {
        // An overlay, not a stack: the open content has a fixed size, and in a stack it would push the shape to that
        // size at once instead of letting the springs stretch it.
        background
            .frame(width: drawnWidth, height: drawnHeight)
            .overlay(alignment: .top) {
                // Its own stack: without one there is room for a single view, and the old content is cut off, not blurred out.
                ZStack(alignment: .top) { content }
                    .animation(contentIn, value: model.state)
                    .animation(contentIn, value: model.current?.id)
                    .frame(width: drawnWidth, height: drawnHeight, alignment: .top)
                    .clipShape(shape)
            }
        .opacity(model.idleHidden ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: model.idleHidden)
        .contentShape(shape)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            model.isFileDragActive = false   // the drag session swallows the mouse-up
            guard preferences.isEnabled(.shelf) else { return false }
            return shelf.add(providers: providers)
        }
        .contextMenu {
            Button("Settings…", action: onOpenSettings)
            Divider()
            Button("Quit Isola") { NSApp.terminate(nil) }
        }
        .keyframeAnimator(initialValue: 1.0, trigger: pulses) { view, scale in
            view.scaleEffect(scale, anchor: .top)
        } keyframes: { _ in
            CubicKeyframe(motion.pulseScale, duration: 0.15)
            CubicKeyframe(0.985, duration: 0.16)
            CubicKeyframe(1.0, duration: 0.14)
        }
        .animation(.easeInOut(duration: 0.4), value: glowColor)
        .onChange(of: model.state) { retarget() }
        .onChange(of: model.style) { retarget() }
        .onChange(of: model.current?.id) { retarget() }
        .onChange(of: model.showsDeviceCard) { retarget() }
        .onChange(of: model.size) { retarget() }
        .onChange(of: model.isHovering) { retarget() }
        .onChange(of: preferences.hoverEffect) { retarget() }
        .onChange(of: model.state) { old, new in
            if new == .expanded {
                if preferences.isEnabled(.smartContext) {
                    smartContext = SmartContext.snapshot(media: media, calendar: calendar)
                }
                Haptics.play(.open, preferences)
            } else if old == .expanded {
                Haptics.play(.close, preferences)
            }
        }
        .onChange(of: model.postSerial) {
            // Nothing to feel or see for a popup another one covers, or while the island is hidden.
            guard model.isShown, let posted = model.lastPosted, model.current?.id == posted.id else { return }
            if !reduceMotion,
               IslandModel.shouldPulse(posted: posted, previousCurrentID: model.previousCurrentID, state: model.state) {
                pulses += 1
            }
            guard model.state != .expanded, posted.kind.announces else { return }
            Haptics.play(.activity, preferences)
        }
    }

    private var glowColor: Color { media.accentColor ?? Color.accentColor }

    private var background: some View {
        themedBackground
            .shadow(color: .black.opacity(isFloatingOpen ? 0.5 : 0), radius: 16, y: 6)
            .shadow(color: .white.opacity(hoverActive && preferences.hoverEffect == .glow ? 0.35 : 0), radius: 8)
            .animation(reduceMotion ? Self.reduced : motion.morph(opening: true).height, value: isFloatingOpen)
            .animation(reduceMotion ? Self.reduced : motion.morph(opening: true).height, value: hoverActive)
    }

    @ViewBuilder private var themedBackground: some View {
        switch preferences.theme {
        case .black:
            shape.fill(Color.black)
        case .albumAccent:
            shape.fill(Color.black).shadow(color: glowColor.opacity(0.55), radius: 14)
        case .glass:
            if #available(macOS 26, *) {
                shape.fill(Color.black.opacity(0.35)).glassEffect(.regular, in: shape)
            } else {
                shape.fill(Color.black)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .compact:
            Color.clear
        case .peek:
            if model.showsDeviceCard, case let .device(event)? = model.current?.kind {
                deviceCard(event)
                    .id("\(event.name)|\(event.model?.rawValue ?? "")")   // a new device rebuilds the card and its symbol springs in again
                    .transition(cardTransition)
            } else if let activity = model.current {
                peekContent(activity)
            }
        case .expanded:
            expandedContent
                .transition(contentTransition)
        }
    }

    // MARK: Peek

    /// Wings sit left/right of the notch; the centre (camera housing) stays empty.
    private func peekContent(_ activity: IslandActivity) -> some View {
        HStack(spacing: 0) {
            // Outer layer: wings slide out of the camera area. Inner `.id`: crossfade on activity swap.
            ZStack { leading(activity).id(activity.id).transition(swap) }
                .frame(maxWidth: .infinity)
                .transition(wingTransition(offset: 10))
            Color.clear.frame(width: model.notchSize.width)
            ZStack { trailing(activity).id(activity.id).transition(swap) }
                .frame(maxWidth: .infinity)
                .transition(wingTransition(offset: -10))
        }
        .padding(.horizontal, endInset)
        .frame(height: model.notchSize.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(activity))
    }

    /// Popups show no words, so VoiceOver gets them here.
    private func spoken(_ activity: IslandActivity) -> String {
        switch activity.kind {
        case let .hud(_, value, label): value.map { "\(label), \(Int(($0 * 100).rounded())) percent" } ?? label
        case let .message(_, title, subtitle): [title, subtitle].compactMap { $0 }.joined(separator: ", ")
        case let .device(event):
            if !event.connected { "\(event.name) disconnected" }
            else if let percent = event.battery.headphones { "\(event.name) connected, battery \(percent) percent" }
            else { "\(event.name) connected" }
        case .nowPlaying:
            if let playing = media.nowPlaying { "\(playing.title), \(playing.artist)" } else { "Now Playing" }
        }
    }

    /// Same height as any peek: battery and model sit beside the notch.
    private func deviceCard(_ event: DeviceEvent) -> some View {
        DeviceCard(event: event, animated: !reduceMotion, notchWidth: model.notchSize.width)
            .padding(.horizontal, endInset)   // the black body, not the frame
            .frame(width: model.size.width, height: model.notchSize.height)
    }

    @ViewBuilder private func leading(_ activity: IslandActivity) -> some View {
        if case .nowPlaying = activity.kind {
            MediaPeekLeading()
        } else if case let .device(event) = activity.kind {
            DeviceWingSymbol(event: event)
        } else {
            PopupSymbol(symbol: symbol(of: activity), color: color(of: activity.tint), appPath: activity.appPath)
        }
    }

    private func color(of tint: ActivityTint) -> Color {
        switch tint {
        case .white: .white
        case .orange: .orange
        case .green: .green
        case .red: .red
        case .yellow: .yellow
        case .accent: .accentColor
        }
    }

    @ViewBuilder private func trailing(_ activity: IslandActivity) -> some View {
        switch activity.kind {
        case .nowPlaying:
            MediaPeekTrailing()
        case let .hud(_, value?, _):
            LevelBar(value: value, color: color(of: activity.tint)).frame(width: 34, height: 5)
        case .hud, .message:
            if let mark = activity.mark { PopupMarkView(mark: mark, color: color(of: activity.tint)) }
        case let .device(event):
            DeviceWingBattery(event: event)
        }
    }

    // MARK: Expanded

    private var widgets: [Feature] {
        return preferences.isEnabled(.smartContext) ? SmartContext.order(preferences.islandWidgets, for: smartContext)
                                                    : preferences.islandWidgets
    }

    private var expandedContent: some View {
        let floating = model.style == .floating
        // Same gap on every visible side: the horizontal inset includes the notch ears (see sideInset).
        let pad = IslandModel.contentPadding
        return VStack(spacing: 0) {
            if floating { Color.clear.frame(height: params.inset) }
            topStrip
            widgetStrip
                .padding(.horizontal, IslandModel.sideInset(style: model.style, notchHeight: model.notchSize.height))
                .padding(.top, IslandModel.topGap)
                .padding(.bottom, pad)
        }
        .frame(width: model.size.width, height: model.size.height, alignment: .top)
    }

    /// Notch/pill: activity left, settings right, gap for the hardware notch.
    /// Floating: the card sits below the notch, so the row spans the full width.
    private var topStrip: some View {
        let floating = model.style == .floating
        return HStack(spacing: 0) {
            HStack {
                if let activity = model.activities.first(where: { $0.kind != .nowPlaying }) { banner(activity) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            if !floating { Color.clear.frame(width: model.notchSize.width) }
            HStack {
                Spacer(minLength: 0)
                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape.fill").font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
        }
        // Line up with the cards below; in the pill the big top corners need more room.
        .padding(.horizontal, floating ? 14 : max(IslandModel.sideInset(style: model.style, notchHeight: model.notchSize.height),
                                                   endInset + 8))
        .frame(height: floating ? IslandModel.floatingTopRow : model.notchSize.height)
    }

    @ViewBuilder private var widgetStrip: some View {
        if let phase = model.snap {
            SnapView(phase: phase) { model.fillSnap?($0) }
        } else {
            widgetCards
        }
    }

    @ViewBuilder private var widgetCards: some View {
        if widgets.isEmpty {
            Text("Turn on widgets in Settings")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(widgets) { feature in
                            card(feature)
                                .id(feature)
                                .draggable(feature.rawValue)
                                .dropDestination(for: String.self) { items, _ in move(items, to: feature) }
                        }
                    }
                    .frame(minWidth: IslandModel.contentWidth)   // a lone card sits centred
                }
                // .task (not onChange): the strip mounts as the island expands, after spotlight was set.
                .task(id: model.spotlight) {
                    guard let target = model.spotlight else { return }
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation { proxy.scrollTo(target, anchor: .center) }
                    model.spotlight = nil
                }
            }
            .overlay { if model.isFileDragActive && preferences.isEnabled(.shelf) { dropZone } }
        }
    }

    @ViewBuilder private func card(_ feature: Feature) -> some View {
        switch feature {
        case .media: MediaWidget()
        case .shelf: ShelfWidget()
        default: EmptyView()   // the other widgets live in the menu bar panel (ExtrasPanel)
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            .background(RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.85)))
            .overlay {
                Label("Drop to add to Shelf", systemImage: "tray.and.arrow.down")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
            }
    }

    /// Only strings that are Feature raw values count, so stray text drops are ignored.
    private func move(_ items: [String], to target: Feature) -> Bool {
        guard let dragged = items.compactMap(Feature.init(rawValue:)).first, dragged != target else { return false }
        // Reorder the displayed list (possibly smart-ordered), then map back into widgetOrder's slots.
        var shown = widgets
        guard let from = shown.firstIndex(of: dragged), let to = shown.firstIndex(of: target) else { return false }
        // The dragged card takes the target's place, so dragging right works as well as dragging left.
        shown.insert(shown.remove(at: from), at: to)
        var next = shown.makeIterator()
        let slots = Set(shown)
        preferences.widgetOrder = preferences.widgetOrder.map { slots.contains($0) ? (next.next() ?? $0) : $0 }
        // The user's drag wins for the rest of this expansion; smart order re-applies on the next one.
        smartContext = .none
        return true
    }

    private func banner(_ activity: IslandActivity) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol(of: activity)).font(.system(size: 11))
                .foregroundStyle(color(of: activity.tint))
            switch activity.kind {
            case let .hud(_, value, label):
                if let value { LevelBar(value: value, color: color(of: activity.tint)).frame(width: 34, height: 4) } else { Text(label).bannerText() }
            case let .message(_, title, _):
                Text(title).bannerText()
            case let .device(event):
                Text(event.connected ? event.name : "\(event.name) disconnected").bannerText()
            case .nowPlaying:
                EmptyView()
            }
        }
        .lineLimit(1)
        .transition(swap)
    }

    private func symbol(of activity: IslandActivity) -> String {
        switch activity.kind {
        case let .hud(symbol, _, _), let .message(symbol, _, _): symbol
        case let .device(event): event.symbol
        case .nowPlaying: "music.note"
        }
    }
}

private struct LevelBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(color).frame(width: geo.size.width * min(max(value, 0), 1))
                    .animation(.snappy(duration: 0.25), value: value)
            }
        }
    }
}

private extension Text {
    func bannerText() -> some View { font(.system(size: 10, weight: .medium)).foregroundStyle(.white).lineLimit(1) }
}

/// Blur + fade (+ optional shrink/slide) used as the active state of the content transitions.
/// Blur only exists inside transitions; at identity it is radius 0.
private struct BlurFade: ViewModifier {
    var radius: CGFloat
    var opacity: Double
    var scale: CGFloat = 1
    var offsetX: CGFloat = 0

    static let identity = BlurFade(radius: 0, opacity: 1)

    func body(content: Content) -> some View {
        content
            .blur(radius: radius)
            .opacity(opacity)
            .scaleEffect(scale, anchor: .top)
            .offset(x: offsetX)
    }
}
