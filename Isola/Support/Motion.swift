import SwiftUI

/// Small shared animations for the panel, Mac Care and HUD views. Every one falls back to a plain
/// cross-fade (or nothing) when Reduce Motion is on.
enum Motion {
    /// The default spring for things settling into place.
    static let settle = Animation.spring(duration: 0.45, bounce: 0.15)
    static let fade = Animation.easeInOut(duration: 0.2)
}

extension View {
    /// Fades (and slides by `offset`) in on first appearance, `index` steps after the first item.
    func staggered(_ index: Int, offset: CGSize = CGSize(width: 0, height: 6), step: Double = 0.035) -> some View {
        modifier(Staggered(index: index, offset: offset, step: step))
    }

    /// Digits roll when `value` changes; a cross-fade under Reduce Motion.
    func numericRoll<V: Equatable>(_ value: V) -> some View { modifier(NumericRoll(value: value)) }
}

private struct Staggered: ViewModifier {
    let index: Int
    let offset: CGSize
    let step: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(shown || reduceMotion ? .zero : offset)
            .onAppear {
                guard !shown else { return }
                // Capped, so a long list doesn't keep its last rows waiting.
                withAnimation(reduceMotion ? Motion.fade : Motion.settle.delay(Double(min(index, 10)) * step)) { shown = true }
            }
    }
}

private struct NumericRoll<V: Equatable>: ViewModifier {
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(reduceMotion ? Motion.fade : .snappy, value: value)
    }
}

/// Plain-looking button that dips a little while pressed (only dims under Reduce Motion).
struct PressScale: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.35), value: configuration.isPressed)
    }
}
