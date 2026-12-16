import AppKit
import Testing
import Foundation
@testable import Isola

@MainActor
struct IslandModelTests {
    private func hud(_ id: String, priority: Int = 0, label: String = "x", duration: TimeInterval? = nil) -> IslandActivity {
        IslandActivity(id: id, priority: priority, duration: duration,
                       kind: .hud(symbol: "speaker.fill", value: 0.5, label: label))
    }

    @Test func postMovesCompactToPeek() {
        let m = IslandModel()
        #expect(m.state == .compact)
        m.post(hud("a"))
        #expect(m.state == .peek)
    }

    @Test func pretendNotchHidesOnlyWhenIdle() {
        let m = IslandModel()
        #expect(!m.idleHidden)                    // a real notch always shows
        m.hasNotch = false
        #expect(m.idleHidden)
        m.post(hud("a"))
        #expect(!m.idleHidden)                    // an alert shows it
        m.dismiss(id: "a")
        #expect(m.idleHidden)
        m.isFileDragActive = true
        #expect(!m.idleHidden)                    // a file dragged near shows the drop zone
    }

    @Test func higherPriorityIsCurrent() {
        let m = IslandModel()
        m.post(hud("low", priority: 1))
        m.post(hud("high", priority: 5))
        m.post(hud("low2", priority: 1))
        #expect(m.current?.id == "high")
        #expect(m.activities.map(\.id) == ["high", "low2", "low"])
    }

    @Test func sameIdReplaces() {
        let m = IslandModel()
        m.post(hud("a", label: "old"))
        m.post(hud("a", label: "new"))
        #expect(m.activities.count == 1)
        #expect(m.current?.kind == .hud(symbol: "speaker.fill", value: 0.5, label: "new"))
    }

    @Test func dismissLastReturnsToCompact() {
        let m = IslandModel()
        m.post(hud("a"))
        m.post(hud("b"))
        m.dismiss(id: "a")
        #expect(m.state == .peek)
        m.dismiss(id: "b")
        #expect(m.state == .compact)
    }

    @Test func expandCollapse() {
        let m = IslandModel()
        m.expand()
        m.collapse()
        #expect(m.state == .compact)
        m.post(hud("a"))
        m.expand()
        #expect(m.state == .expanded)
        m.collapse()
        #expect(m.state == .peek)
    }

    @Test func sizePerState() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        #expect(m.size == CGSize(width: 200, height: 30))
        m.post(hud("a"))
        #expect(m.size == CGSize(width: 200 + 2 * IslandModel.peekWing, height: 30))
        m.expand()
        #expect(m.size == CGSize(width: 388, height: 140))   // notch: 352 content + 2 × (6 ear + 12 pad); 30+2+96+12
        m.notchSize = CGSize(width: 600, height: 30)
        #expect(m.size.width == 600 + 2 * IslandModel.peekWing)
        #expect(m.size.height == 140)
    }

    /// The cards must sit the same distance from the visible black edge on the sides as at the bottom.
    @Test func sideGapMatchesBottomGapForEveryStyle() {
        for style in IslandStyle.allCases {
            let ear = IslandModel.shapeParams(style: style, state: .expanded, notchHeight: 32).ear
            #expect(IslandModel.sideInset(style: style, notchHeight: 32) - ear == IslandModel.contentPadding)
        }
    }

    @Test func sizePerStyle() {
        let n = CGSize(width: 200, height: 30)
        let w = IslandModel.peekWing
        func size(_ s: IslandStyle, _ st: IslandState) -> CGSize {
            IslandModel.size(style: s, state: st, notchSize: n, wing: w)
        }
        #expect(size(.notch, .compact) == n)
        #expect(size(.floating, .compact) == n)
        #expect(size(.pill, .compact) == CGSize(width: 230, height: 30))
        #expect(size(.pill, .peek) == CGSize(width: 200 + 2 * w + 30, height: 30))
        #expect(size(.pill, .expanded) == CGSize(width: 376, height: 140))
        #expect(size(.floating, .expanded) == CGSize(width: 376, height: 30 + 6 + 132))
        #expect(size(.notch, .expanded) == CGSize(width: 388, height: 140))
        #expect(IslandModel.maxExpandedWidth(notchHeight: 30) == 388)
        #expect(IslandModel.maxExpandedHeight(notchHeight: 30) == 168)
        #expect(IslandModel.maxExpandedHeight(notchHeight: 10) == 148)
    }

    @Test func shapeParamsPerStyle() {
        func p(_ s: IslandStyle, _ st: IslandState) -> [CGFloat] {
            let r = IslandModel.shapeParams(style: s, state: st, notchHeight: 32)
            return [r.ear, r.top, r.bottom, r.inset]
        }
        #expect(p(.notch, .compact) == [6, 0, 10, 0])
        #expect(p(.notch, .peek) == [6, 0, 12, 0])
        #expect(p(.notch, .expanded) == [6, 0, 22, 0])
        #expect(p(.pill, .compact) == [0, 16, 16, 0])
        #expect(p(.pill, .peek) == [0, 16, 16, 0])
        #expect(p(.pill, .expanded) == [0, 30, 30, 0])
        #expect(p(.floating, .peek) == p(.notch, .peek))
        #expect(p(.floating, .expanded) == [0, 26, 26, 38])
    }

    @Test func hoverAndStyleDefaults() {
        let m = IslandModel()
        #expect(!m.isHovering)
        #expect(m.style == .notch)
    }

    @Test func popupsWithPicturesAreNarrow() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        m.post(IslandActivity(id: "m", priority: 60, duration: nil,
                              kind: .message(symbol: "moon.fill", title: "A very long Focus name", subtitle: "On"), mark: .toggle(true)))
        #expect(m.size.width == 200 + 2 * IslandModel.pictureWing)   // however long the text is
        m.dismiss(id: "m")
        m.post(hud("a"))
        #expect(m.size.width == 200 + 2 * IslandModel.peekWing)
    }

    private func device(connected: Bool = true, battery: DeviceBattery = DeviceBattery(), card: Bool = false) -> IslandActivity {
        IslandActivity(id: "hud.bluetooth", priority: 30, duration: nil,
                       kind: .device(DeviceEvent(name: "AirPods Pro", connected: connected, battery: battery,
                                                 symbol: "airpodspro", card: card)))
    }

    @Test func everyDevicePopupIsTheSameWidth() {
        for d in [device(connected: false), device(), device(battery: DeviceBattery(left: 90, right: 80, case: 50))] {
            #expect(IslandModel.wing(for: d) == IslandModel.pictureWing)
        }
    }

    @Test func marksUseSymbolsThatExist() {
        let names = ["clock.fill", "bell.fill", "umbrella.fill", "arrow.up", "arrow.down", "play.fill", "flag.checkered",
                     "plus.circle.fill", "arrow.down.circle.fill", "questionmark.circle.fill", "ellipsis.bubble.fill", "mic.fill",
                     "circle.fill", "paperplane.fill", "hammer.fill", "sparkle"]
        let marks: [PopupMark] = [.check, .cross, .alert] + names.map { .symbol($0) }
        for mark in marks {
            #expect(NSImage(systemSymbolName: mark.symbolName ?? "", accessibilityDescription: nil) != nil, "\(mark)")
        }
    }

    @Test func deviceCardTakesOverThePeekUntilExpanded() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        m.post(device(card: true))
        #expect(m.state == .peek && m.showsDeviceCard)
        #expect(m.size == CGSize(width: m.notchSize.width + 2 * IslandModel.deviceCardSide, height: m.notchSize.height))
        #expect(m.shapeParams == IslandModel.shapeParams(style: .notch, state: .peek, notchHeight: 30))
        // Opening the island ends the card for good; collapsing shows the plain peek.
        m.expand()
        #expect(!m.showsDeviceCard)
        m.collapse()
        #expect(m.state == .peek && !m.showsDeviceCard)
        #expect(m.size.width == 200 + 2 * IslandModel.wing(for: m.current))
        m.dismiss(id: "hud.bluetooth")
        #expect(m.state == .compact)
    }

    @Test func deviceCardPostedWhileOpenNeverSpringsOpenLater() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        m.expand()
        m.post(device(card: true))
        m.collapse()
        #expect(m.state == .peek && !m.showsDeviceCard)
    }

    @Test func outrankedDeviceCardResurfacesAsThePeek() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        m.post(device(card: true))
        m.post(hud("volume", priority: 50))
        m.dismiss(id: "volume")
        #expect(m.current?.id == "hud.bluetooth" && !m.showsDeviceCard)
        // A lower-priority post doesn't end it.
        m.post(device(card: true))
        m.post(IslandActivity(id: "np", priority: 10, duration: nil, kind: .nowPlaying))
        #expect(m.showsDeviceCard)
    }

    @Test func connectingDeviceStaysNotchHeightInEveryStyle() {
        for style in IslandStyle.allCases {
            for notch in [CGSize(width: 185, height: 32), CGSize(width: 200, height: 38)] {
                let size = IslandModel.size(style: style, state: .peek, notchSize: notch, wing: IslandModel.deviceCardSide)
                #expect(size.height == notch.height)
                #expect(size.width <= IslandModel.maxExpandedWidth(notchHeight: notch.height))
                #expect((size.width - notch.width) / 2 >= IslandModel.deviceCardSide)   // clear of the camera
            }
        }
    }

    @Test func nowPlayingGetsNarrowerWings() {
        let m = IslandModel()
        m.notchSize = CGSize(width: 200, height: 30)
        m.post(IslandActivity(id: "np", priority: 10, duration: nil, kind: .nowPlaying))
        #expect(m.size.width == 200 + 2 * IslandModel.mediaWing)
        #expect(IslandModel.mediaWing < IslandModel.peekWing)
    }

    @Test func showRoutesExtrasToMenuBarPanel() {
        let m = IslandModel()
        var opened: [Feature] = []
        m.openExtra = { opened.append($0) }
        m.show(.translate)
        #expect(opened == [.translate])
        #expect(m.state == .compact)
        m.show(.shelf)
        #expect(opened == [.translate])
        #expect(m.state == .expanded)
        #expect(m.spotlight == .shelf)
    }

    @Test func tintDefaultsToWhiteAndFileDragIsIndependent() {
        let m = IslandModel()
        m.isFileDragActive = true
        m.post(hud("a"))
        #expect(m.current?.tint == .white)
        #expect(m.isFileDragActive)
        m.dismiss(id: "a")
        #expect(m.isFileDragActive)
        #expect(IslandModel.contentWidth == 352)
    }

    @Test func durationExpires() async throws {
        let m = IslandModel()
        m.post(hud("a", duration: 0.05))
        #expect(m.activities.count == 1)
        try await Task.sleep(for: .seconds(0.3))
        #expect(m.activities.isEmpty)
        #expect(m.state == .compact)
    }

    @Test func repostRestartsTimer() async throws {
        let m = IslandModel()
        m.post(hud("a", duration: 0.2))
        try await Task.sleep(for: .seconds(0.1))
        m.post(hud("a", duration: 0.6))   // old 0.2s timer must not remove it
        try await Task.sleep(for: .seconds(0.25))
        #expect(m.activities.count == 1)
        try await Task.sleep(for: .seconds(0.6))
        #expect(m.activities.isEmpty)
    }
}

@MainActor
struct PreferencesTests {
    private let box = DefaultsBox()
    private func suite() -> UserDefaults { box.make() }

    @Test func defaults() {
        let p = Preferences(defaults: suite())
        #expect(p.openOnHover && p.openOnClick)
        #expect(p.hoverDelay == 0.15)
        #expect(p.theme == .black)
        #expect(p.fullscreenBehavior == .hide)
        #expect(p.fullscreenAllowedBundleIDs.isEmpty)
        #expect(p.enabledFeatures == Set(Feature.allCases.filter(\.enabledByDefault)))
        #expect(p.widgetOrder == Feature.allCases.filter(\.hasWidget))
        #expect(p.isEnabled(.media))
        #expect(!p.isEnabled(.ai))
    }

    @Test func setEnabledPersists() {
        let d = suite()
        let p = Preferences(defaults: d)
        p.setEnabled(.cameraMirror, true)
        p.setEnabled(.media, false)
        let q = Preferences(defaults: d)
        #expect(q.enabledFeatures.contains(.cameraMirror))
        #expect(!q.enabledFeatures.contains(.media))
    }

    @Test func widgetOrderRoundTrips() {
        let d = suite()
        let p = Preferences(defaults: d)
        let reversed = Array(p.widgetOrder.reversed())
        p.widgetOrder = reversed
        #expect(Preferences(defaults: d).widgetOrder == reversed)
    }
}

@MainActor
struct IslandPostSerialTests {
    @Test func everyPostBumpsTheSerialEvenForTheSameID() {
        let m = IslandModel()
        let a = IslandActivity(id: "x", priority: 1, duration: nil, kind: .message(symbol: "s", title: "A", subtitle: nil))
        m.post(a)
        m.post(a)
        #expect(m.postSerial == 2)
        #expect(m.lastPosted == a)
    }
}

struct NotchGeometryTests {
    @Test func pretendNotchSitsCentredUnderTheMenuBar() {
        let g = NotchGeometry.pretend(screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                      visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415))
        #expect(g.notchRect == CGRect(x: 1187.5, y: 1415, width: 185, height: 25))
        #expect(g.isPretend)
    }

    @Test func hiddenMenuBarFallsBackTo24() {
        let frame = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let g = NotchGeometry.pretend(screenFrame: frame, visibleFrame: frame)
        #expect(g.notchRect.height == 24)
        #expect(g.notchRect.midX == -960)
    }
}
