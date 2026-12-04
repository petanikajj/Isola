import Testing
import Foundation
@testable import Isola

@MainActor
final class MacCareTests {
    private let box = DefaultsBox()

    /// #expect can't call a mutating method on a captured var.
    private func press(_ counter: inout EscCounter, _ time: TimeInterval) -> Bool { counter.press(at: time) }

    @Test func fiveQuickEscPressesExit() {
        var counter = EscCounter()
        #expect(!press(&counter, 10))
        #expect(!press(&counter, 11))
        #expect(!press(&counter, 12.5))   // exactly the 1.5 s gap still counts
        #expect(!press(&counter, 13))
        #expect(press(&counter, 14))
        #expect(counter.count == 0)
    }

    @Test func aSlowPressRestartsTheCount() {
        var counter = EscCounter()
        for t in [0.0, 1, 2, 3] { #expect(!press(&counter, t)) }
        #expect(!press(&counter, 4.6))    // 1.6 s late: back to 1
        #expect(counter.count == 1)
        for t in [5.0, 6, 7] { #expect(!press(&counter, t)) }
        #expect(press(&counter, 8))
    }

    @Test func countStartsOverAfterExiting() {
        var counter = EscCounter()
        for t in [0.0, 0.1, 0.2, 0.3] { _ = press(&counter, t) }
        #expect(press(&counter, 0.4))
        #expect(!press(&counter, 0.5))
        #expect(counter.count == 1)
    }

    @Test func anyOtherKeyRestartsTheCount() {
        // Esc, A, Esc ×4: a cloth sweeping across the keyboard mustn't exit.
        var counter = EscCounter()
        #expect(!press(&counter, 0))
        counter.reset()
        for t in [0.2, 0.4, 0.6, 0.8] { #expect(!press(&counter, t)) }
        #expect(counter.count == 4)
        #expect(press(&counter, 1.0))
    }

    @Test func macCareIsAPanelWidgetOnByDefault() {
        #expect(Feature.macCare.hasWidget && !Feature.macCare.livesInIsland && Feature.macCare.enabledByDefault)
        #expect(SettingsPage.widgets.features.contains(.macCare))
    }

    @Test func storedFeatureListGainsMacCareOnce() {
        let d = box.make()
        d.set(["media", "calendar"], forKey: "isola.enabledFeatures")   // stored before Mac Care existed
        let p = Preferences(defaults: d)
        #expect(p.enabledFeatures == [.media, .calendar, .macCare])
        p.setEnabled(.macCare, false)
        #expect(!Preferences(defaults: d).isEnabled(.macCare))   // turning it off sticks
    }

    // MARK: Uninstaller

    private let home = URL(filePath: "/Users/test")

    /// Fake Library listing: folder (relative to ~/Library) → entry names.
    private func leftovers(_ folders: [String: [String]], id: String = "com.foo.App",
                           installed: Set<String> = []) -> [String] {
        UninstallPlan.leftovers(bundleID: id, ownID: "app.isola.Isola", home: home, list: { url in
            folders[String(url.path.dropFirst("/Users/test/Library/".count))] ?? []
        }, isInstalled: installed.contains).map { String($0.path.dropFirst("/Users/test/Library/".count)) }
    }

    @Test func siblingAppsFilesAreNotLeftovers() {
        // Removing Chrome must not take Chrome Canary's per-host prefs or agents.
        let found = leftovers([
            "Preferences/ByHost": ["com.google.Chrome.1234-ABCD.plist", "com.google.Chrome.canary.1234-ABCD.plist"],
            "LaunchAgents": ["com.google.Chrome.plist", "com.google.Chrome.updater.plist",
                             "com.google.Chrome.canary.plist", "com.google.Chrome.canary.updater.plist"],
            "Group Containers": ["EQHXZ8M8AV.com.google.Chrome", "EQHXZ8M8AV.group.com.google.Chrome",
                                 "EQHXZ8M8AV.com.google.Chrome.canary"],
        ], id: "com.google.Chrome", installed: ["com.google.Chrome.canary"])
        #expect(found == [
            "Preferences/ByHost/com.google.Chrome.1234-ABCD.plist",
            "Group Containers/EQHXZ8M8AV.com.google.Chrome",
            "LaunchAgents/com.google.Chrome.plist", "LaunchAgents/com.google.Chrome.updater.plist",
        ])
    }

    @Test func otherInstalledCopiesAreFound() {
        let dropped = URL(filePath: "/Users/test/Downloads/Foo.app")
        let live = URL(filePath: "/Applications/Foo.app")
        #expect(UninstallPlan.otherCopies(of: dropped, among: [live, URL(filePath: "/Users/test/Downloads/Foo.app/")]) == [live])
        #expect(UninstallPlan.otherCopies(of: live, among: [live]).isEmpty)
    }

    @Test func confirmationListsEveryPath() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls = (1...10).map { home.appending(path: "Library/Caches/com.foo.App\($0)") }
        let lines = CareFiles.trashList(urls).components(separatedBy: "\n")
        #expect(lines.count == 10)
        #expect(lines.first == "~/Library/Caches/com.foo.App1")
        #expect(lines.last == "~/Library/Caches/com.foo.App10")
    }

    @Test func leftoversMatchExactNamesOnly() {
        let found = leftovers([
            "Application Support": ["com.foo.App", "com.foo.AppHelper", "App", "AppStore", "com.foo"],
            "Caches": ["com.foo.App", "com.foo.App.ShipIt"],
            "Preferences": ["com.foo.App.plist", "com.foo.AppHelper.plist", "com.foo.App.helper.plist"],
            "Preferences/ByHost": ["com.foo.App.1234-ABCD.plist", "com.foo.AppHelper.1234.plist"],
            "Containers": ["com.foo.App", "com.foo.AppHelper"],
            "Group Containers": ["ABCDE12345.com.foo.App", "group.com.foo.AppHelper", "com.foo.App"],
            "Saved Application State": ["com.foo.App.savedState", "com.foo.AppHelper.savedState"],
            "HTTPStorages": ["com.foo.App", "com.foo.App.binarycookies", "com.foo.AppHelper"],
            "Cookies": ["com.foo.App.binarycookies"],
            "LaunchAgents": ["com.foo.App.updater.plist", "com.foo.AppHelper.plist"],
            "Logs": ["App", "Apps"],
        ])
        #expect(found == [
            "Application Support/com.foo.App",
            "Caches/com.foo.App",
            "Preferences/com.foo.App.plist",
            "Preferences/ByHost/com.foo.App.1234-ABCD.plist",
            "Containers/com.foo.App",
            "Group Containers/ABCDE12345.com.foo.App", "Group Containers/com.foo.App",
            "Saved Application State/com.foo.App.savedState",
            "HTTPStorages/com.foo.App", "HTTPStorages/com.foo.App.binarycookies",
            "Cookies/com.foo.App.binarycookies",
            "LaunchAgents/com.foo.App.updater.plist",
        ])
    }

    @Test func refusesSystemAppleUnidentifiedAndSelf() {
        let own = "app.isola.Isola"
        func refused(_ path: String, _ id: String?) -> Bool {
            UninstallPlan.refusal(appURL: URL(filePath: path), bundleID: id, ownBundleID: own) != nil
        }
        #expect(refused("/System/Applications/Chess.app", "org.example.chess"))
        #expect(refused("/Applications/Safari.app", "com.apple.Safari"))
        #expect(refused("/Applications/Thing.app", nil))
        #expect(refused("/Applications/Thing.app", ""))
        #expect(refused("/Applications/Isola.app", own))
        #expect(refused("/Users/test/notes.txt", "com.foo.App"))
        #expect(refused("/Applications/Foo.app/Contents/Library/LoginItems/FooHelper.app", "com.foo.App.helper"))
        #expect(!refused("/Applications/Thing.app", "com.foo.App"))
    }

    @Test func trashPromptCountsAndSizes() {
        #expect(CareFiles.trashPrompt(count: 1, bytes: 0) == "Move 1 item (\(StatsFormat.bytes(0))) to the Trash?")
        #expect(CareFiles.trashPrompt(count: 7, bytes: 1_200_000_000) == "Move 7 items (\(StatsFormat.bytes(1_200_000_000))) to the Trash?")
    }

    // MARK: Cleaner

    @Test func reverseDNSNames() {
        for name in ["com.vendor.App", "io.tailscale.ipn.macos", "us.zoom.xos", "org.mozilla.firefox", "com.foo-bar.App_2"] {
            #expect(CleanupRules.isReverseDNS(name), "\(name)")
        }
        for name in ["Google", "com.vendor", "Com.vendor.App", "com..App", "com.vendor.App.", "com.vendor.My App",
                     "Code Cache", "1com.vendor.App", "website.vendor.App"] {
            #expect(!CleanupRules.isReverseDNS(name), "\(name)")
        }
    }

    @Test func bundleIDFromLibraryNames() {
        #expect(CleanupRules.bundleID(fromName: "com.foo.App.plist", suffix: ".plist") == "com.foo.App")
        #expect(CleanupRules.bundleID(fromName: "com.foo.App.savedState", suffix: ".savedState") == "com.foo.App")
        #expect(CleanupRules.bundleID(fromName: "com.foo.App", suffix: ".plist") == nil)
        #expect(CleanupRules.bundleID(fromName: "loginwindow.plist", suffix: ".plist") == nil)
        #expect(CleanupRules.bundleID(fromName: "com.foo.App", suffix: "") == "com.foo.App")
    }

    @Test func appleAndIsolaFilesAreProtected() {
        #expect(CleanupRules.isProtected("com.apple.Safari", ownID: "app.isola.Isola"))
        #expect(CleanupRules.isProtected("app.isola.Isola", ownID: "app.isola.Isola"))
        #expect(CleanupRules.isProtected("app.isola.Isola.plist", ownID: "app.isola.Isola"))
        #expect(!CleanupRules.isProtected("app.isola.IsolaHelper", ownID: "app.isola.Isola"))
        #expect(!CleanupRules.isProtected("com.applesauce.App", ownID: "app.isola.Isola"))
        #expect(CleanupRules.isProtected("group.com.apple.mail", ownID: ""))
        #expect(CleanupRules.isProtected("systemgroup.com.apple.configurationprofiles", ownID: ""))
        #expect(!CleanupRules.isProtected("com.foo.App", ownID: ""))
    }

    @Test func folderIsolaRunsFromIsInUse() {
        let app = URL(filePath: "/Users/test/Library/Developer/Xcode/DerivedData/IsolaRelease/Build/Products/Release/Isola.app")
        #expect(CleanupRules.encloses(URL(filePath: "/Users/test/Library/Developer/Xcode/DerivedData/IsolaRelease"), app))
        #expect(!CleanupRules.encloses(URL(filePath: "/Users/test/Library/Developer/Xcode/DerivedData/Isola"), app))
    }

    @Test func helperIDsCountAsInstalledWithTheirApp() {
        #expect(CleanupRules.idAndParents("com.foo.App.helper") == ["com.foo.App.helper", "com.foo.App", "com.foo"])
        #expect(CleanupRules.idAndParents("com.foo.App") == ["com.foo.App", "com.foo"])
    }

    @Test func scanSortsCategoriesAndSkipsProtectedItems() throws {
        let home = URL(filePath: NSTemporaryDirectory()).appending(path: "isola-cleaner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let lib = home.appending(path: "Library")
        func file(_ path: String) throws {
            let url = lib.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 5000).write(to: url)
        }
        for path in ["Caches/com.foo.App/a", "Caches/Homebrew/b", "Caches/com.apple.Safari/c", "Caches/app.isola.Isola/d",
                     "Caches/com.gone.Old/e", "Logs/Thing.log", "Preferences/com.gone.Old.plist",
                     "Preferences/group.com.apple.mail.plist",
                     "Preferences/com.foo.App.helper.plist", "Preferences/com.apple.dock.plist"] {
            try file(path)
        }
        let result = try #require(CleanupRules.scan(home: home, ownID: "app.isola.Isola", ownBundle: URL(filePath: "/Applications/Isola.app"),
                                                    list: CareFiles.list) { $0 == "com.foo.App" })
        let names = Dictionary(uniqueKeysWithValues: result.map { ($0.title, Set($0.items.map(\.url.lastPathComponent))) })
        #expect(names["App caches"] == ["com.foo.App", "Homebrew"])
        #expect(names["Logs"] == ["Thing.log"])
        #expect(names["Leftovers of removed apps"] == ["com.gone.Old", "com.gone.Old.plist"])
        #expect(result.first { $0.title == "Leftovers of removed apps" }?.items.allSatisfy { !$0.checked } == true)
        // Only an app's reverse-DNS cache is checked; plain names may be macOS's own.
        let caches = result.first { $0.title == "App caches" }?.items ?? []
        #expect(Set(caches.filter(\.checked).map(\.url.lastPathComponent)) == ["com.foo.App"])
        #expect(result.first { $0.title == "Logs" }?.items.allSatisfy { !$0.checked } == true)
    }
}
