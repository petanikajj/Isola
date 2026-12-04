import Foundation
import Observation

/// Looks up the latest GitHub release once a day (Settings → About can turn it off). The request carries no
/// personal data. While the repo is private GitHub answers 404 and nothing shows.
@Observable final class Updates {
    static let shared = Updates()

    struct Release: Equatable { let version: String, url: URL }
    /// A release newer than this copy, if there is one.
    private(set) var available: Release?
    private var loop: Task<Void, Never>?

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// On launch and every 24 h while the setting is on.
    func start() {
        loop?.cancel()
        // --test-update pretends 9.9.9 is out, to check how the links look.
        if CommandLine.arguments.contains("--test-update"), let source = ProjectLinks.source {
            available = Release(version: "9.9.9", url: source)
            return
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
              let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
              let url = URL(string: release.html_url) else { return }
        available = Self.isNewer(release.tag_name, than: Self.current) ? Release(version: Self.trim(release.tag_name), url: url) : nil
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

    private struct GitHubRelease: Decodable { let tag_name: String, html_url: String }
}
