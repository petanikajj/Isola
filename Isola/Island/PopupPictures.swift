import AppKit
import SwiftUI

/// The picture on a popup's right side: what happened. Popups show no words; the text is for VoiceOver and the open island.
enum PopupMark: Equatable {
    case toggle(Bool)        // a small switch that flips to its state
    case check, cross, alert
    case symbol(String)
    case app(String)         // an app's icon, by bundle path

    /// SF Symbol behind a mark; the switch and app icons are drawn.
    var symbolName: String? {
        switch self {
        case .check: "checkmark.circle.fill"
        case .cross: "xmark.circle.fill"
        case .alert: "exclamationmark.circle.fill"
        case let .symbol(name): name
        case .toggle, .app: nil
        }
    }
}

enum AppLookup {
    /// Bundle path of the running app with this name, for its icon.
    static func path(named name: String?) -> String? {
        guard let name else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.localizedName == name }?.bundleURL?.path
    }
}

/// Springs in a moment after the wing is out. Reduce Motion: just there.
private struct PopIn: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.3)
            .opacity(shown || reduceMotion ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 0.45, bounce: 0.4).delay(delay)) { shown = true } }
    }
}

/// Left side: what the popup is about.
struct PopupSymbol: View {
    let symbol: String
    let color: Color
    /// App icon instead of the symbol (notifications).
    var appPath: String?

    var body: some View {
        Group {
            if let appPath {
                PopupAppIcon(path: appPath)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: 20, height: 20)
        .modifier(PopIn(delay: 0.12))
    }
}

/// Right side: what happened.
struct PopupMarkView: View {
    let mark: PopupMark
    let color: Color

    var body: some View {
        Group {
            switch mark {
            case let .toggle(on): MiniSwitch(on: on)
            case let .app(path): PopupAppIcon(path: path)
            case .check: glyph(.green)
            case .cross: glyph(.red)
            case .alert: glyph(.orange)
            case .symbol: glyph(color)
            }
        }
        .frame(width: 28, height: 20)
        .modifier(PopIn(delay: 0.2))
    }

    private func glyph(_ color: Color) -> some View {
        Image(systemName: mark.symbolName ?? "circle").font(.system(size: 14, weight: .semibold)).foregroundStyle(color)
    }
}

private struct PopupAppIcon: View {
    let path: String

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().interpolation(.high).frame(width: 20, height: 20)
    }
}

/// On/off without the words: starts in the old state and flips to the new one.
private struct MiniSwitch: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Bool?

    var body: some View {
        let state = shown ?? (reduceMotion ? on : !on)
        Capsule()
            .fill(state ? Color.green : .white.opacity(0.25))
            .frame(width: 24, height: 14)
            .overlay(alignment: state ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 10, height: 10).padding(2)
            }
            .onAppear { flip(after: 0.35) }
            .onChange(of: on) { flip(after: 0) }
    }

    private func flip(after delay: Double) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.3).delay(delay)) { shown = on }
    }
}
