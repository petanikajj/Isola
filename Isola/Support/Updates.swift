import AppKit
import Observation
import Sparkle

/// Looks up the latest GitHub release once a day (Settings → About can turn it off). The request carries no
/// personal data. The "available" link then installs it with Sparkle, which reads docs/appcast.xml (written by
/// scripts/release.sh) and only installs a zip carrying the release key's signature and this copy's code signature.
@Observable final class Updates {
    static let shared = Updates()

    struct Release: Equatable { let version: String }
    @ObservationIgnored private let feed = TestFeed()
    @ObservationIgnored private lazy var sparkle = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: feed, userDriverDelegate: nil)
    /// A release newer than this copy, if there is one.
    private(set) var available: Release?
    private var loop: Task<Void, Never>?

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// On launch and every 24 h while the setting is on.
    func start() {
        loop?.cancel()
        // --test-update pretends 9.9.9 is out, to check how the links look.
        if CommandLine.arguments.contains("--test-update") {
            available = Release(version: "9.9.9")
            return
        }
        // --test-feed <url> --test-install: install from a local appcast without a click, on quit (for testing).
        if CommandLine.arguments.contains("--test-install") {
            sparkle.updater.automaticallyDownloadsUpdates = true
            sparkle.updater.checkForUpdatesInBackground()
        }
        loop = Task {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func check() async {
        guard Preferences.shared.checkForUpdates else { available = nil; return }
        guard let source = ProjectLinks.source,
              let api = URL(string: "https://api.github.com/repos" + source.path + "/releases/latest"),
              let data = try? await HTTP.get(api),
              let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else { return }
        available = Self.isNewer(release.tag_name, than: Self.current) ? Release(version: Self.trim(release.tag_name)) : nil
    }

    /// Shows Sparkle's window: Install Update, then Install and Relaunch.
    func install() {
        NSApp.activate()
        sparkle.checkForUpdates(nil)
    }

    /// Compares dotted numbers, so 0.10.0 is newer than 0.9.1; a leading "v" is ignored.
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
        let a = trim(tag).split(separator: ".").map { Int($0) ?? 0 }, b = trim(current).split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) where (i < a.count ? a[i] : 0) != (i < b.count ? b[i] : 0) {
            return (i < a.count ? a[i] : 0) > (i < b.count ? b[i] : 0)
        }
        return false
    }

    nonisolated private static func trim(_ tag: String) -> String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }

    private struct GitHubRelease: Decodable { let tag_name: String }

    private final class TestFeed: NSObject, SPUUpdaterDelegate {
        func feedURLString(for updater: SPUUpdater) -> String? {
            let args = CommandLine.arguments
            guard let i = args.firstIndex(of: "--test-feed"), args.indices.contains(i + 1) else { return nil }
            return args[i + 1]
        }
    }
}
