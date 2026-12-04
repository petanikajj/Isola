import AppKit
import SwiftUI

nonisolated struct CleanupCategory: Identifiable {
    let title: String
    let symbol: String
    let note: String?
    var items: [CareItem]
    var expanded = false
    var id: String { title }
}

nonisolated enum CleanupRules {
    /// "com.vendor.App": three or more dot-separated parts, starting with a short lowercase domain.
    static func isReverseDNS(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let top = parts.first, (2...6).contains(top.count),
              top.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// The bundle id a Library entry is named after ("com.foo.App.plist" with suffix ".plist"), if any.
    static func bundleID(fromName name: String, suffix: String) -> String? {
        guard suffix.isEmpty || name.hasSuffix(suffix) else { return nil }
        let id = String(name.dropLast(suffix.count))
        return isReverseDNS(id) ? id : nil
    }

    /// Never offered: Apple's own files and Isola's.
    static func isProtected(_ name: String, ownID: String) -> Bool {
        ["com.apple.", "group.com.apple.", "systemgroup.com.apple."].contains { name.hasPrefix($0) }
            || (!ownID.isEmpty && (name == ownID || name.hasPrefix(ownID + ".")))
    }

    /// True when `item` is `inner` or a folder containing it (e.g. the DerivedData folder Isola runs from).
    static func encloses(_ item: URL, _ inner: URL) -> Bool {
        let a = item.resolvingSymlinksInPath().path, b = inner.resolvingSymlinksInPath().path
        return b == a || b.hasPrefix(a + "/")
    }

    /// The id and its parents down to two parts, so "com.foo.App.helper" counts as installed with "com.foo.App".
    static func idAndParents(_ id: String) -> [String] {
        let parts = id.split(separator: ".")
        return stride(from: parts.count, through: 2, by: -1).map { parts.prefix($0).joined(separator: ".") }
    }

    /// True when the app `owner` belongs to, or a helper of it, is running.
    static func isInUse(_ owner: String, running: Set<String>) -> Bool {
        let running = running.map { $0.lowercased() }, owner = owner.lowercased()
        return idAndParents(owner).contains(where: running.contains) || running.contains { $0.hasPrefix(owner + ".") }
    }

    /// True when the item's state changed since it was listed: its app was installed again, or started.
    static func isStale(_ item: CareItem, running: Set<String>, isInstalled: (String) -> Bool) -> Bool {
        guard let owner = item.owner else { return false }
        if item.orphan && idAndParents(owner).contains(where: isInstalled) { return true }
        return !item.wasInUse && isInUse(owner, running: running)
    }

    /// Reads names and sizes only; nil when cancelled.
    /// `progress` gets the name of each folder as it is sized.
    static func scan(home: URL, ownID: String, ownBundle: URL, running: Set<String> = [], list: (URL) -> [String],
                     isInstalled: (String) -> Bool, progress: (String) -> Void = { _ in }) -> [CleanupCategory]? {
        let library = home.appending(path: "Library")
        func children(_ folder: String) -> [URL] {
            let dir = library.appending(path: folder)
            // A folder linked to somewhere else could hold anything.
            guard dir.resolvingSymlinksInPath().path == library.resolvingSymlinksInPath().path + "/" + folder else { return [] }
            return list(dir).map { dir.appending(path: $0) }
        }
        // Containers and Group Containers are never read: macOS asks for permission per app.
        var leftovers: [URL: String] = [:]   // item → the id it is named after
        var order: [URL] = []
        for (folder, suffix) in [("Application Support", ""), ("Caches", ""), ("Preferences", ".plist"),
                                 ("Saved Application State", ".savedState")] {
            for url in children(folder) {
                guard let id = bundleID(fromName: url.lastPathComponent, suffix: suffix), !isProtected(id, ownID: ownID),
                      !idAndParents(id).contains(where: isInstalled) else { continue }
                leftovers[url] = id
                order.append(url)
            }
        }
        let keep: (URL) -> Bool = {
            !isProtected($0.lastPathComponent, ownID: ownID) && !encloses($0, ownBundle) && leftovers[$0] == nil
        }
        // Caches and logs are checked only under an app's reverse-DNS name, and only while that app isn't running; plain
        // names ("CloudKit", "DiagnosticReports") are often macOS's own. Xcode's data may be in use by a command-line build.
        let appName: (URL) -> String? = { isReverseDNS($0.lastPathComponent) ? $0.lastPathComponent : nil }
        let groups: [(title: String, symbol: String, note: String?, check: Bool, owner: (URL) -> String?, urls: [URL])] = [
            ("App caches", "archivebox", nil, true, appName, children("Caches").filter(keep)),
            ("Logs", "doc.text", nil, true, appName, children("Logs").filter(keep)),
            ("Xcode", "hammer", nil, false, { _ in "com.apple.dt.Xcode" },
             (children("Developer/Xcode/DerivedData") + children("Developer/Xcode/iOS DeviceSupport")).filter(keep)),
            ("Leftovers of removed apps", "shippingbox", "Review before removing — some belong to helpers or command-line tools.",
             false, { leftovers[$0] }, order),
        ]
        var categories: [CleanupCategory] = []
        for group in groups {
            var items: [CareItem] = []
            for url in group.urls {
                if Task.isCancelled { return nil }
                progress(url.lastPathComponent)
                let measured = CareFiles.measure(url)
                if measured?.bytes == 0 { continue }
                let size = measured?.complete == true ? measured?.bytes : nil
                let owner = group.owner(url), inUse = owner.map { isInUse($0, running: running) } ?? false
                // Never checked when its size is unknown: some of it can't be read.
                items.append(CareItem(url: url, checked: group.check && owner != nil && !inUse && size != nil, size: size, sized: true,
                                      owner: owner, wasInUse: inUse, orphan: leftovers[url] != nil))
            }
            items.sort { ($0.size ?? 0) > ($1.size ?? 0) }
            if !items.isEmpty {
                categories.append(CleanupCategory(title: group.title, symbol: group.symbol, note: group.note, items: items))
            }
        }
        return categories
    }
}

@Observable final class Cleaner {
    var categories: [CleanupCategory] = []
    private(set) var scanning = false
    private(set) var scanned = false
    private(set) var working = false
    private(set) var message: String?
    /// The folder the scan is sizing right now.
    private(set) var current = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The scan whose result is still wanted; an older or cancelled one's result is dropped.
    @ObservationIgnored private var scanID: UUID?

    var selected: [CareItem] { categories.flatMap { $0.items.filter(\.checked) } }

    private static var running: Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    func scan() {
        guard !working else { return }
        task?.cancel()
        scanning = true
        message = nil
        current = ""
        let home = FileManager.default.homeDirectoryForCurrentUser
        let ownID = Bundle.main.bundleIdentifier ?? "", ownBundle = Bundle.main.bundleURL, running = Self.running
        let id = UUID()
        scanID = id
        task = Task.detached(priority: .userInitiated) { [weak self] in
            // At most ~10 caption updates a second: one per folder would re-render hundreds of times for nothing.
            var last = ContinuousClock.now - .seconds(1)
            let result = CleanupRules.scan(home: home, ownID: ownID, ownBundle: ownBundle, running: running, list: CareFiles.list,
                                           isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
                                           progress: { name in
                                               guard ContinuousClock.now - last >= .milliseconds(100) else { return }
                                               last = .now
                                               Task { @MainActor in self?.showProgress(name, id: id) }
                                           })
            if let result { await self?.finish(result, id: id) }
        }
    }

    private func showProgress(_ name: String, id: UUID) {
        guard scanID == id, scanning else { return }
        current = name
    }

    private func finish(_ result: [CleanupCategory], id: UUID) {
        guard scanID == id else { return }   // cancelled or superseded meanwhile
        withAnimation(.smooth) {
            categories = result
            scanning = false
            scanned = true
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        scanID = nil
        scanning = false
    }

    /// The window closed: nothing keeps walking the disk, and the list doesn't go stale behind it.
    func close() {
        cancel()
        guard !working else { return }
        categories = []
        scanned = false
        message = nil
    }

    func trash() {
        let confirmed = selected
        guard !confirmed.isEmpty, confirmTrash(confirmed) else { return }
        let running = Self.running
        let chosen = confirmed.filter {
            !CleanupRules.isStale($0, running: running) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        }
        let skipped = confirmed.count - chosen.count
        working = true
        Task {
            var (moved, report) = await trashReport(chosen)
            if skipped > 0 { report += " Skipped \(skipped) whose app was opened or installed since the scan." }
            withAnimation(.smooth) {
                for i in categories.indices { categories[i].items.removeAll { moved.contains($0.url) } }
                categories.removeAll { $0.items.isEmpty }
                message = report
            }
            working = false
        }
    }
}

struct CleanupView: View {
    @Bindable var model: Cleaner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.scanning {
                scanningView.transition(.opacity)
            } else if !model.scanned || model.categories.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: model.scanned ? "checkmark.circle" : "bubbles.and.sparkles")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(model.scanned ? "Nothing to clean up" : "Clean up").font(.title3.weight(.medium))
                    Text(model.message ?? "Finds app caches, logs, Xcode data and files left by apps you removed.\nNothing is removed until you confirm.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button(model.scanned ? "Scan Again" : "Scan", action: model.scan)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                results.transition(.opacity)
            }
        }
        .animation(reduceMotion ? Motion.fade : .smooth, value: model.scanning)
    }

    /// Pulsing symbol, an indeterminate bar and the folder being sized; only on screen while scanning.
    private var scanningView: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubbles.and.sparkles")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse, isActive: !reduceMotion)
            Text("Scanning your Library…").font(.title3.weight(.medium))
            ProgressView().progressViewStyle(.linear).frame(width: 220)
            Text(model.current.isEmpty ? " " : model.current)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 280)
            Button("Cancel", action: model.cancel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        VStack(spacing: 0) {
            List {
                ForEach($model.categories) { $category in
                    Section {
                        DisclosureGroup(isExpanded: $category.expanded.animation(reduceMotion ? Motion.fade : .snappy)) {
                            ForEach($category.items) { $item in CareItemRow(item: $item) }
                        } label: {
                            HStack {
                                Toggle(sources: $category.items, isOn: \.checked) {
                                    HStack(spacing: 6) {
                                        Image(systemName: category.symbol).frame(width: 18)
                                        Text(category.title)
                                        Text("\(category.items.count)").foregroundStyle(.secondary).numericRoll(category.items.count)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                Spacer()
                                let total = CareFiles.total(category.items)
                                Text(StatsFormat.bytes(total))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .numericRoll(total)
                            }
                        }
                        if let note = category.note {
                            Text(note).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    let total = CareFiles.total(model.selected)
                    Text("\(model.selected.count) selected · \(StatsFormat.bytes(total))")
                        .monospacedDigit()
                        .numericRoll(total)
                    if let message = model.message { Text(message).font(.caption).lineLimit(2) }
                    Text("Space is freed after you empty the Trash.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button("Open Trash") {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash"))
                }
                Button("Scan Again", action: model.scan).disabled(model.working)
                Button("Move to Trash…", action: model.trash)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.selected.isEmpty || model.working)
            }
            .padding(14)
        }
    }
}
