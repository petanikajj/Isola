import AppKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum UninstallPlan {
    /// Why this app can't be uninstalled here, or nil when it can.
    static func refusal(appURL: URL, bundleID: String?, ownBundleID: String?) -> String? {
        let name = appURL.deletingPathExtension().lastPathComponent
        if appURL.pathExtension != "app" { return "That isn't an app. Drop a .app from your Applications folder." }
        // Trashing a link leaves the real app behind, without its settings.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: appURL.path)) != nil {
            return "\(name) is only a link to an app. Drop the app itself."
        }
        let parents = [appURL, appURL.resolvingSymlinksInPath()].flatMap { $0.deletingLastPathComponent().pathComponents }
        if parents.contains(where: { $0.hasSuffix(".app") }) {
            return "\(name) is part of another app."
        }
        if appURL.resolvingSymlinksInPath().path.hasPrefix("/System/") { return "\(name) is part of macOS and can't be removed." }
        guard let bundleID, !bundleID.isEmpty else {
            if !FileManager.default.fileExists(atPath: appURL.path) { return "\(name) isn't there any more." }
            return "\(name) has no bundle identifier, so its files can't be found safely."
        }
        if bundleID.hasPrefix("com.apple.") { return "\(name) is an Apple app and can't be removed here." }
        if bundleID == ownBundleID { return "Isola can't uninstall itself. Quit it and drag it to the Trash." }
        return nil
    }

    /// Read from the file each time: Bundle caches by path and would report an app that has since been replaced.
    static func bundleID(of app: URL) -> String? {
        ["Contents/Info.plist", "WrappedBundle/Info.plist"]   // the second for iPhone and iPad apps
            .compactMap { NSDictionary(contentsOf: app.appending(path: $0))?["CFBundleIdentifier"] as? String }.first
    }

    /// True when a running app is this one, or a helper inside its bundle.
    static func isPart(of app: URL, bundleID: String, runningID: String?, runningURL: URL?) -> Bool {
        runningID == bundleID || runningURL.map { CleanupRules.encloses(app, $0) } == true
    }

    /// The app and its leftovers. Unchecked: everything another copy shares, and group containers, which other apps may share.
    static func items(app: URL, leftovers: [URL], hasOtherCopies: Bool) -> [CareItem] {
        [CareItem(url: app)] + leftovers.map {
            CareItem(url: $0, checked: !hasOtherCopies && $0.deletingLastPathComponent().lastPathComponent != "Group Containers")
        }
    }

    /// The middle of `prefix + middle + suffix` when it is one non-empty, dot-free component.
    static func oneComponent(_ name: String, prefix: String, suffix: String) -> String? {
        guard name.count > prefix.count + suffix.count, name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        return middle.contains(".") ? nil : String(middle)
    }

    /// The app's files in ~/Library, by exact bundle id only (no names, no fuzzy matching). `list` returns a folder's entry names.
    /// `isInstalled` keeps another app's LaunchAgent ("com.foo.App.canary.plist" when com.foo.App.canary exists).
    static func leftovers(bundleID id: String, ownID: String, home: URL, list: (URL) -> [String],
                          isInstalled: @escaping (String) -> Bool) -> [URL] {
        let rules: [(String, (String) -> Bool)] = [
            ("Application Support", { $0 == id }),
            ("Caches", { $0 == id }),
            ("Logs", { $0 == id }),
            ("Preferences", { $0 == id + ".plist" }),
            ("Preferences/ByHost", { oneComponent($0, prefix: id + ".", suffix: ".plist") != nil }),   // <id>.<host>.plist
            ("Containers", { $0 == id }),
            ("Group Containers", { $0 == id || oneComponent($0, prefix: "", suffix: "." + id) != nil }),   // <team>.<id>
            ("Saved Application State", { $0 == id + ".savedState" }),
            ("HTTPStorages", { $0 == id || $0 == id + ".binarycookies" }),
            ("WebKit", { $0 == id }),
            ("Cookies", { $0 == id + ".binarycookies" }),
            ("LaunchAgents", { name in
                if name == id + ".plist" { return true }
                guard let part = oneComponent(name, prefix: id + ".", suffix: ".plist") else { return false }
                return !isInstalled(id + "." + part)
            }),
            ("Application Scripts", { $0 == id }),
        ]
        let library = home.appending(path: "Library")
        return rules.flatMap { folder, matches in
            let dir = library.appending(path: folder)
            return list(dir).filter { matches($0) && $0 != "Isola" && !CleanupRules.isProtected($0, ownID: ownID) }.sorted().map { dir.appending(path: $0) }
        }
    }

    /// Installed copies of the app other than the one being removed.
    static func otherCopies(of app: URL, among copies: [URL]) -> [URL] {
        let path = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path }
        let own = path(app)
        return copies.filter { path($0) != own }
    }
}

@Observable final class Uninstaller {
    private(set) var app: URL?
    private(set) var bundleID = ""
    var items: [CareItem] = []
    private(set) var running: NSRunningApplication?
    private(set) var message: String?
    private(set) var warning = false
    private(set) var working = false
    /// Called with what was removed once everything chosen is in the Trash; set by MacCare.
    @ObservationIgnored var onFinished: (_ title: String, _ detail: String) -> Void = { _, _ in }
    /// Other installed copies when the plan was made.
    @ObservationIgnored private var others: [URL] = []
    @ObservationIgnored private var sizing: Task<Void, Never>?
    @ObservationIgnored private var sizingID = UUID()

    var name: String { app?.deletingPathExtension().lastPathComponent ?? "" }
    var selected: [CareItem] { items.filter(\.checked) }

    func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    func load(_ url: URL) {
        guard !working else { return }   // the move under way still reports on its own plan
        let id = UninstallPlan.bundleID(of: url)
        if let refusal = UninstallPlan.refusal(appURL: url, bundleID: id, ownBundleID: Bundle.main.bundleIdentifier) {
            reset()   // back to the drop zone, so the old plan can't be mistaken for this app's
            message = refusal
            warning = true
            return
        }
        guard let id else { return }
        reset()
        app = url
        bundleID = id
        let isInstalled = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        let leftovers = UninstallPlan.leftovers(bundleID: id, ownID: Bundle.main.bundleIdentifier ?? "",
                                                home: FileManager.default.homeDirectoryForCurrentUser,
                                                list: CareFiles.list, isInstalled: isInstalled)
        // Another copy shares these settings: list them, but leave them unchecked.
        others = Self.otherCopies(of: url, id: id)
        items = UninstallPlan.items(app: url, leftovers: leftovers, hasOtherCopies: !others.isEmpty)
        if let other = others.first {
            message = "Another copy is installed at \((other.path as NSString).abbreviatingWithTildeInPath); "
                + "its settings are shared, so they're unchecked."
            warning = true
        }
        refreshRunning()
        let urls = items.map(\.url), token = UUID()
        sizingID = token
        sizing = Task.detached(priority: .utility) { [weak self] in
            for url in urls {
                let size = CareFiles.diskSize(url)
                if Task.isCancelled { return }
                await self?.setSize(size, of: url, token: token)
            }
        }
    }

    private static func otherCopies(of url: URL, id: String) -> [URL] {
        UninstallPlan.otherCopies(of: url, among: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id))
    }

    /// Back to the drop zone; stops any sizing still running.
    func reset() {
        sizing?.cancel()
        sizing = nil
        app = nil
        bundleID = ""
        items = []
        running = nil
        others = []
        message = nil
        warning = false
    }

    private func setSize(_ size: Int64?, of url: URL, token: UUID) {
        guard token == sizingID, let i = items.firstIndex(where: { $0.url == url }) else { return }
        items[i].size = size
        items[i].sized = true
    }

    func refreshRunning() {
        guard let app else { running = nil; return }
        let parts = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && UninstallPlan.isPart(of: app, bundleID: bundleID, runningID: $0.bundleIdentifier, runningURL: $0.bundleURL)
        }
        running = parts.first { $0.bundleIdentifier == bundleID } ?? parts.first   // the app before its helpers
    }

    func quitApp() { running?.terminate() }   // the terminate notification refreshes `running`

    func trash() {
        refreshRunning()
        let chosen = selected
        guard let app, running == nil, !chosen.isEmpty, confirmTrash(chosen, app: name) else { return }
        refreshRunning()   // it may have been relaunched while the alert was open
        guard running == nil else { return }
        // The app at that path was replaced, or another copy appeared: what was confirmed isn't what is there now.
        guard UninstallPlan.bundleID(of: app) == bundleID, Set(Self.otherCopies(of: app, id: bundleID)) == Set(others),
              UninstallPlan.refusal(appURL: app, bundleID: bundleID, ownBundleID: Bundle.main.bundleIdentifier) == nil else {
            load(app)
            guard self.app != nil else { return }   // refused now: that message says why
            message = "\(app.deletingPathExtension().lastPathComponent) changed meanwhile, so nothing was moved. Check the list again."
            warning = true
            return
        }
        working = true
        let appName = name
        Task {
            let (moved, report) = await trashReport(chosen, first: app)
            working = false
            withAnimation(.smooth) {
                items.removeAll { moved.contains($0.url) }
                if moved.contains(app) { self.app = nil; bundleID = ""; items = [] }
                message = report
                warning = moved.count < chosen.count
            }
            if moved.count == chosen.count { onFinished("\(appName) uninstalled", StatsFormat.bytes(CareFiles.total(chosen))) }
        }
    }
}

struct UninstallView: View {
    let model: Uninstaller
    @State private var targeted = false
    /// Goes up only when a drag enters, so the icon bounces once per hover (not again on leave or drop).
    @State private var dropBounces = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if model.app == nil {
                dropZone.transition(.opacity)
            } else {
                plan.transition(.opacity)
            }
        }
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: model.app)
        .animation(reduceMotion ? Motion.fade : Motion.settle, value: model.message)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.load(url)
            return true
        } isTargeted: {
            if $0, !targeted, !reduceMotion { dropBounces += 1 }
            targeted = $0
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            model.refreshRunning()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            model.refreshRunning()
        }
    }

    private var dropZone: some View {
        VStack(spacing: 18) {
            CareHero(symbol: "arrow.down.app.fill", tint: .pink, title: "Drop an app here",
                     text: "Isola lists the app and the files it left in your Library.\nNothing is removed until you confirm.")
                .symbolEffect(.bounce, options: .nonRepeating, value: dropBounces)
            Button("Choose App…", action: model.choose)
                .buttonStyle(CapsuleButton(tint: .accentColor))
                .controlSize(.large)
            note.font(.system(size: 11)).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(targeted ? Color.accentColor.opacity(0.1) : .white.opacity(0.045))
            if targeted && !reduceMotion {
                MarchingBorder()   // exists only while a drag hovers, so its loop ends with it
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(targeted ? Color.accentColor : .white.opacity(0.14),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            }
        }
        .scaleEffect(targeted && !reduceMotion ? 1.015 : 1)
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.3, bounce: 0.3), value: targeted)
    }

    @ViewBuilder private var note: some View {
        if let message = model.message {
            Group {
                if model.warning {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text(message).foregroundStyle(.white.opacity(0.55))
                }
            }
            .id(message)   // a new message slides in again
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder private var plan: some View {
        @Bindable var model = model
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if let app = model.app {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    Text(model.bundleID).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                Button("Choose Another…", action: model.choose).buttonStyle(CapsuleButton()).disabled(model.working)
            }
            .padding(12)
            .careCard()
            if let running = model.running {
                HStack {
                    Label("Quit \(running.localizedName ?? model.name) first", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Quit", action: model.quitApp).buttonStyle(CapsuleButton(tint: .orange.opacity(0.6)))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(.orange.opacity(0.12)))
                .transition(.opacity)
            }
            List {
                ForEach($model.items) { item in
                    CareItemRow(item: item)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .careCard()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    let total = CareFiles.total(model.selected)
                    Text("\(model.selected.count) of \(model.items.count) selected · \(StatsFormat.bytes(total))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .numericRoll(total)
                    note.font(.system(size: 11)).lineLimit(2)
                }
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button("Move to Trash…", action: model.trash)
                    .buttonStyle(CapsuleButton(tint: .red))
                    .controlSize(.large)
                    .disabled(model.running != nil || model.selected.isEmpty || model.working)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// The drop zone's accent border, its dashes marching while a drag hovers.
private struct MarchingBorder: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5], dashPhase: phase))
            .onAppear { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { phase = -12 } }
    }
}
