import AppKit
import SwiftUI

struct IslandPage: View {
    @Bindable var preferences: Preferences
    let notchShare: NotchShare
    @State private var optionsFor: Feature?

    var body: some View {
        Form {
            Section("In the island") {
                ForEach(SettingsPage.inIsland) { FeatureRow(feature: $0, preferences: preferences) { optionsFor = $0 } }
            }
            Section("Activities") {
                ForEach(SettingsPage.activities) { FeatureRow(feature: $0, preferences: preferences) { optionsFor = $0 } }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $optionsFor) { feature in
            FeatureOptionsSheet(feature: feature) {
                IslandOptions(feature: feature, preferences: preferences, notchShare: notchShare)
            }
        }
    }
}

private struct IslandOptions: View {
    let feature: Feature
    @Bindable var preferences: Preferences
    let notchShare: NotchShare
    @State private var keyDraft = ""
    @State private var keyInvalid = false
    @State private var confirmNewKey = false
    @State private var keyNotSaved = false

    var body: some View {
        switch feature {
        case .media:
            Section {
                Toggle("Real audio visualizer", isOn: $preferences.realAudioVisualizer)
            } footer: {
                Text("Uses System Audio Recording. Off, the bars are animated.")
            }
        case .systemHUD:
            Section("Show") {
                ForEach(HUDKind.allCases) { kind in
                    SubRow(title: kind.title, symbol: kind.symbol, isOn: membership($preferences.enabledHUDs, kind))
                }
            }
            Section {
                Toggle("Replace the volume & brightness overlay", isOn: $preferences.replaceSystemHUD)
            } header: {
                Text("macOS overlay")
            } footer: {
                Text("Needs Accessibility.")
            }
            Section {
                Toggle("AirPods & Beats animation", isOn: $preferences.airPods3D)
                Button("Open Models Folder…") { CustomDeviceModels.openFolder() }
            } footer: {
                Text("When AirPods or Beats connect, a battery circle shows left of the notch and your model right of it. The circle is the lower of the two buds. Other headphones get the small popup. You can add your own 3D model (.usdz) or turntable video (.mp4) per model to the Models folder; files stay on this Mac.")
            }
        case .notchShare:
            Section("Pairing key") {
                Text(notchShare.pairingKey ?? "No key yet")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(notchShare.pairingKey == nil ? .secondary : .primary)
                HStack {
                    Button("Copy") {
                        guard let key = notchShare.pairingKey else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(key, forType: .string)
                        // Marked concealed so clipboard history (ours and others') skips the secret.
                        NSPasteboard.general.setString("", forType: .init("org.nspasteboard.ConcealedType"))
                    }
                    .disabled(notchShare.pairingKey == nil)
                    Button(notchShare.pairingKey == nil ? "New Key" : "New Key…") {
                        if notchShare.pairingKey == nil { newKey() } else { confirmNewKey = true }
                    }
                    .confirmationDialog("Replace the pairing key?", isPresented: $confirmNewKey) {
                        Button("Replace Key", role: .destructive, action: newKey)
                    } message: {
                        Text("Your other Macs will need the new key.")
                    }
                }
                if keyNotSaved { Text("The Keychain didn't save the key.").foregroundStyle(.red) }
            }
            Section {
                HStack {
                    TextField("Key", text: $keyDraft, prompt: Text("Paste a key from another Mac"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit(useKey)
                    Button("Use Key", action: useKey)
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if keyInvalid { Text("That isn't a valid key, or the Keychain didn't save it.").foregroundStyle(.red) }
            } header: {
                Text("Join another Mac")
            } footer: {
                Text("Use the same key on each Mac. Files land in the shelf, so File Shelf must be on.")
            }
        case .downloads:
            Section {
                Toggle("Put finished files on the Shelf", isOn: $preferences.downloadsToShelf)
            } footer: {
                Text("Works with Safari. Other browsers aren't tested.")
            }
        default:
            EmptyView()
        }
    }

    private func newKey() { keyNotSaved = !notchShare.generateKey() }

    private func useKey() {
        keyInvalid = !notchShare.setKey(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        if !keyInvalid { keyDraft = "" }
    }
}

struct WidgetsPage: View {
    @Bindable var preferences: Preferences
    let dev: DevActivities
    let onClearClipboard: () -> Void
    @State private var optionsFor: Feature?

    var body: some View {
        let tabs = preferences.panelTabs
        Form {
            Section {
                ForEach(SettingsPage.widgets.features) { FeatureRow(feature: $0, preferences: preferences) { optionsFor = $0 } }
            } footer: {
                Text("Widgets open from the Isola icon in the menu bar.")
            }
            if !tabs.isEmpty {
                Section {
                    // A grouped Form is list-backed, so onMove works on the rows directly.
                    ForEach(tabs) { tab in
                        let shown = preferences.panelFeatures(of: tab)
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: tab.symbol(shown), color: shown.first?.tint ?? .gray, size: 20)
                            Text(tab.title(shown))
                            if shown.count > 1 {
                                Text(shown.map(\.panelTitle).formatted(.list(type: .and, width: .narrow))).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        }
                    }
                    .onMove(perform: preferences.movePanelTabs)
                } header: {
                    Text("Panel order")
                } footer: {
                    Text("Drag to set the order of the panel's tabs. Widgets that belong together share one.")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $optionsFor) { feature in
            FeatureOptionsSheet(feature: feature) {
                WidgetOptions(feature: feature, preferences: preferences, dev: dev, onClearClipboard: onClearClipboard)
            }
        }
    }
}

private struct WidgetOptions: View {
    let feature: Feature
    @Bindable var preferences: Preferences
    let dev: DevActivities
    let onClearClipboard: () -> Void

    private static let awakeOptions: [(String, TimeInterval?)] = [
        ("15 min", 900), ("1 hour", 3600), ("2 hours", 7200), ("Until turned off", nil),
    ]

    var body: some View {
        switch feature {
        case .clipboard:
            Section {
                Picker("Keep", selection: $preferences.clipboardLimit) {
                    ForEach(Preferences.clipboardLimits, id: \.self) { Text("\($0) items").tag($0) }
                }
                LabeledContent("History") {
                    Button("Clear History", action: onClearClipboard)   // clears at once, so no ellipsis
                }
            } footer: {
                Text("Pinned items are kept.")
            }
        case .keepAwake:
            Section {
                Picker("Default duration", selection: $preferences.keepAwakeDefault) {
                    ForEach(Self.awakeOptions, id: \.0) { Text($0.0).tag($0.1) }
                }
            }
        case .focusCoach:
            Section("Session") {
                Picker("Focus length", selection: $preferences.focusMinutes) {
                    ForEach(Preferences.focusLengths, id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Break length", selection: $preferences.breakMinutes) {
                    ForEach(Preferences.breakLengths, id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            Section {
                AppListRows(bundleIDs: $preferences.focusDistractions)
            } header: {
                Text("Distracting apps")
            } footer: {
                Text("Isola nudges you after a minute in one of these during focus.")
            }
        case .translate:
            Section {
                Picker("Translate to", selection: $preferences.translateTarget) {
                    if !Preferences.translateLanguages.contains(preferences.translateTarget) {
                        Text(languageName(preferences.translateTarget)).tag(preferences.translateTarget)
                    }
                    ForEach(Preferences.translateLanguages, id: \.self) { Text(languageName($0)).tag($0) }
                }
            } footer: {
                Text("Select text anywhere and press ⌃⌥D. Needs Accessibility.")
            }
        case .devActivities:
            Section("Hooks") {
                LabeledContent {
                    Button("Copy") { copy(DevActivities.claudeHooksSnippet(scriptPath: dev.hookScriptPath)) }
                } label: {
                    Text("Claude Code")
                    Text("Merge into ~/.claude/settings.json hooks, replacing an older copy.")
                }
                LabeledContent {
                    Button("Copy") { copy(DevActivities.zshSnippet(scriptPath: dev.hookScriptPath)) }
                } label: {
                    Text("Terminal (zsh)")
                    Text("Add to ~/.zshrc, replacing an older copy. Shows commands that take over 10 s.")
                }
            }
            Section {
                StringListEditor(placeholder: "owner/repo", items: $preferences.devRepos,
                                 normalize: { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                                 caseInsensitive: true, reorderable: false)
            } header: {
                Text("GitHub repositories")
            } footer: {
                Text("Uses your signed-in gh CLI.")
            }
        default:
            EmptyView()
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }
}
