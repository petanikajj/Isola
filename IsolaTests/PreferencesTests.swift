import Testing
import Foundation
@testable import Isola

/// Throwaway defaults in the temporary folder. Never in ~/Library/Preferences: cfprefsd writes an empty file back there
/// after a test has deleted it, so every run used to leave dozens behind.
final class DefaultsBox {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "isola-defaults-\(UUID().uuidString)")

    func make() -> UserDefaults {
        UserDefaults(suiteName: dir.appending(path: UUID().uuidString).path)!   // a path keeps its file at that path
    }

    deinit { try? FileManager.default.removeItem(at: dir) }
}

@MainActor
final class PreferencesHUDTests {
    private let box = DefaultsBox()
    private func makeDefaults() -> UserDefaults { box.make() }

    @Test func newPropertiesHaveDefaults() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.enabledHUDs == Set(HUDKind.allCases))
        #expect(p.replaceSystemHUD)
        #expect(!p.realAudioVisualizer)
        #expect(p.airPods3D)
    }

    @Test func airPods3DRoundTrip() {
        let defaults = makeDefaults()
        Preferences(defaults: defaults).airPods3D = false
        #expect(!Preferences(defaults: defaults).airPods3D)
    }

    @Test func enabledHUDsRoundTrip() {
        let defaults = makeDefaults()
        Preferences(defaults: defaults).enabledHUDs = [.volume, .battery]
        #expect(Preferences(defaults: defaults).enabledHUDs == [.volume, .battery])
    }

    @Test func unknownHUDValuesAreIgnored() {
        let defaults = makeDefaults()
        defaults.set(["volume", "nope", "battery"], forKey: "isola.enabledHUDs")
        #expect(Preferences(defaults: defaults).enabledHUDs == [.volume, .battery])
    }
}

@MainActor
final class PreferencesPhase2Tests {
    private let box = DefaultsBox()
    private func makeDefaults() -> UserDefaults { box.make() }

    @Test func defaults() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.clipboardLimit == 50)
        #expect(p.keepAwakeDefault == 3600)
    }

    @Test func roundTrip() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        p.clipboardLimit = 200
        p.keepAwakeDefault = nil
        let q = Preferences(defaults: d)
        #expect(q.clipboardLimit == 200)
        #expect(q.keepAwakeDefault == nil)
        q.keepAwakeDefault = 900
        #expect(Preferences(defaults: d).keepAwakeDefault == 900)
    }

    @Test func invalidLimitFallsBack() {
        let d = makeDefaults()
        d.set(77, forKey: "isola.clipboardLimit")
        #expect(Preferences(defaults: d).clipboardLimit == 50)
    }
}

@MainActor
final class PreferencesIslandTests {
    private let box = DefaultsBox()
    private func makeDefaults() -> UserDefaults { box.make() }

    @Test func defaults() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.islandStyle == .notch)
        #expect(p.islandAnimation == .bouncy)
        #expect(p.hoverEffect == .squish)
        #expect(p.hapticEvents == [.open])
    }

    @Test func styleAndHapticsRoundTrip() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        p.islandStyle = .pill
        p.hapticEvents = [.hover, .levelSteps]
        let q = Preferences(defaults: d)
        #expect(q.islandStyle == .pill)
        #expect(q.hapticEvents == [.hover, .levelSteps])
    }

    @Test func unknownRawValuesAreIgnored() {
        let d = makeDefaults()
        d.set("sideways", forKey: "isola.islandStyle")
        d.set("wobbly", forKey: "isola.islandAnimation")
        d.set("loud", forKey: "isola.hoverEffect")
        d.set(["close", "nope"], forKey: "isola.hapticEvents")
        let p = Preferences(defaults: d)
        #expect(p.islandStyle == .notch)
        #expect(p.islandAnimation == .bouncy)
        #expect(p.hoverEffect == .squish)
        #expect(p.hapticEvents == [.close])
    }

    @Test func oldHapticsFeatureIsStillLoadable() {
        let d = makeDefaults()
        d.set(["media", "haptics"], forKey: "isola.enabledFeatures")
        #expect(Preferences(defaults: d).enabledFeatures == [.media, .macCare])   // Mac Care joins pre-existing lists once
    }

    @Test func clipboardStartsOffForNewInstalls() {
        #expect(!Preferences(defaults: makeDefaults()).enabledFeatures.contains(.clipboard))
    }

    @Test func clipboardStaysOnForExistingUsers() {
        let d = makeDefaults()
        d.set(["media", "clipboard"], forKey: "isola.enabledFeatures")
        d.set(Feature.allCases.map(\.rawValue), forKey: "isola.seenFeatures")
        #expect(Preferences(defaults: d).enabledFeatures.contains(.clipboard))
    }
}

@MainActor
final class PreferencesPhase4Tests {
    private let box = DefaultsBox()
    private func makeDefaults() -> UserDefaults { box.make() }

    @Test func defaults() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.focusMinutes == 25)
        #expect(p.breakMinutes == 5)
        #expect(p.focusDistractions.isEmpty)
        #expect(p.devRepos.isEmpty)
        #expect(!p.translateTarget.isEmpty)
        for feature in [Feature.ai, .devActivities, .notchShare, .smartContext, .focusCoach, .translate] {
            #expect(!p.enabledFeatures.contains(feature))
        }
    }

    @Test func roundTrip() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        p.focusMinutes = 45
        p.breakMinutes = 10
        p.focusDistractions = ["com.apple.Safari"]
        p.translateTarget = "ja"
        p.devRepos = ["owner/repo"]
        let q = Preferences(defaults: d)
        #expect(q.focusMinutes == 45)
        #expect(q.breakMinutes == 10)
        #expect(q.focusDistractions == ["com.apple.Safari"])
        #expect(q.translateTarget == "ja")
        #expect(q.devRepos == ["owner/repo"])
    }

    @Test func unsupportedTranslateLanguageFallsBack() {
        #expect(Preferences.translateLanguages.contains(Preferences(defaults: makeDefaults()).translateTarget))
        let d = makeDefaults()
        d.set("cs", forKey: "isola.translateTarget")
        #expect(Preferences(defaults: d).translateTarget == "en")
    }

    @Test func invalidLengthsFallBack() {
        let d = makeDefaults()
        d.set(33, forKey: "isola.focusMinutes")
        d.set(7, forKey: "isola.breakMinutes")
        let p = Preferences(defaults: d)
        #expect(p.focusMinutes == 25)
        #expect(p.breakMinutes == 5)
    }
}

@MainActor
struct SwipeGesturesPreferenceTests {
    @Test func swipeGesturesDefaultsOffAndRoundTrips() {
        let defaults = DefaultsBox().make()
        #expect(!Preferences(defaults: defaults).swipeGestures)
        Preferences(defaults: defaults).swipeGestures = true
        #expect(Preferences(defaults: defaults).swipeGestures)
    }
}
