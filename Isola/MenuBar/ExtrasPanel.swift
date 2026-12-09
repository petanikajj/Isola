import AppKit
import SwiftUI

/// The Isola menu bar panel: every enabled widget that does not live in the island, a few to a tab (see PanelTab).
struct ExtrasPanel: View {
    let preferences: Preferences
    let onSelect: (Feature) -> Void
    let onOpenSettings: () -> Void
    private let openedFor: Feature?
    @State private var selection: PanelTab?
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(preferences: Preferences, selection: Feature?, onSelect: @escaping (Feature) -> Void,
         onOpenSettings: @escaping () -> Void) {
        self.preferences = preferences
        openedFor = selection
        self.onSelect = onSelect
        self.onOpenSettings = onOpenSettings
        _selection = State(initialValue: selection.flatMap(PanelTab.init(containing:)))
    }

    var body: some View {
        let all = preferences.panelTabs
        // A remembered tab that got disabled falls back to the first one.
        let current = selection.flatMap { all.contains($0) ? $0 : nil } ?? all.first
        VStack(spacing: 10) {
            if let current {
                tabBar(all, current: current)
                // ZStack: during the swap old and new overlap instead of stacking.
                ZStack(alignment: .top) { sections(current).id(current).transition(tabTransition) }
            } else {
                Text("Turn on widgets in Settings")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            footer
        }
        .padding(12)
        .frame(width: IslandLayout.panelCardWidth + 24)
        .environment(\.inMenuPanel, true)
        .environment(\.panelOpenedFor, openedFor)
        .task {   // --test-tabs steps through the tabs every 1.5 s, to check the switch animation
            guard CommandLine.arguments.contains("--test-tabs") else { return }
            while (try? await Task.sleep(for: .seconds(1.5))) != nil {
                let all = preferences.panelTabs
                guard !all.isEmpty else { continue }
                let i = selection.flatMap(all.firstIndex(of:)) ?? 0
                select(all[(i + 1) % all.count])
            }
        }
    }

    private func select(_ tab: PanelTab) {
        // No withAnimation: the popover snaps to the new height, so the layout must snap with it, or the tab bar
        // and footer slide out of the resized window and back. Only the cross-fade and the highlight animate.
        selection = tab
        if let first = preferences.panelFeatures(of: tab).first { onSelect(first) }
    }

    /// Cross-fade: the new tab blurs in while the old one fades out on top of it. The old one stops taking
    /// up room at once (TabSwap.collapsed), so the popover goes straight to the new tab's height.
    private var tabTransition: AnyTransition {
        reduceMotion ? .opacity.animation(Motion.fade) : .asymmetric(
            insertion: .modifier(active: TabSwap(blur: 4, opacity: 0, scale: 0.98), identity: TabSwap())
                .animation(.smooth(duration: 0.32)),
            removal: .modifier(active: TabSwap(blur: 4, opacity: 0, collapsed: true), identity: TabSwap())
                .animation(.easeOut(duration: 0.18)))
    }

    /// The tab's widgets, one titled card under the other.
    private func sections(_ tab: PanelTab) -> some View {
        let shown = preferences.panelFeatures(of: tab)
        return VStack(spacing: 10) {
            ForEach(shown) { feature in
                VStack(spacing: 6) {   // the title sits with its card
                    sectionHeader(feature, first: feature == shown.first)
                    widget(feature)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.045)))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .environment(\.sharesPanelTab, shown.count > 1)
                        .environment(\.panelCardHeight, shown.count > 1 ? feature.sharedCardHeight : IslandLayout.panelCardHeight)
                }
            }
        }
    }

    private func tabBar(_ tabs: [PanelTab], current: PanelTab) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab($0, selected: $0 == current) }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.32, bounce: 0.1), value: current)
        .geometryGroup()   // the bar itself moves with the panel unanimated; only the highlight inside slides
    }

    private func tab(_ tab: PanelTab, selected: Bool) -> some View {
        let shown = preferences.panelFeatures(of: tab), title = tab.title(shown)
        return Button { select(tab) } label: {
            Image(systemName: tab.symbol(shown))
                .font(.system(size: 12))
                .foregroundStyle(selected ? Color.accentColor : .white.opacity(0.55))
                .frame(width: 26, height: 22)
                .background {
                    // One shared highlight slides between tabs; under Reduce Motion each tab has its own, so it cross-fades.
                    if selected {
                        RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.22))
                            .matchedGeometryEffect(id: reduceMotion ? "tab.\(tab.rawValue)" : "tab", in: tabs)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .help(shown.count > 1 ? "\(title): \(shown.map(\.panelTitle).formatted(.list(type: .and, width: .narrow)))" : title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sectionHeader(_ feature: Feature, first: Bool) -> some View {
        HStack {
            Text(feature.panelTitle.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            if first {
                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 20, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func widget(_ feature: Feature) -> some View {
        switch feature {
        case .calendar: CalendarWidget()
        case .reminders: RemindersWidget()
        case .clipboard: ClipboardWidget()
        case .keepAwake: KeepAwakeWidget()
        case .cameraMirror: CameraMirrorWidget()
        case .ai: AIWidget()
        case .focusCoach: FocusWidget()
        case .translate: TranslateWidget()
        case .devActivities: DevWidget()
        case .liveInfo: WeatherPopover()
        case .menuBarStats: UsageWidget()
        case .macCare: MacCareWidget()
        case .appVolume: AppVolumeWidget()
        default: EmptyView()
        }
    }


    /// Gear and power as small round icons (like the island's gear), the Isola mark between them.
    private var footer: some View {
        HStack {
            footerButton("Settings", symbol: "gearshape.fill", action: onOpenSettings)
            Spacer()
            if let release = Updates.shared.available {
                // A newer release: the mark becomes a button that installs it.
                Button { Updates.shared.install() } label: {
                    Label("Isola \(release.version) available", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            } else {
                HStack(spacing: 5) {
                    IsolaMark().frame(width: 12, height: 12)
                    Text("Isola").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.35))
                .accessibilityHidden(true)
            }
            Spacer()
            footerButton("Quit Isola", symbol: "power") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 2)
    }

    private func footerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct TabSwap: ViewModifier {
    var blur: CGFloat = 0, opacity: Double = 1, scale: CGFloat = 1
    /// A leaving tab takes no height, so only the new one sizes the panel.
    var collapsed = false

    func body(content: Content) -> some View {
        content.blur(radius: blur).opacity(opacity).scaleEffect(scale, anchor: .top)
            .frame(height: collapsed ? 0 : nil, alignment: .top)
    }
}

extension Feature {
    /// Live Info's tab only shows the weather; System Stats' is the Usage summary.
    var panelTitle: String {
        switch self {
        case .liveInfo: "Weather"
        case .menuBarStats: "Usage"
        default: title
        }
    }

    /// Height of its card when it shares a tab; alone it has the full one.
    var sharedCardHeight: CGFloat {
        switch self {
        case .calendar: 104
        case .reminders: 140
        case .keepAwake: 44
        case .focusCoach: 104
        case .cameraMirror: 150
        case .ai: 170
        case .translate: 130
        default: IslandLayout.panelCardHeight
        }
    }
}
