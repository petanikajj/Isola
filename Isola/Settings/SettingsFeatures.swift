import AppKit
import SwiftUI

struct IslandPage: View {
    @Bindable var preferences: Preferences
    let notchShare: NotchShare
    @State private var optionsFor: Feature?

    var body: some View {
        Form {
            Section {
                ForEach(SettingsPage.inIsland) { FeatureRow(feature: $0, preferences: preferences) { optionsFor = $0 } }
                Picker("Layout", selection: $preferences.shelfOnLeft) {
                    Text("Music left, Shelf right").tag(false)
                    Text("Shelf left, music right").tag(true)
                }
            } header: {
                Text("In the island")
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
        case .windowSnap:
            Section {
                // Looks again every 2 s: the permission is given in System Settings.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    LabeledContent("Accessibility") {
                        if Permissions.accessibility {
                            Text("Allowed")
                        } else {
                            Button("Allow…") {
                                Permissions.requestAccessibility()
                                Permissions.openPrivacyPane("Privacy_Accessibility")
                            }
                        }
                    }
                }
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    LabeledContent("Mission Control at the top edge") {
                        if Permissions.missionControlOnDrag {
                            Button("Turn Off…") { Permissions.openMissionControlSettings() }
                        } else {
                            Text("Off")
                        }
                    }
                }
            } footer: {
                Text("If a hard push into the notch opens Mission Control, turn off “Drag windows to top of screen to enter Mission Control” in System Settings.\n\nIsola needs Accessibility to move other apps' windows. After a snap, click another window in the island to fill the next empty spot, or move away to leave it.")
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
    @State private var dropTarget: PanelTab?
    @State private var dragging: PanelTab?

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
                    // Explicit drag and drop: onMove in a grouped Form doesn't respond to drags on macOS.
                    ForEach(tabs) { tab in
                        let shown = preferences.panelFeatures(of: tab)
                        // The dropped tab lands below the target when it comes from above, otherwise above it.
                        let below = dragging.flatMap(tabs.firstIndex(of:)).map { $0 < tabs.firstIndex(of: tab)! } ?? false
                        PanelTabRow(tab: tab, shown: shown)
                            .contentShape(Rectangle())
                            .pointerStyle(.grabIdle)
                            .onDrag {
                                dragging = tab
                                return NSItemProvider(object: tab.rawValue as NSString)
                            } preview: {
                                PanelTabRow(tab: tab, shown: shown, handle: false)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .frame(width: 260, alignment: .leading)
                                    .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
                            }
                            .dropDestination(for: String.self) { items, _ in
                                dropTarget = nil
                                guard let dragged = items.first.flatMap(PanelTab.init(rawValue:)) else { return false }
                                withAnimation(.snappy) { preferences.movePanelTab(dragged, onto: tab) }
                                return true
                            } isTargeted: { dropTarget = $0 ? tab : (dropTarget == tab ? nil : dropTarget) }
                            // Where it will land: a line between the rows, not a tinted row.
                            .overlay(alignment: below ? .bottom : .top) {
                                if dropTarget == tab, dragging != tab {
                                    Capsule().fill(Color.accentColor).frame(height: 3)
                                        .offset(y: below ? 7 : -7)
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeOut(duration: 0.12), value: dropTarget)
                    }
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

/// One tab in the Panel order list, and its drag preview.
private struct PanelTabRow: View {
    let tab: PanelTab
    let shown: [Feature]
    var handle = true

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: tab.symbol(shown), color: shown.first?.tint ?? .gray, size: 20)
            Text(tab.title(shown))
            if shown.count > 1 {
                Text(shown.map(\.panelTitle).formatted(.list(type: .and, width: .narrow)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if handle { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary) }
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
            Section {
                ForEach(CodingAgent.allCases, id: \.self) { agent in
                    AgentHooksRow(agent: agent, snippet: DevActivities.hooksSnippet(agent, scriptPath: dev.hookScriptPath))
                }
                LabeledContent {
                    Button("Copy") { copy(DevActivities.zshSnippet(scriptPath: dev.hookScriptPath)) }
                } label: {
                    Text("Terminal (zsh)")
                    Text("Add to ~/.zshrc, replacing an older copy. Shows commands that take over 10 s.")
                }
            } header: {
                Text("Hooks")
            } footer: {
                Text("Turn On changes ~/.claude/settings.json, ~/.codex/hooks.json or ~/.gemini/settings.json and keeps the old version beside it, ending in .before-isola. For Copilot it adds a file of its own, ~/.copilot/hooks/isola.json. If your settings are somewhere else, use Copy.")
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

private struct AgentHooksRow: View {
    let agent: CodingAgent
    let snippet: String
    @State private var status: ClaudeHooks.Status = .off
    @State private var problem: String?

    var body: some View {
        LabeledContent {
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet, forType: .string)
                }
                switch status {
                case .off, .notSetUp: Button("Turn On") { turn(on: true) }.disabled(status == .notSetUp)
                case .on: Button("Turn Off") { turn(on: false) }
                case .outdated: Button("Update") { turn(on: true) }
                case .unreadable: EmptyView()
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(agent.product)
                if agent.isBeta { Badge(text: "Beta", color: .orange) }
            }
            Text(explanation)
            if let problem, status != .unreadable { Text(problem).foregroundStyle(.red) }   // the explanation says it already
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            problem = nil
            refresh()
        }
    }

    private var explanation: String {
        switch status {
        case .off: "Shows when \(agent.name) needs you or has finished."
        // Codex skips a new or changed hook until it's approved, and Isola can't see whether it was.
        case .on where agent == .codex: "On, once you approve the hooks: type /hooks in Codex."
        case .on: "On. Shows when \(agent.name) needs you or has finished."
        case .outdated: "The setup is out of date."
        case .notSetUp: "\(agent.product) isn't set up on this Mac."
        case .unreadable: ClaudeHooks.Problem.unreadable.localizedDescription
        }
    }

    private var url: URL { ClaudeHooks.url(for: agent) }

    private func refresh() {
        status = agent == .copilot ? ClaudeHooks.ownFileStatus(of: url, snippet: snippet) : ClaudeHooks.status(of: url, snippet: snippet)
    }

    private func turn(on: Bool) {
        do {
            switch (agent, on) {
            case (.copilot, true): try ClaudeHooks.writeOwnFile(url, snippet: snippet)
            case (.copilot, false): try ClaudeHooks.removeOwnFile(url)
            case (_, true): try ClaudeHooks.turnOn(url, snippet: snippet)
            case (_, false): try ClaudeHooks.turnOff(url)
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        refresh()
    }
}
