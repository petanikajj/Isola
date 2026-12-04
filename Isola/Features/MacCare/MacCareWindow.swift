import AppKit
import SwiftUI

enum MacCareTab: String { case uninstall, clean }

/// A file or folder the uninstaller or cleaner offers to move to the Trash.
nonisolated struct CareItem: Identifiable {
    let url: URL
    var checked = true
    /// nil while unknown; see `sized`.
    var size: Int64?
    var sized = false
    /// The bundle id a cleanup item belongs to, and whether that app ran when it was listed.
    var owner: String?
    var wasInUse = false
    /// Listed because its app wasn't installed.
    var orphan = false
    var id: URL { url }
}

nonisolated enum CareFiles {
    /// Other apps' containers are never read: macOS asks the user for permission per app.
    static func isContainer(_ url: URL) -> Bool {
        url.path.contains("/Library/Containers/") || url.path.contains("/Library/Group Containers/")
    }

    /// Allocated size on disk, or nil when it (or part of it) can't be read.
    static func diskSize(_ url: URL) -> Int64? {
        measure(url).flatMap { $0.complete ? $0.bytes : nil }
    }

    /// The readable part's size and whether that is all of it.
    static func measure(_ url: URL) -> (bytes: Int64, complete: Bool)? {
        if isContainer(url) { return nil }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if values.isDirectory != true || values.isSymbolicLink == true { return (Int64(values.totalFileAllocatedSize ?? 0), true) }
        var complete = true
        guard FileManager.default.isReadableFile(atPath: url.path),
              let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                                                         errorHandler: { _, _ in complete = false; return true })
        else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            if Task.isCancelled { return nil }
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return (total, complete)
    }

    static func list(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    static func total(_ items: [CareItem]) -> Int64 { items.reduce(0) { $0 + ($1.size ?? 0) } }

    /// `atLeast` when some sizes are unknown (still being read, or containers, which never are).
    static func trashPrompt(count: Int, bytes: Int64, atLeast: Bool = false) -> String {
        let size = atLeast ? (bytes > 0 ? " (at least \(StatsFormat.bytes(bytes)))" : "") : " (\(StatsFormat.bytes(bytes)))"
        return "Move \(count) \(count == 1 ? "item" : "items")\(size) to the Trash?"
    }

    /// Every path, ~-abbreviated, one per line.
    static func trashList(_ urls: [URL]) -> String {
        urls.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
    }

    /// Moves the URLs to the Trash (Finder asks for an admin password itself when needed).
    static func recycle(_ urls: [URL]) async -> (moved: Set<URL>, error: String?) {
        await withCheckedContinuation { done in
            NSWorkspace.shared.recycle(urls) { moved, error in
                // Compared by path: the keys may differ from what was passed in by a trailing slash.
                let paths = Set(moved.keys.map(\.standardizedFileURL.path))
                done.resume(returning: (Set(urls.filter { paths.contains($0.standardizedFileURL.path) }), error?.localizedDescription))
            }
        }
    }
}

/// The one confirmation every removal goes through, listing every path. Esc cancels and Return does nothing.
/// `app` names the app being uninstalled.
@MainActor func confirmTrash(_ items: [CareItem], app: String? = nil) -> Bool {
    let alert = trashAlert(items, app: app)
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor func trashAlert(_ items: [CareItem], app: String? = nil) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = .warning
    let prompt = CareFiles.trashPrompt(count: items.count, bytes: CareFiles.total(items),
                                       atLeast: items.contains { $0.size == nil })
    alert.messageText = app.map { "Uninstall \($0)?" } ?? prompt
    alert.informativeText = [app == nil ? nil : prompt, "You can restore them from the Trash."]
        .compactMap { $0 }.joined(separator: "\n\n")
    let scroll = NSTextView.scrollableTextView()
    scroll.frame = NSRect(x: 0, y: 0, width: 420, height: min(220, CGFloat(items.count) * 16 + 16))
    if let list = scroll.documentView as? NSTextView {
        list.string = CareFiles.trashList(items.map(\.url))
        list.isEditable = false
        list.drawsBackground = false
        list.textColor = .labelColor
        list.font = .systemFont(ofSize: 11)
    }
    scroll.drawsBackground = false
    alert.accessoryView = scroll
    let trash = alert.addButton(withTitle: "Move to Trash")
    trash.hasDestructiveAction = true
    trash.keyEquivalent = ""
    let cancel = alert.addButton(withTitle: "Cancel")
    cancel.keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = cancel   // and Space must not press Move to Trash either
    return alert
}

/// Moves the items to the Trash and describes what happened. `first` goes before the rest: if it can't be moved
/// (admin password cancelled, no App Management), nothing else is.
func trashReport(_ items: [CareItem], first: URL? = nil,
                 recycle: ([URL]) async -> (moved: Set<URL>, error: String?) = CareFiles.recycle) async -> (moved: Set<URL>, message: String) {
    let rest = items.map(\.url).filter { $0 != first }
    var moved: Set<URL> = [], error: String?
    if let first, rest.count < items.count {
        (moved, error) = await recycle([first])
        guard moved.contains(first) else {
            return ([], "Couldn't move \(first.lastPathComponent), so nothing was moved." + (error.map { " \($0)" } ?? ""))
        }
    }
    if !rest.isEmpty {
        let result = await recycle(rest)
        moved.formUnion(result.moved)
        error = result.error
    }
    var message = "Moved \(moved.count) \(moved.count == 1 ? "item" : "items") to the Trash."
    let failed = items.filter { !moved.contains($0.url) }
    if !failed.isEmpty {
        // The reason before the names: the label may cut off a long list.
        message += " \(failed.count) couldn't be moved" + (error.map { " (\($0))" } ?? "")
        message += ": \(failed.map { $0.url.lastPathComponent }.joined(separator: ", "))."
    }
    return (moved, message)
}

struct MacCareView: View {
    @Bindable var care: MacCare

    var body: some View {
        VStack(spacing: 0) {
            Picker("Mode", selection: $care.tab) {
                Text("Uninstall").tag(MacCareTab.uninstall)
                Text("Clean up").tag(MacCareTab.clean)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 10)
            Divider()
            ZStack {
                switch care.tab {
                case .uninstall: UninstallView(model: care.uninstaller).transition(.opacity)
                case .clean: CleanupView(model: care.cleaner).transition(.opacity)
                }
            }
            .animation(Motion.fade, value: care.tab)
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}

/// A checkbox row: icon, name, path and size.
struct CareItemRow: View {
    @Binding var item: CareItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $item.checked)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityLabel(item.url.lastPathComponent)
            // A container's icon would read its metadata, which triggers the per-app permission prompt.
            Image(nsImage: CareFiles.isContainer(item.url) ? NSWorkspace.shared.icon(for: .folder)
                                                            : NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent).lineLimit(1)
                Text((item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Group {
                if item.sized {
                    Text(item.size.map(StatsFormat.bytes) ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
                } else {
                    ProgressView().controlSize(.small).transition(.opacity)
                }
            }
            .animation(reduceMotion ? Motion.fade : .snappy, value: item.sized)
        }
    }
}
