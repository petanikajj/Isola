import AppKit
import SwiftUI

/// The first-run guide: what Isola is, how to use it, and the permissions it may ask for. Shown once.
final class WelcomeWindowController {
    private let preferences: Preferences
    private let weather: WeatherService
    private let openSettings: () -> Void
    private var window: NSWindow?
    private static let shownKey = "isola.welcomeShown"

    init(preferences: Preferences, weather: WeatherService, openSettings: @escaping () -> Void) {
        self.preferences = preferences
        self.weather = weather
        self.openSettings = openSettings
    }

    /// On the first launch only; `force` (the --welcome test switch) shows it again.
    func showIfNeeded(force: Bool = false) {
        guard force || !UserDefaults.standard.bool(forKey: Self.shownKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        let view = WelcomeView(preferences: preferences,
                               openSettings: { [weak self] in self?.window?.close(); self?.openSettings() },
                               close: { [weak self] in self?.window?.close() })
            .environment(weather)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        self.window = window
    }
}

private struct WelcomeView: View {
    @Bindable var preferences: Preferences
    let openSettings: () -> Void
    let close: () -> Void
    @State private var step = 0
    private let steps = 3

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: intro
                case 1: permissions
                default: finish
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<steps, id: \.self) { i in
                        Circle().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(step + 1) of \(steps)")
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                if step < steps - 1 {
                    Button("Continue") { step += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 540, height: 600)
    }

    private var intro: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 6) {
                Text("Welcome to Isola").font(.largeTitle.bold())
                Text("A dynamic island that lives in your MacBook's notch.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                Tip(symbol: "cursorarrow.rays", title: "Hover over or click the notch",
                    text: "The island opens with what's playing and your Shelf.")
                Tip(symbol: "tray.and.arrow.down.fill", title: "Drop files on the notch",
                    text: "They wait on the Shelf until you drag them out again.")
                Tip(symbol: "menubar.rectangle", title: "Click Isola's menu bar icon",
                    text: "Calendar, weather, clipboard and the other widgets open from there.")
                Tip(symbol: "switch.2", title: "Pick your features",
                    text: "Everything extra is optional. Turn features on and off in Settings.")
            }
            .padding(.horizontal, 56)
        }
        .padding(.top, 40)
    }

    private var permissions: some View {
        VStack(spacing: 8) {
            Text("Permissions").font(.title.bold())
            Text("Allow only what you'll use. Features also ask when you first turn them on, and Settings → Permissions lists them all.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 48)
            PermissionsPage(preferences: preferences)
        }
        .padding(.top, 36)
    }

    private var finish: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
            Text("You're all set").font(.largeTitle.bold())
            Text("Isola is running in your notch. Its menu bar icon opens the widgets, and the gear there opens Settings.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 56)
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Open Isola when you log in", isOn: $preferences.launchAtLogin)
                Toggle("Tell me when there's a new version", isOn: $preferences.checkForUpdates)
                    .help("Once a day Isola asks GitHub for the latest version number. Nothing about you is sent.")
            }
            .toggleStyle(.switch)
            .padding(.top, 8)
            Button("Open Settings…", action: openSettings)
        }
        .padding(.top, 90)
    }
}

private struct Tip: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
