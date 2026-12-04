import SwiftUI

/// Left peek wing for a Bluetooth device: one bounce on connect; on disconnect it dims after a beat.
struct DeviceWingSymbol: View {
    let event: DeviceEvent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounces = 0
    @State private var dimmed = false

    var body: some View {
        Image(systemName: event.symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(event.connected ? Color.green : .white)
            .opacity(event.connected || !dimmed ? 1 : 0.5)
            .symbolEffect(.bounce, options: .nonRepeating, value: bounces)
            .frame(height: 18)
            .task(id: "\(event.name)|\(event.connected)") {
                dimmed = false   // the wing outlives one event: each disconnect replays the white beat
                try? await Task.sleep(for: .milliseconds(event.connected ? 220 : 450))   // after the wing is out
                guard !Task.isCancelled else { return }
                if !event.connected {
                    withAnimation(.easeInOut(duration: 0.6)) { dimmed = true }
                } else if !reduceMotion {
                    bounces += 1
                }
            }
    }
}

/// Right peek wing for a Bluetooth device: a battery ring, a tick when the level is unknown, a cross when it's gone.
struct DeviceWingBattery: View {
    let event: DeviceEvent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !event.connected {
            PopupMarkView(mark: .cross, color: .white)
        } else if let percent = event.battery.headphones {
            BatteryRing(percent: percent, diameter: 18, lineWidth: 2.5, fillDelay: reduceMotion ? nil : 0.2) { EmptyView() }
        } else {
            PopupMarkView(mark: .check, color: .green)
        }
    }
}

/// Shown when AirPods or Beats connect: one battery ring left of the notch, the model's
/// picture (the user's file, Apple's render or the symbol) right of it, all within the notch's height.
/// The symbol springs in first; then the ring fills.
struct DeviceCard: View {
    let event: DeviceEvent
    let animated: Bool
    let notchWidth: CGFloat
    /// nil until the first appear; then the user's media for this exact model, looked up once per card.
    @State private var media: CustomDeviceModels.Media??
    /// Apple's own renders of this exact model from macOS, looked up with `media`.
    @State private var render: [NSImage]?
    @State private var shown = false
    @State private var mediaFailed = false

    var body: some View {
        HStack(spacing: 0) {
            battery.frame(maxWidth: .infinity)
            Color.clear.frame(width: notchWidth)   // the camera
            // Off the bar's edge and its round corner; the 3D turn needs a little of that room too.
            picture.padding(.vertical, 5).padding(.trailing, 6).padding(.leading, 2).frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(event.name) connected" + (event.battery.headphones.map { ", battery \($0) percent" } ?? ""))
        .onAppear {
            if media == nil {
                media = .some(event.exactModel ? event.model.flatMap { CustomDeviceModels.media(for: $0) } : nil)
                render = event.exactModel ? event.model.flatMap(AppleRender.images) : nil
            }
            // Reduce Motion: the island's own cross-fade brings everything in at once.
            guard animated else { shown = true; return }
            withAnimation(.spring(duration: 0.55, bounce: 0.15).delay(0.3)) { shown = true }
        }
    }

    /// Left of the notch: one ring for the headphones; the plain symbol when their level is unknown.
    private var battery: some View {
        Group {
            if let percent = event.battery.headphones {
                BatteryRing(percent: percent, diameter: 20, lineWidth: 2.5, fillDelay: animated ? 0.4 : nil) {
                    Image(systemName: event.symbol).font(.system(size: 8.5))
                }
            } else {
                Image(systemName: event.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
            }
        }
        .opacity(shown ? 1 : 0)
    }

    /// Right of the notch: the model.
    @ViewBuilder private var picture: some View {
        switch mediaFailed ? nil : media ?? nil {
        case .model(let url)?:
            DeviceModelView(url: url, animated: animated) { mediaFailed = true }
                .padding(-4)   // the scene keeps its own room for the swing; without this it reads smaller than the pictures
        case .video(let url)?:
            DeviceVideoView(url: url, animated: animated) { mediaFailed = true }.modifier(DeviceEntrance(animated: animated))
        case nil:
            if let render {
                DeviceRenderView(images: render, animated: animated)
            } else {
                DeviceSymbolView(symbol: event.exactModel ? event.model?.cardSymbol ?? event.symbol : event.symbol,   // a guess: family glyph
                                 animated: animated)
            }
        }
    }
}

private func batteryTint(_ percent: Int) -> Color { percent <= 10 ? .red : percent <= 20 ? .orange : .green }

struct BatteryRing<Label: View>: View {
    let percent: Int
    let diameter: CGFloat
    let lineWidth: CGFloat
    /// Fills from empty after this many seconds; nil draws it full at once.
    var fillDelay: Double? = nil
    @ViewBuilder let label: Label
    @State private var filled = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: lineWidth)
            Circle().trim(from: 0, to: CGFloat(percent) / 100 * (filled || fillDelay == nil ? 1 : 0))
                .stroke(batteryTint(percent), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: percent)
            label.foregroundStyle(.white)
        }
        .padding(lineWidth / 2)
        .frame(width: diameter, height: diameter)
        .onAppear {
            guard let fillDelay, !filled else { return }
            withAnimation(.spring(duration: 0.7, bounce: 0).delay(fillDelay)) { filled = true }
        }
    }
}

// MARK: Symbol

/// The model's SF Symbol, large: it springs in (scale, turn, blur), then floats gently while the card is up.
struct DeviceSymbolView: View {
    let symbol: String
    let animated: Bool
    @State private var floating = false

    var body: some View {
        Image(systemName: symbol).resizable().aspectRatio(contentMode: .fit)
            .fontWeight(.light).foregroundStyle(.white).padding(2)
            .modifier(DeviceEntrance(animated: animated))
            .offset(y: floating ? -1 : 0)
            .onAppear {
                guard animated else { return }
                withAnimation(.easeInOut(duration: 1.8).repeatForever().delay(0.6)) { floating = true }
            }
    }
}

// MARK: Apple's renders

/// Apple's own product renders, read at runtime from macOS's private headphone frameworks;
/// nothing of Apple's ships with Isola. Only models macOS has renders for; nil otherwise or if the framework moves.
enum AppleRender {
    private static func framework(_ name: String) -> Bundle? { Bundle(path: "/System/Library/PrivateFrameworks/\(name).framework") }

    static func images(for model: HeadphoneModel) -> [NSImage]? {
        let (bundle, names): (String, [String]) = switch model {
        case .airpodsPro2, .airpodsPro2USBC: ("HeadphoneAssets", ["airpod_left", "airpod_right"])
        case .airpodsPro3: ("HeadphoneAssets", ["B788_airpod_left", "B788_airpod_right"])
        case .airpodsMax, .airpodsMaxUSBC, .airpodsMax2: ("HeadphoneAssets", ["B515d-Default"])
        case .airpods4, .airpods4ANC: ("HeadphoneCommonUIKit", ["B768-Left", "B768-Right"])   // AirPods 4 (B768)
        default: ("", [])
        }
        guard !names.isEmpty, let b = framework(bundle) else { return nil }
        let images = names.compactMap { b.image(forResource: $0) }
        return images.count == names.count ? images : nil
    }
}

/// The renders spring in, then turn gently in 3D, the two buds mirroring each other like a pair being held.
struct DeviceRenderView: View {
    let images: [NSImage]
    let animated: Bool
    @State private var turned = false

    var body: some View {
        HStack(spacing: images.count > 1 ? -1 : 0) {
            ForEach(images.indices, id: \.self) { i in
                let side: Double = images.count > 1 ? (i == 0 ? 1 : -1) : 1
                Image(nsImage: images[i]).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .rotation3DEffect(.degrees(turned ? 14 * side : -10 * side), axis: (x: 0.15, y: 1, z: 0), perspective: 0.5)
                    .offset(y: turned ? -0.5 : 0.5)
            }
        }
        .modifier(DeviceEntrance(animated: animated))
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever().delay(0.5)) { turned = true }
        }
    }
}

