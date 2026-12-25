import AppKit
import AVFoundation
import CoreBluetooth
import EventKit
import SwiftUI

struct GeneralPage: View {
    @Bindable var preferences: Preferences
    let onTestActivity: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $preferences.launchAtLogin)
                Picker("In fullscreen apps", selection: $preferences.fullscreenBehavior) {
                    ForEach(FullscreenBehavior.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                if preferences.fullscreenBehavior == .perApp {
                    if preferences.fullscreenAllowedBundleIDs.isEmpty {
                        Text("No apps added yet.").foregroundStyle(.secondary)
                    }
                    AppListRows(bundleIDs: $preferences.fullscreenAllowedBundleIDs)
                }
            }
            Section {
                Toggle("Open on hover", isOn: $preferences.openOnHover)
                Toggle("Open on click", isOn: $preferences.openOnClick)
                Toggle("Swipe gestures", isOn: $preferences.swipeGestures)
                LabeledContent("Hover delay") {
                    HStack {
                        Slider(value: $preferences.hoverDelay, in: 0...1)
                            .labelsHidden()
                            .frame(width: 180)
                        Text("\(preferences.hoverDelay, format: .number.precision(.fractionLength(2))) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!preferences.openOnHover)
                LabeledContent("Show a sample activity") {
                    Button("Test Island", action: onTestActivity)
                }
            } header: {
                Text("Opening")
            } footer: {
                Text("Two fingers on the island: down opens, up closes, left and right skip tracks.")
            }
            Section {
                ForEach(HapticEvent.allCases) { event in
                    Toggle(event.title, isOn: membership($preferences.hapticEvents, event))
                }
            } header: {
                Text("Haptics")
            } footer: {
                Text("Felt only while a finger is on the trackpad.")
            }
        }
        .formStyle(.grouped)
        .onAppear { preferences.syncLaunchAtLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            preferences.syncLaunchAtLogin()   // back from System Settings
        }
    }
}

struct AppearancePage: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section("Island") {
                LabeledContent("Shape") {
                    HStack(spacing: 10) {
                        ForEach(IslandStyle.allCases) { style in
                            ShapeCard(style: style, selected: preferences.islandStyle == style) {
                                preferences.islandStyle = style
                            }
                        }
                    }
                }
                Picker("Theme", selection: $preferences.theme) {
                    ForEach(IslandTheme.allCases) { theme in
                        Text(theme.isAvailable ? theme.title : "\(theme.title) (macOS 26)")
                            .tag(theme)
                            .selectionDisabled(!theme.isAvailable)
                    }
                }
                .pickerStyle(.menu)
            }
            Section("Motion") {
                Picker("Animation", selection: $preferences.islandAnimation) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Hover effect", selection: $preferences.hoverEffect) {
                    ForEach(HoverEffect.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }
}

/// A miniature top-of-screen with the island drawn in the given shape.
private struct ShapeCard: View {
    let style: IslandStyle
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .top) {
                    LinearGradient(colors: [.blue.opacity(0.55), .purple.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Rectangle().fill(.white.opacity(0.35)).frame(height: 9)
                    island
                }
                .frame(width: 96, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1)
                }
                Text(style.title)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(style.summary)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var island: some View {
        switch style {
        case .notch:
            UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5, style: .continuous)
                .fill(.black).frame(width: 34, height: 12)
        case .pill:
            Capsule().fill(.black).frame(width: 34, height: 11).padding(.top, 3)
        case .floating:
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.black).frame(width: 46, height: 20).padding(.top, 13)
        }
    }
}

struct PermissionsPage: View {
    @Bindable var preferences: Preferences
    @Environment(WeatherService.self) private var weather

    private var bluetoothGranted: Bool? {
        switch CBManager.authorization {
        case .allowedAlways: true
        case .notDetermined: nil
        default: false
        }
    }

    var body: some View {
        // Re-evaluates every 2 s so statuses update after the user changes them in System Settings.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            Form {
                Section {
                    PermissionRow(title: "Accessibility", symbol: "accessibility", color: .blue,
                                  purpose: "HUD overlay, Caps Lock, notifications, window snapping, the text hotkeys and the keyboard lock in cleaning mode.",
                                  granted: Permissions.accessibility) {
                        Permissions.requestAccessibility()
                        Permissions.openPrivacyPane("Privacy_Accessibility")
                    }
                    PermissionRow(title: "Full Disk Access", symbol: "internaldrive.fill", color: .gray,
                                  purpose: "Optional. Only for the Focus mode indicator.",
                                  granted: Permissions.fullDiskAccess) {
                        Permissions.openPrivacyPane("Privacy_AllFiles")
                    }
                    PermissionRow(title: "Bluetooth", symbol: "wave.3.right", color: .blue,
                                  purpose: "Battery levels of connected devices.",
                                  granted: bluetoothGranted, request: Permissions.requestBluetooth) {
                        Permissions.openPrivacyPane("Privacy_Bluetooth")
                    }
                    PermissionRow(title: "Calendar", symbol: "calendar", color: .red,
                                  purpose: "Upcoming events in the Calendar widget.",
                                  granted: Permissions.calendar,
                                  request: { Task { _ = try? await EventStore.shared.requestFullAccessToEvents() } }) {
                        Permissions.openPrivacyPane("Privacy_Calendars")
                    }
                    PermissionRow(title: "Reminders", symbol: "checklist", color: .orange,
                                  purpose: "The Reminders widget.",
                                  granted: Permissions.reminders,
                                  request: { Task { _ = try? await EventStore.shared.requestFullAccessToReminders() } }) {
                        Permissions.openPrivacyPane("Privacy_Reminders")
                    }
                    PermissionRow(title: "Camera", symbol: "camera.fill", color: .green,
                                  purpose: "The Camera Mirror widget.",
                                  granted: Permissions.camera,
                                  request: { Task { _ = await AVCaptureDevice.requestAccess(for: .video) } }) {
                        Permissions.openPrivacyPane("Privacy_Camera")
                    }
                    if preferences.isEnabled(.liveInfo) && preferences.weatherUsesLocation {
                        let status = weather.locator.status
                        PermissionRow(title: "Location", symbol: "location.fill", color: .blue,
                                      purpose: "Weather where you are.",
                                      granted: status == .notDetermined ? nil : status == .authorizedAlways,
                                      request: weather.locator.requestAccess) {
                            Permissions.openPrivacyPane("Privacy_LocationServices")
                        }
                    }
                    if preferences.realAudioVisualizer || preferences.isEnabled(.appVolume) {
                        PermissionRow(title: "System Audio Recording", symbol: "waveform", color: .pink,
                                      purpose: "Real levels for the Now Playing visualizer, and App Volume.",
                                      granted: Permissions.audioCapture,
                                      request: Permissions.requestAudioCapture) {
                            Permissions.openPrivacyPane("Privacy_AudioCapture")
                        }
                    }
                } footer: {
                    Text("Notch-to-Notch Sharing asks for Local Network access when turned on.")
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// `granted` is nil when macOS cannot report the status before first use. `request` shows macOS's prompt; until
/// that was shown once, the app is not listed in System Settings.
private struct PermissionRow: View {
    let title: String
    let symbol: String
    let color: Color
    let purpose: String
    let granted: Bool?
    var request: (() -> Void)?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, color: color, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title)
                    switch granted {
                    case true?: Badge(text: "Allowed", color: .green)
                    case false?: Badge(text: "Not allowed", color: .orange)
                    case nil: Badge(text: request == nil ? "Unknown" : "Not asked yet", color: .secondary)
                    }
                }
                Text(purpose)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            // Allowed rows only show the badge.
            if granted == nil, let request {
                Button("Allow…", action: request)
            } else if granted != true {
                Button("Open Settings…", action: action)
            }
        }
    }
}

/// Set these once the GitHub repo and the donation page exist; each button shows only when its link is set.
enum ProjectLinks {
    static let source = URL(string: "https://github.com/petanikajj/Isola")
    static let donate = URL(string: "https://buymeacoffee.com/petanik")
}

struct AboutPage: View {
    @Bindable private var preferences = Preferences.shared
    private let updates = Updates.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
            Text("Isola").font(.title.bold())
            Text(version).foregroundStyle(.secondary)
            Text("A dynamic island that lives in your MacBook's notch.")
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            HStack(spacing: 4) {
                Text("Free to use and share. Not for sale.")
                if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                    Button("Licence") { NSWorkspace.shared.open([license], withApplicationAt: URL(filePath: "/System/Applications/TextEdit.app"), configuration: .init()) }
                        .buttonStyle(.link)
                        .foregroundStyle(.tint)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if let donate = ProjectLinks.donate {
                    Link(destination: donate) { Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill") }
                        .buttonStyle(.borderedProminent)
                }
                if let source = ProjectLinks.source {
                    Link(destination: source) { Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 8)
            if let release = updates.available {
                Button { updates.install() } label: { Label("Install Isola \(release.version)", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
            }
            Toggle("Check for updates", isOn: $preferences.checkForUpdates)
                .onChange(of: preferences.checkForUpdates) { Task { await updates.check() } }
                .help("Once a day Isola asks GitHub for the latest version number. Nothing about you is sent.")
                .padding(.top, 8)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
