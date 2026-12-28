import Testing
import AppKit
@testable import Isola

@MainActor
final class SettingsTests {
    private let box = DefaultsBox()

    @Test func everyFeatureIsOnExactlyOnePage() {
        let listed = SettingsPage.allCases.flatMap(\.features)
        #expect(listed.count == Feature.allCases.count)
        #expect(Set(listed) == Set(Feature.allCases))
    }

    @Test func unknownPageFallsBackToGeneral() {
        #expect(SettingsPage(rawValue: "features") == nil)
        #expect(SettingsPage(rawValue: "menubar") == .menubar)
    }

    /// Every panel widget is on exactly one tab, so none can get lost.
    @Test func everyPanelWidgetHasOneTab() {
        let listed = PanelTab.allCases.flatMap(\.features)
        #expect(listed.count == Set(listed).count)
        #expect(Set(listed) == Set(Feature.allCases.filter { $0.hasWidget && !$0.livesInIsland }))
    }

    @Test func tabsFollowTheirFirstWidgetAndHideWhenEmpty() {
        let p = Preferences(defaults: box.make())
        p.enabledFeatures = [.media, .calendar, .clipboard, .reminders, .macCare]
        p.widgetOrder = [.media, .reminders, .clipboard, .calendar, .macCare]
        #expect(p.panelTabs == [.today, .clipboard, .system])
        #expect(p.panelFeatures(of: .today) == [.calendar, .reminders])
        // Alone on its tab, a widget keeps its own name and icon; together they get the tab's.
        #expect(PanelTab.system.title([.macCare]) == "Mac Care" && PanelTab.system.title([.menuBarStats, .macCare]) == "System")
        #expect(PanelTab.tools.symbol([.keepAwake]) == Feature.keepAwake.symbol && PanelTab.system.symbol([.menuBarStats, .macCare]) == "cpu")
        p.enabledFeatures = [.media, .clipboard]
        #expect(p.panelTabs == [.clipboard])
        #expect(PanelTab(containing: .translate) == .assistant && PanelTab(containing: .media) == nil)
    }

    @Test func movingPanelTabsKeepsIslandAndDisabledSlots() {
        let p = Preferences(defaults: box.make())
        p.enabledFeatures = [.media, .shelf, .calendar, .reminders, .keepAwake, .clipboard]
        p.widgetOrder = [.media, .calendar, .translate, .shelf, .keepAwake, .reminders, .clipboard]
        #expect(p.panelTabs == [.today, .tools, .clipboard])
        p.movePanelTabs(from: [2], to: 0)   // clipboard to the front
        #expect(p.panelTabs == [.clipboard, .today, .tools])
        #expect(p.widgetOrder == [.media, .clipboard, .translate, .shelf, .calendar, .reminders, .keepAwake])
    }

    @Test func islandLayoutPutsTheMusicLeftUnlessChanged() {
        let p = Preferences(defaults: box.make())
        p.enabledFeatures = [.media, .shelf]
        #expect(p.islandWidgets == [.media, .shelf])
        p.shelfOnLeft = true
        #expect(p.islandWidgets == [.shelf, .media])
        p.enabledFeatures = [.shelf]
        #expect(p.islandWidgets == [.shelf])
    }

    @Test func anIslandCardDroppedOnTheOtherSwapsThemForGood() {
        let d = box.make()
        let p = Preferences(defaults: d)
        p.enabledFeatures = [.media, .shelf, .calendar]
        #expect(p.dropIslandCard(["media"], onto: .shelf))
        #expect(p.islandWidgets == [.shelf, .media])
        #expect(Preferences(defaults: d).islandWidgets == [.shelf, .media])   // still so after a relaunch
        #expect(p.dropIslandCard(["media"], onto: .shelf))
        #expect(p.islandWidgets == [.media, .shelf])
        // On itself, stray text, a widget that isn't in the island: nothing moves.
        for stray in [["shelf"], ["hello"], ["calendar"], []] { #expect(!p.dropIslandCard(stray, onto: .shelf)) }
        #expect(p.islandWidgets == [.media, .shelf])
    }

    @Test func aTabDroppedOnAnotherTakesItsPlace() {
        func fresh() -> Preferences {
            let p = Preferences(defaults: box.make())
            p.enabledFeatures = [.calendar, .liveInfo, .clipboard, .keepAwake, .macCare]
            return p
        }
        let start = fresh().panelTabs
        #expect(start.count == 5)
        // Every tab can go to every place, first and last included.
        for dragged in start { for target in start {
            let p = fresh()
            var expected = start
            expected.remove(at: expected.firstIndex(of: dragged)!)
            expected.insert(dragged, at: start.firstIndex(of: target)!)
            p.movePanelTab(dragged, onto: target)
            #expect(p.panelTabs == expected, "\(dragged) onto \(target)")
        } }
    }

    @Test func tabSymbolsExist() {
        for tab in PanelTab.allCases {
            #expect(NSImage(systemSymbolName: tab.symbol(tab.features), accessibilityDescription: nil) != nil, "\(tab)")
        }
    }

    @Test func usageTabIsAPanelWidget() {
        let d = box.make()
        d.set(["media", "calendar"], forKey: "isola.widgetOrder")   // stored before the Usage tab existed
        let p = Preferences(defaults: d)
        #expect(p.widgetOrder.contains(.menuBarStats))
        p.enabledFeatures = [.media, .calendar, .menuBarStats]
        #expect(p.panelWidgets == [.calendar, .menuBarStats])
        p.setEnabled(.menuBarStats, false)
        #expect(p.panelWidgets == [.calendar])
    }
}

@Test func updateVersionsCompareAsNumbers() {
    #expect(Updates.isNewer("v0.2.0", than: "0.1.0"))
    #expect(Updates.isNewer("0.10.0", than: "0.9.1"))
    #expect(Updates.isNewer("1.0", than: "0.9.9"))
    #expect(!Updates.isNewer("v0.1.0", than: "0.1.0"))
    #expect(!Updates.isNewer("0.1", than: "0.1.0"))
    #expect(!Updates.isNewer("0.0.9", than: "0.1.0"))
}

@Test func sparkleOnlyInstallsSignedUpdatesAndNeverChecksOnItsOwn() {
    let info = Bundle.main.infoDictionary ?? [:]
    #expect((info["SUPublicEDKey"] as? String)?.count == 44)
    #expect(info["SUEnableAutomaticChecks"] as? Bool == false)
    #expect((info["SUFeedURL"] as? String)?.hasPrefix("https://") == true)
    #expect(Bundle.main.url(forResource: "Sparkle-LICENSE", withExtension: "txt") != nil)
}
