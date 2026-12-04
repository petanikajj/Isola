import SwiftUI

private struct Slide: ViewModifier {
    var x: CGFloat = 0, scale: CGFloat = 1, blur: CGFloat = 0, opacity: Double = 1

    func body(content: Content) -> some View { content.scaleEffect(scale).offset(x: x).blur(radius: blur).opacity(opacity) }
}

/// A cover or a line of text flows off to the side a skip goes to, shrinking, blurring and fading on the way, and the
/// next flows in from the other side. Nothing is clipped, so it is never seen sliced. Leaving is driven by the state,
/// not by a transition: a transition would remember the direction of the skip before.
private struct SkipSlide: ViewModifier {
    let gone: Bool
    let direction: CGFloat
    let pull: CGFloat
    let distance: CGFloat
    let entryDelay: Double
    /// How small it gets on the way: a cover shrinks, text only fades.
    var shrink: CGFloat = 1
    var blur: CGFloat = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : pull)
            .animation(gone ? Self.out : pull == 0 ? .spring(duration: 0.4, bounce: 0.35) : .interactiveSpring(duration: 0.12), value: pull)
            .modifier(gone ? away(-direction) : Slide())
            .animation(Self.out, value: gone)
            .transition(transition)
    }

    /// Off at once and out fast: an ease-in would sit still for the first frames and feel late.
    private static let out = Animation.timingCurve(0.35, 0.15, 0.9, 0.7, duration: MediaService.leaving)

    private func away(_ side: CGFloat) -> Slide {
        reduceMotion ? Slide(opacity: 0) : Slide(x: side * distance, scale: shrink, blur: blur, opacity: 0)
    }

    private var transition: AnyTransition {
        let into = AnyTransition.modifier(active: away(direction), identity: Slide())
            .animation(reduceMotion ? Motion.fade : .spring(duration: 0.42, bounce: 0.2).delay(entryDelay))
        // Already out after a skip; on its own, a song leaves the same way.
        let outOf = gone ? AnyTransition.identity : .modifier(active: away(-direction), identity: Slide()).animation(Self.out)
        return .asymmetric(insertion: into, removal: outOf)
    }
}

/// A quick push in the skip's direction for the buttons and arrows.
private struct SkipNudge: ViewModifier {
    let trigger: Int
    let distance: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { [reduceMotion] view, x in
            view.offset(x: reduceMotion ? 0 : x)
        } keyframes: { _ in
            CubicKeyframe(distance, duration: 0.09)
            SpringKeyframe(0, duration: 0.35, spring: .init(duration: 0.35, bounce: 0.4))
        }
    }
}

/// The cover, in the peek and in the open card. Follows the fingers of a swipe, then slides to the next song's.
private struct Cover: View {
    @Environment(MediaService.self) private var media
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    let radius: CGFloat
    /// The peek shows the player's icon when there is no cover.
    let usesAppIcon: Bool

    var body: some View {
        ZStack {
            Picture(image: media.artwork, icon: usesAppIcon ? media.appIcon : nil, serial: media.artworkSerial, size: size, radius: radius)
                .modifier(SkipSlide(gone: media.coverGone, direction: media.skipDirection, pull: media.pull * size / 52,
                                    distance: size * 0.55, entryDelay: media.entryDelay, shrink: 0.7, blur: size / 10))
                .id(media.coverID)
        }
        .frame(width: size, height: size)
        .animation(.default, value: media.coverID)   // the slide brings its own timing
        .animation(.default, value: media.artworkSerial)
    }

    /// Values, not the service: while it slides away, the old cover must keep its own picture.
    private struct Picture: View {
        let image: NSImage?
        let icon: NSImage?
        let serial: Int
        let size: CGFloat
        let radius: CGFloat

        var body: some View {
            ZStack {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else if let icon {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else if size > 30 {
                        Image(systemName: "music.note").font(.system(size: 18)).foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.1))
                    } else {
                        Image(systemName: "music.note").foregroundStyle(.white)
                    }
                }
                .frame(width: size, height: size)
                .id(serial)
                .zIndex(Double(serial))
                // Fades in over the old one, which stays until it is covered: fading both would let the black through.
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25)),
                                        removal: .opacity.animation(.linear(duration: 0.01).delay(0.3))))
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}

/// Left wing of the peek pill: artwork, falling back to the source app icon, then a note.
struct MediaPeekLeading: View {
    var body: some View { Cover(size: 18, radius: 5, usesAppIcon: true) }
}

/// Right wing of the peek pill: the visualizer bars, and for a moment the skip that was just asked for.
struct MediaPeekTrailing: View {
    @Environment(MediaService.self) private var media
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var skipping = false
    @State private var hide: Task<Void, Never>?

    var body: some View {
        ZStack {
            if skipping {
                Image(systemName: media.skipDirection > 0 ? "forward.fill" : "backward.fill")
                    .font(.system(size: 12)).foregroundStyle(media.accentColor ?? .white)
                    .modifier(SkipNudge(trigger: media.nextCount, distance: 3))
                    .modifier(SkipNudge(trigger: media.previousCount, distance: -3))
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            } else {
                VisualizerBars().transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: 18, height: 12)
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.3, bounce: 0.2), value: skipping)
        .onChange(of: media.nextCount) { show() }
        .onChange(of: media.previousCount) { show() }
    }

    private func show() {
        skipping = true
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { skipping = false }
        }
    }
}

/// Five bars driven by the real levels when the visualizer has them, otherwise animated by time.
private struct VisualizerBars: View {
    @Environment(MediaService.self) private var media

    var body: some View {
        let levels = media.visualizer.levels
        if levels.count == 5 {
            bars(levels.map(Double.init))
        } else if media.isPlaying {
            // Ticks only while on screen, capped at 20 fps: music can play (and this peek show) for hours.
            TimelineView(.animation(minimumInterval: 1.0 / 20)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                bars((0..<5).map { Self.wave(t, bar: Double($0)) })
            }
        } else {
            bars(Array(repeating: 0.15, count: 5))
        }
    }

    private static func wave(_ t: Double, bar: Double) -> Double {
        let speed = 2.6 + bar * 0.45
        return 0.3 + 0.7 * abs(sin(t * speed + bar * 1.3))
    }

    private func bars(_ heights: [Double]) -> some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<5, id: \.self) { i in
                Capsule()
                    .fill(media.accentColor ?? .white)
                    .frame(width: 2.4, height: max(2.4, 12 * min(1, heights[i])))
            }
        }
        .animation(.easeInOut(duration: 0.4), value: media.accentColor)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// Expanded card: artwork, track, seek bar and transport controls.
struct MediaWidget: View {
    @Environment(MediaService.self) private var media
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragFraction: Double?

    var body: some View {
        Group {
            if let np = media.nowPlaying { player(np) } else { empty }
        }
        .islandCard(width: IslandLayout.largeCard, background: false)
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Image(systemName: "music.note").font(.system(size: 18))
            Text("Nothing playing").font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.5))
    }

    private func player(_ np: MediaService.NowPlaying) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button { media.openSourceApp() } label: { Cover(size: 52, radius: 10, usesAppIcon: false) }
                .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 3) {
                sliding(Text(np.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white), after: 0)
                sliding(Text(np.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)), after: 0.04)
                progress(np)
                controls
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    /// A line of text that slides with the song; the artist follows the title by a beat.
    private func sliding(_ text: Text, after delay: Double) -> some View {
        ZStack(alignment: .leading) {
            text.lineLimit(1)
                .modifier(SkipSlide(gone: media.titleGone, direction: media.skipDirection, pull: media.pull * 0.6, distance: 36,
                                    entryDelay: media.entryDelay + delay))
                .id(media.titleID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.default, value: media.titleID)   // the slide brings its own timing
    }

    private func progress(_ np: MediaService.NowPlaying) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let duration = np.duration ?? 0
            let elapsed = dragFraction.map { $0 * duration } ?? media.elapsed(at: context.date)
            HStack(spacing: 5) {
                Text(Self.format(elapsed)).lineLimit(1).fixedSize().frame(minWidth: 26, alignment: .leading)
                bar(fraction: duration > 0 ? elapsed / duration : 0, duration: duration)
                Text(duration > 0 ? "-" + Self.format(duration - elapsed) : "--:--")
                    .lineLimit(1).fixedSize().frame(minWidth: 30, alignment: .trailing)
            }
            .font(.system(size: 9).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func bar(fraction: Double, duration: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(media.accentColor ?? .white).frame(width: geo.size.width * min(1, max(0, fraction)))
                    .animation(.smooth(duration: 0.4), value: media.trackID)   // runs back to the start with the new song
            }
            .frame(height: 3)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { dragFraction = min(1, max(0, $0.location.x / geo.size.width)) }
                    .onEnded {
                        let f = min(1, max(0, $0.location.x / geo.size.width))
                        dragFraction = nil
                        if duration > 0 { media.seek(to: f * duration) }
                    },
                isEnabled: duration > 0)
        }
        .frame(height: 10)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            control("backward.fill", size: 13) { media.previous() }
                .modifier(SkipNudge(trigger: media.previousCount, distance: -4))
            control(media.isPlaying ? "pause.fill" : "play.fill", size: 17) { media.togglePlayPause() }
            control("forward.fill", size: 13) { media.next() }
                .modifier(SkipNudge(trigger: media.nextCount, distance: 4))
            Spacer(minLength: 0)
            outputMenu
        }
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var outputMenu: some View {
        let current = media.outputDevices.first { $0.id == media.currentOutput }
        return Menu {
            ForEach(media.outputDevices) { device in
                Button { media.selectOutput(device.id) } label: {
                    if device.id == media.currentOutput {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Image(systemName: current?.symbol ?? "airplayaudio").font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    static func format(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
