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

    /// Moves the URLs to the Trash. What Isola may not move itself (apps from the App Store or an installer belong to
    /// root) goes through `finder`, which asks for an admin password.
    static func recycle(_ urls: [URL], finder: ([URL]) async -> String? = askFinder) async -> (moved: Set<URL>, error: String?) {
        var (moved, error): (Set<URL>, NSError?) = await withCheckedContinuation { done in
            NSWorkspace.shared.recycle(urls) { moved, error in
                // Compared by path: the keys may differ from what was passed in by a trailing slash.
                let paths = Set(moved.keys.map(\.standardizedFileURL.path))
                done.resume(returning: (Set(urls.filter { paths.contains($0.standardizedFileURL.path) }), error as NSError?))
            }
        }
        let exists = { (url: URL) in (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }
        let refused = urls.filter { !moved.contains($0) && exists($0) }
        guard let denied = error, denied.domain == NSCocoaErrorDomain, denied.code == NSFileWriteNoPermissionError,
              !refused.isEmpty else { return (moved, error?.localizedDescription) }
        let reason = await finder(refused)
        moved.formUnion(refused.filter { !exists($0) })
        return (moved, moved.count == urls.count ? nil : reason ?? denied.localizedDescription)
    }

    /// Has Finder move the URLs to the Trash. Returns why it didn't, when there is something clearer to say than
    /// the original error.
    static func askFinder(_ urls: [URL]) async -> String? {
        // Detached: the reply comes only after the password dialog is answered.
        let status = await Task.detached { () -> Int in
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEDelete),
                                               targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
                                               returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
            let files = NSAppleEventDescriptor.list()
            for url in urls { files.insert(NSAppleEventDescriptor(fileURL: url), at: 0) }   // 0 appends
            event.setParam(files, forKeyword: keyDirectObject)
            do {
                let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 600)
                return Int(reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0)
            } catch { return (error as NSError).code }
        }.value
        return switch status {
        case Int(userCanceledErr): "The password prompt was cancelled."
        case errAEEventNotPermitted: "Allow Isola to control Finder in System Settings → Privacy & Security → Automation."
        case 0: nil
        default: "Finder couldn't move it (error \(status))."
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
/// (admin password cancelled, Finder control not allowed), nothing else is.
func trashReport(_ items: [CareItem], first: URL? = nil,
                 recycle: ([URL]) async -> (moved: Set<URL>, error: String?) = { await CareFiles.recycle($0) }) async -> (moved: Set<URL>, message: String) {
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

/// The Mac Care window, styled like the menu bar panel: dark, soft cards, a sliding tab highlight.
struct MacCareView: View {
    @Bindable var care: MacCare
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            // Shares the title bar's row with the window buttons (the window has a full-size content view).
            ZStack {
                tabBar
                HStack(spacing: 5) {
                    Spacer()
                    IsolaMark().frame(width: 12, height: 12)
                    Text("Mac Care").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.35))
                .accessibilityHidden(true)
            }
            .padding(.leading, 80)   // clear of the traffic lights
            ZStack {
                switch care.tab {
                case .uninstall: UninstallView(model: care.uninstaller).transition(.opacity)
                case .clean: CleanupView(model: care.cleaner).transition(.opacity)
                }
            }
            .animation(Motion.fade, value: care.tab)
        }
        .padding([.horizontal, .bottom], 14)
        .padding(.top, 5)
        .frame(minWidth: 540, minHeight: 440)
        .background(BehindWindowBlur())
        .ignoresSafeArea()
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tab(.uninstall, title: "Uninstall", symbol: "trash")
            tab(.clean, title: "Clean up", symbol: "bubbles.and.sparkles")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.32, bounce: 0.1), value: care.tab)
        .fixedSize()
    }

    private func tab(_ tab: MacCareTab, title: String, symbol: String) -> some View {
        let selected = care.tab == tab
        return Button { care.tab = tab } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : .white.opacity(0.55))
                .padding(.horizontal, 12)
                .frame(height: 22)
                .background {
                    // Under Reduce Motion each tab has its own highlight, so it cross-fades instead of sliding.
                    if selected {
                        RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.22))
                            .matchedGeometryEffect(id: reduceMotion ? "tab.\(tab.rawValue)" : "tab", in: tabs)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The window's frosted-glass background: what's behind the window shows through, blurred.
/// (Under Reduce Transparency macOS draws it solid on its own.)
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active   // stays frosted when the window isn't key
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension View {
    /// The menu bar panel's card: a faint white fill with a hairline edge.
    func careCard(radius: CGFloat = 12) -> some View {
        background(RoundedRectangle(cornerRadius: radius).fill(.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

/// Isola's capsule button (as in the panel): translucent white, or filled with `tint`. Larger at `.controlSize(.large)`.
struct CapsuleButton: ButtonStyle {
    var tint: Color?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large
        return configuration.label
            .font(.system(size: large ? 13 : 11, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 18 : 10)
            .padding(.vertical, large ? 7 : 4)
            .background(Capsule().fill(tint ?? .white.opacity(0.15)))
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.35), value: configuration.isPressed)
    }
}

/// A big tinted icon, a title and a line or two of text: the empty, drop and scanning screens.
struct CareHero: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 14) {
            SettingsIcon(symbol: symbol, color: tint, size: 64)
                .shadow(color: tint.opacity(0.35), radius: 16, y: 4)
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            Text(text)
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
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
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if item.wasInUse {
                        Badge(text: "In use", color: .orange).help("Its app was open during the scan. Quit it before removing this.")
                    }
                }
                Text((item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Group {
                if item.sized {
                    Text(item.size.map(StatsFormat.bytes) ?? "—")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.55))
                        .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
                } else {
                    ProgressView().controlSize(.small).transition(.opacity)
                }
            }
            .animation(reduceMotion ? Motion.fade : .snappy, value: item.sized)
        }
    }
}
