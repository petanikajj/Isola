import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, island, widgets, menubar, permissions, about

    var id: String { rawValue }

    /// Sidebar clusters, separated by unlabeled sections.
    static let clusters: [[SettingsPage]] = [[.general, .appearance], [.island, .widgets, .menubar], [.permissions, .about]]

    static let inIsland: [Feature] = [.media, .shelf, .notchShare]
    static let activities: [Feature] = [.systemHUD, .notifications, .smartContext, .downloads, .windowSnap]

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .island: "Island"
        case .widgets: "Widgets"
        case .menubar: "Menu Bar"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintpalette.fill"
        case .island: "capsule.fill"
        case .widgets: "square.grid.2x2.fill"
        case .menubar: "menubar.rectangle"
        case .permissions: "hand.raised.fill"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general, .about: .gray
        case .appearance: .indigo
        case .island: .black
        case .widgets: .orange
        case .menubar, .permissions: .blue
        }
    }

    /// Every feature belongs to exactly one page (checked by a test).
    var features: [Feature] {
        switch self {
        case .island: Self.inIsland + Self.activities
        case .widgets: [.calendar, .reminders, .clipboard, .keepAwake, .cameraMirror, .focusCoach, .translate, .ai, .devActivities, .macCare, .appVolume]
        case .menubar: [.menuBarStats, .liveInfo]
        default: []
        }
    }
}

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let notchShare: NotchShare
    let dev: DevActivities
    let onTestActivity: () -> Void
    let onClearClipboard: () -> Void
    let onPageChange: (SettingsPage) -> Void
    @State private var selection: SettingsPage

    init(preferences: Preferences, notchShare: NotchShare, dev: DevActivities, tab: String = "general",
         onTestActivity: @escaping () -> Void, onClearClipboard: @escaping () -> Void,
         onPageChange: @escaping (SettingsPage) -> Void = { _ in }) {
        _selection = State(initialValue: SettingsPage(rawValue: tab) ?? .general)
        self.preferences = preferences
        self.notchShare = notchShare
        self.dev = dev
        self.onTestActivity = onTestActivity
        self.onClearClipboard = onClearClipboard
        self.onPageChange = onPageChange
    }

    var body: some View {
        let page = selection
        // Pinned open: there is no sidebar toggle or View menu to bring a collapsed sidebar back.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            // Ignores nil (Cmd-click on the selected row) so a page stays selected.
            List(selection: Binding<SettingsPage?>(get: { selection }, set: { if let new = $0 { selection = new } })) {
                ForEach(SettingsPage.clusters, id: \.self) { cluster in
                    Section {
                        ForEach(cluster) { page in
                            Label {
                                Text(page.title)
                            } icon: {
                                SettingsIcon(symbol: page.symbol, color: page.tint, size: 20)
                            }
                            .tag(page)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            detail(page)
        }
        .navigationTitle(page.title)
        .onChange(of: page, initial: true) { onPageChange(page) }   // the title doesn't bridge from an NSHostingController
    }

    @ViewBuilder
    private func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .general: GeneralPage(preferences: preferences, onTestActivity: onTestActivity)
        case .appearance: AppearancePage(preferences: preferences)
        case .island: IslandPage(preferences: preferences, notchShare: notchShare)
        case .widgets: WidgetsPage(preferences: preferences, dev: dev, onClearClipboard: onClearClipboard)
        case .menubar: MenuBarPage(preferences: preferences)
        case .permissions: PermissionsPage(preferences: preferences)
        case .about: AboutPage()
        }
    }
}

// MARK: - Shared pieces

/// A System Settings style tile: white symbol on a rounded, gradient-filled square.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        shape.fill(color.gradient)
            .overlay {
                if color == .black { shape.strokeBorder(.white.opacity(0.3), lineWidth: 0.5) }
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(color == .yellow ? .black.opacity(0.7) : .white)   // white on yellow is unreadable
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Feature {
    var tint: Color {
        switch self {
        case .media: .pink
        case .shelf, .translate: .blue
        case .notchShare: .teal
        case .downloads, .windowSnap: .blue
        case .systemHUD, .devActivities: .gray
        case .notifications, .calendar: .red
        case .smartContext, .ai: .purple
        case .reminders: .orange
        case .clipboard: .brown
        case .keepAwake: .mint
        case .cameraMirror, .menuBarStats: .green
        case .focusCoach: .indigo
        case .liveInfo: .cyan
        case .macCare: .yellow
        case .appVolume: .orange
        }
    }

    /// Features whose row has an Options button.
    var hasOptions: Bool {
        switch self {
        case .media, .systemHUD, .notchShare, .downloads, .windowSnap, .clipboard, .keepAwake, .focusCoach, .translate, .devActivities, .liveInfo: true
        default: false
        }
    }
}

/// Tile, title and summary, an Options button when the feature has options, and the on/off switch.
struct FeatureRow: View {
    let feature: Feature
    @Bindable var preferences: Preferences
    let onOptions: (Feature) -> Void

    var body: some View {
        let on = preferences.isEnabled(feature)
        HStack(spacing: 10) {
            SettingsIcon(symbol: feature.symbol, color: feature.tint, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(feature.title)
                    if feature.isExperimental { Badge(text: "Experimental", color: .orange) }
                    if !feature.isAvailable { Badge(text: "Requires macOS 26", color: .red) }
                }
                Text(feature.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if feature.hasOptions {
                Button { onOptions(feature) } label: {
                    Image(systemName: "info.circle").imageScale(.large)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Options")
                .accessibilityLabel("\(feature.title) Options")
            }
            Toggle(feature.title, isOn: Binding(get: { on }, set: { preferences.setEnabled(feature, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .disabled(!feature.isAvailable)
    }
}

/// Sheet with a feature's header, its options as a grouped form, and Done.
struct FeatureOptionsSheet<Content: View>: View {
    let feature: Feature
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: feature.symbol, color: feature.tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(feature.title).font(.headline)
                    Text(feature.summary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)
            Form { content }
                .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 440, idealWidth: 460, minHeight: 300, idealHeight: 420)
    }
}

/// An option under a feature: symbol in the tile's column so titles line up with the feature's, then a switch.
struct SubRow: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
                Text(title)
            }
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color.mix(with: .primary, by: 0.35))   // plain green/orange text is faint in light mode
    }
}

/// A switch bound to whether `value` is in the set.
func membership<T: Hashable>(_ set: Binding<Set<T>>, _ value: T) -> Binding<Bool> {
    Binding(
        get: { set.wrappedValue.contains(value) },
        set: { on in
            if on { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
        }
    )
}

/// Text field + Add button over a list of strings; rows have a remove button and optionally drag to reorder.
struct StringListEditor: View {
    let placeholder: String
    @Binding var items: [String]
    let normalize: (String) -> String
    let caseInsensitive: Bool
    let reorderable: Bool
    @State private var draft = ""

    var body: some View {
        HStack {
            TextField(placeholder, text: $draft, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit(add)
            Button("Add", action: add)
                .disabled(normalize(draft).isEmpty)
        }
        if !items.isEmpty {
            List {
                ForEach(items, id: \.self) { item in
                    HStack {
                        Text(item)
                        Spacer()
                        Button {
                            items.removeAll { $0 == item }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove")
                    }
                }
                .onMove(perform: reorderable ? { items.move(fromOffsets: $0, toOffset: $1) } : nil)
            }
            .frame(height: min(CGFloat(items.count) * 28 + 8, 160))
        }
    }

    private func add() {
        let value = normalize(draft)
        draft = ""
        guard !value.isEmpty else { return }
        let duplicate = items.contains { caseInsensitive ? $0.caseInsensitiveCompare(value) == .orderedSame : $0 == value }
        if !duplicate { items.append(value) }
    }
}

/// A row per app (name over bundle id) with a remove button, then Add App….
struct AppListRows: View {
    @Binding var bundleIDs: [String]

    var body: some View {
        ForEach(bundleIDs, id: \.self) { id in
            LabeledContent {
                Button(role: .destructive) {
                    bundleIDs.removeAll { $0 == id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove")
            } label: {
                Text(appName(for: id))
                Text(id)
            }
        }
        Button("Add App…", systemImage: "plus") {
            for id in pickApps() where !bundleIDs.contains(id) { bundleIDs.append(id) }
        }
    }
}

func appName(for bundleID: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
    return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
}

/// Open panel for .app bundles; returns their bundle ids.
func pickApps() -> [String] {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(filePath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.prompt = "Add"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
}
