import AppKit
import Testing
import Foundation
@testable import Isola

@MainActor
struct HUDMonitorTests {
    private let box = DefaultsBox()

    private func snap(_ percent: Int, ac: Bool = false, charging: Bool = false, charged: Bool = false) -> BatterySnapshot {
        BatterySnapshot(percent: percent, onAC: ac, charging: charging, charged: charged)
    }

    @Test func firstSnapshotIsSilent() {
        #expect(BatteryMonitor.events(from: nil, to: snap(5)).isEmpty)
    }

    @Test func plugAndUnplug() {
        #expect(BatteryMonitor.events(from: snap(50), to: snap(50, ac: true, charging: true)) == [.pluggedIn])
        #expect(BatteryMonitor.events(from: snap(50, ac: true, charging: true), to: snap(50)) == [.unplugged])
    }

    @Test func fullyCharged() {
        let events = BatteryMonitor.events(from: snap(99, ac: true, charging: true), to: snap(100, ac: true, charged: true))
        #expect(events == [.fullyCharged])
    }

    @Test func thresholdsFireOncePerCrossing() {
        #expect(BatteryMonitor.events(from: snap(21), to: snap(20)) == [.low])
        #expect(BatteryMonitor.events(from: snap(20), to: snap(19)).isEmpty)
        #expect(BatteryMonitor.events(from: snap(11), to: snap(10)) == [.critical])
        #expect(BatteryMonitor.events(from: snap(10), to: snap(9)).isEmpty)
        #expect(BatteryMonitor.events(from: snap(21), to: snap(9)) == [.critical])
    }

    @Test func noThresholdWhileCharging() {
        #expect(BatteryMonitor.events(from: snap(21, ac: true), to: snap(20, ac: true)).isEmpty)
    }

    @Test func batterySymbols() {
        #expect(BatteryMonitor.symbol(for: snap(40, ac: true, charging: true)) == "battery.100.bolt")
        #expect(BatteryMonitor.symbol(for: snap(100)) == "battery.100")
        #expect(BatteryMonitor.symbol(for: snap(50)) == "battery.50")
        #expect(BatteryMonitor.symbol(for: snap(5)) == "battery.0")
    }

    @Test func focusParsing() throws {
        let assertions = Data("""
        {"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.work"}}]}]}
        """.utf8)
        let empty = Data(#"{"data":[{"storeAssertionRecords":[]}]}"#.utf8)
        let configs = Data("""
        {"data":[{"modeConfigurations":{"com.apple.focus.work":{"mode":{"name":"Work","symbolImageName":"briefcase.fill"}}}}]}
        """.utf8)

        #expect(FocusMonitor.activeModeID(assertions: assertions) == "com.apple.focus.work")
        #expect(FocusMonitor.activeModeID(assertions: empty) == nil)
        #expect(FocusMonitor.activeModeID(assertions: Data("junk".utf8)) == nil)
        #expect(FocusMonitor.mode(id: "com.apple.focus.work", configs: configs)
                == FocusMode(id: "com.apple.focus.work", name: "Work", symbol: "briefcase.fill"))
        #expect(FocusMonitor.mode(id: "com.apple.donotdisturb.mode.default", configs: nil).name == "Do Not Disturb")
    }

    @Test func bluetoothSymbols() {
        #expect(BluetoothMonitor.symbol(name: "WH-1000XM5", major: 4, minor: 0) == "headphones")
        #expect(BluetoothMonitor.symbol(name: "Magic Keyboard", major: 5, minor: 0) == "keyboard.fill")
        #expect(BluetoothMonitor.symbol(name: "MX Master", major: 5, minor: 0x20) == "computermouse.fill")
        #expect(BluetoothMonitor.symbol(name: "Magic Trackpad", major: 5, minor: 0) == "rectangle.and.hand.point.up.left.fill")
        #expect(BluetoothMonitor.symbol(name: "Thing", major: 0, minor: 0) == "dot.radiowaves.left.and.right")
    }

    @Test func bluetoothBatteryParts() {
        // Unknown (0) and out-of-range values drop out; the single value only stands in when no bud is known.
        #expect(DeviceBattery(left: 0, right: 40, case: 0, single: 70).headphones == 40)
        #expect(DeviceBattery(left: 0, right: 0, case: 101, single: 70).headphones == 70)
        #expect(DeviceBattery(single: -1).headphones == nil)
        #expect(DeviceBattery(left: 100).left == 100)
    }

    @Test func onlyConnectingHeadphonesGetTheCard() {
        func event(_ model: HeadphoneModel?, symbol: String = "headphones", connected: Bool = true) -> DeviceEvent {
            DeviceEvent(name: "x", connected: connected, symbol: symbol, model: model)
        }
        for model in HeadphoneModel.allCases {
            #expect(BluetoothMonitor.showsCard(event(model), enabled: true))
            #expect(!BluetoothMonitor.showsCard(event(model), enabled: false))
            #expect(!BluetoothMonitor.showsCard(event(model, connected: false), enabled: true))
        }
        #expect(!BluetoothMonitor.showsCard(event(nil), enabled: true))   // speakers, car kits: class 4
        #expect(!BluetoothMonitor.showsCard(event(nil, symbol: "keyboard.fill"), enabled: true))
    }

    @Test func productIDsPickTheExactModel() {
        let apple = 0x004C
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x2024, name: "peta⚡️") == .airpodsPro2USBC)
        #expect(HeadphoneModel.detect(vendor: 0x05AC, product: 0x2024, name: "") == .airpodsPro2USBC)   // USB vendor id
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x2014, name: "") == .airpodsPro2)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x200F, name: "") == .airpods2)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x201B, name: "") == .airpods4ANC)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x201F, name: "") == .airpodsMaxUSBC)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x200B, name: "") == .powerbeatsPro)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x2012, name: "") == .fitPro)
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x2017, name: "") == .studioPro)
        // The ID beats a misleading name; other vendors' IDs mean nothing.
        #expect(HeadphoneModel.detect(vendor: apple, product: 0x200A, name: "AirPods Pro") == .airpodsMax)
        #expect(HeadphoneModel.detect(vendor: 0x04E8, product: 0x2024, name: "Galaxy Buds") == nil)
    }

    @Test func unknownIDsFallBackToNameThenGeneric() {
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Alex's AirPods Max") == .airpodsMax)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Alex's AirPods Pro") == .airpodsPro)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "AirPods") == .airpods)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Beats Studio Buds") == .studioBuds)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Powerbeats Pro") == .powerbeatsPro)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Beats Solo3") == .solo4)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Beats") == .beats)
        #expect(HeadphoneModel.detect(vendor: 0x004C, product: 0x20F0, name: "peta⚡️") == .airpods)   // newer, renamed
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Studio Display Speakers") == nil)
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "WH-1000XM5") == nil)
        #expect(HeadphoneModel.detect(vendor: 0x004C, product: 0x0267, name: "Magic Keyboard") == nil)
    }

    @Test func familiesAndNames() {
        #expect(HeadphoneModel.airpodsPro2USBC.family == .earbudsTip)
        #expect(HeadphoneModel.airpods2.family == .earbudsStem)
        #expect(HeadphoneModel.airpods4.family == .earbudsShortStem)
        #expect(HeadphoneModel.airpodsMax.family == .overEar && !HeadphoneModel.airpodsMax.isEarbuds)
        #expect(HeadphoneModel.studioPro.family == .overEar && HeadphoneModel.studioPro.isBeats)
        #expect(HeadphoneModel.solo4.family == .onEar)
        #expect(HeadphoneModel.powerbeatsPro.family == .earHook)
        #expect(HeadphoneModel.beatsFlex.family == .neckband)
        #expect(HeadphoneModel.studioBuds.family == .budsNoStem)
        #expect(HeadphoneModel.fitPro.family == .wingTip)
        // Every family has at least one model.
        #expect(Set(HeadphoneModel.allCases.map(\.family)) == Set(HeadphoneModel.Family.allCases))
        #expect(DeviceEvent(name: "peta⚡️", connected: true, model: .airpodsPro2USBC).symbol == "airpodspro")
    }

    /// Only a product-ID match names the generation; a guess from the name shows no model subtitle.
    @Test func nameGuessClaimsNoGeneration() {
        #expect(HeadphoneModel.exact(vendor: 0x004C, product: 0x2024) == .airpodsPro2USBC)
        #expect(HeadphoneModel.exact(vendor: nil, product: nil) == nil)
        #expect(HeadphoneModel.exact(vendor: 0x04E8, product: 0x2024) == nil)
        #expect(HeadphoneModel.exact(vendor: 0x004C, product: 0x20F0) == nil)   // unknown ID: only a family guess
        let guessed = HeadphoneModel.detect(vendor: nil, product: nil, name: "Beats Studio3")
        #expect(guessed == .studioPro)   // still drawn as over-ear Studio headphones
    }

    /// Another maker's earbuds stay generic even when named like AirPods.
    @Test func onlyAppleHeadphonesGetAModel() {
        #expect(HeadphoneModel.detect(vendor: 0x04E8, product: 0x1234, name: "AirPods Pro") == nil)
        #expect(HeadphoneModel.detect(vendor: 0x0A12, product: nil, name: "Beats Studio Buds") == nil)
        #expect(HeadphoneModel.detect(vendor: 0, product: nil, name: "AirPods Pro") == nil)   // 0: no Device ID record
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "AirPods Pro") == .airpodsPro)   // key unreadable
        #expect(HeadphoneModel.detect(vendor: 0x004C, product: 0x201A, name: "Beats Pill") == nil)     // a speaker
        #expect(HeadphoneModel.detect(vendor: nil, product: nil, name: "Beats Pill") == nil)
    }

    @Test func oneNumberForThePairIgnoresTheCase() {
        #expect(DeviceBattery(left: 90, right: 85, case: 10).headphones == 85)
        #expect(DeviceBattery(left: 90, case: 10).headphones == 90)   // one bud in
        #expect(DeviceBattery(single: 80).headphones == 80)
        #expect(DeviceBattery(case: 60).headphones == nil)
    }

    /// Beats 360 are headphones (macOS declares them com.apple.accessory.headphones), and Pro 1 never borrows Pro 2's picture.
    @Test func beats360AndPro1() {
        #expect(HeadphoneModel.detect(vendor: 0x004C, product: 0x2038, name: "Beats 360") == .beats)
        #expect(AppleRender.images(for: .airpodsPro) == nil)
    }

    @Test func cardSymbolsExist() {
        for model in HeadphoneModel.allCases {
            #expect(NSImage(systemSymbolName: model.cardSymbol, accessibilityDescription: nil) != nil, "\(model)")
        }
    }


    /// AirPods stay linked, so "connecting" is the sound moving to them.
    @Test func soundMovingToHeadphonesCountsAsConnecting() {
        #expect(AudioDevices.bluetoothAddress(uid: "AA-BB-CC-0D-EE-FF:output") == "aa-bb-cc-0d-ee-ff")
        #expect(AudioDevices.bluetoothAddress(uid: "AA:BB:CC:0D:EE:FF") == "aa-bb-cc-0d-ee-ff")
        #expect(AudioDevices.bluetoothAddress(uid: "BuiltInSpeakerDevice") == nil)
        #expect(AudioDevices.bluetoothAddress(uid: "") == nil)
        let now = Date()
        #expect(BluetoothMonitor.shouldAnnounce(now: now, last: nil))
        #expect(!BluetoothMonitor.shouldAnnounce(now: now, last: now.addingTimeInterval(-2)))   // link, then sound: once
        #expect(BluetoothMonitor.shouldAnnounce(now: now, last: now.addingTimeInterval(-20)))
    }

    @Test func newOutputsLevelIsNotAVolumeChange() {
        #expect(!HUDLevel.showsVolume(sinceOutputChange: 0.2, sinceKey: 60))
        #expect(HUDLevel.showsVolume(sinceOutputChange: 0.2, sinceKey: 0.1))   // the user pressed a key
        #expect(HUDLevel.showsVolume(sinceOutputChange: 30, sinceKey: 60))
    }


    /// The connect animation plays out over ordinary popups, whichever came first; warnings and key presses still win.
    @Test func connectAnimationOutranksOrdinaryPopups() {
        let connect = DeviceEvent(name: "x", connected: true, card: true, model: .airpodsPro2USBC, exactModel: true)
        func showsAnimation(against priority: Int, connectFirst: Bool) -> Bool {
            let m = IslandModel()
            let device = IslandActivity(id: "hud.bluetooth", priority: BluetoothMonitor.priority(of: connect), duration: 4,
                                        kind: .device(connect))
            let other = IslandActivity(id: "other", priority: priority, duration: 3, kind: .hud(symbol: "x", value: 0.5, label: "x"))
            for activity in connectFirst ? [device, other] : [other, device] { m.post(activity) }
            return m.showsDeviceCard
        }
        for first in [true, false] {
            for event in [BatteryEvent.pluggedIn, .unplugged, .fullyCharged] {
                #expect(showsAnimation(against: BatteryMonitor.priority(of: event), connectFirst: first))
            }
            for priority in [30, 35] { #expect(showsAnimation(against: priority, connectFirst: first)) }   // Claude and Focus; notifications
            for event in [BatteryEvent.low, .critical] {
                #expect(!showsAnimation(against: BatteryMonitor.priority(of: event), connectFirst: first))
            }
            for priority in [40, 50] { #expect(!showsAnimation(against: priority, connectFirst: first)) }   // Caps Lock; volume
        }
        // Disconnecting, and devices without the animation, stay ordinary popups.
        #expect(BluetoothMonitor.priority(of: DeviceEvent(name: "x", connected: false, model: .airpodsPro2)) == 30)
        #expect(BluetoothMonitor.priority(of: DeviceEvent(name: "x", connected: true)) == 30)
    }

    /// Focus symbols private to macOS draw nothing in an app.
    @Test func privateFocusSymbolsFallBack() {
        func mode(_ symbol: String) -> FocusMode {
            FocusMonitor.mode(id: "x", configs: Data(#"{"data":[{"modeConfigurations":{"x":{"mode":{"name":"X","symbolImageName":"\#(symbol)"}}}}]}"#.utf8))
        }
        #expect(mode("no.such.symbol").symbol == nil)
        #expect(mode("moon.fill").symbol == "moon.fill")
    }

    @Test func modifiedKeysStayWithMacOS() {
        #expect(HUDLevel.belongsToSystem(.maskAlternate) && HUDLevel.belongsToSystem(.maskControl))
        #expect(!HUDLevel.belongsToSystem([.maskAlternate, .maskShift]) && !HUDLevel.belongsToSystem([]) && !HUDLevel.belongsToSystem(.maskShift))
    }

    @Test func pluggedInWithoutChargingShowsAPlug() {
        #expect(BatteryMonitor.symbol(for: snap(80, ac: true)) == "powerplug.fill")
        #expect(NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: nil) != nil)
    }

    /// A mouse disconnecting leaves the headphones' animation alone.
    @Test func devicesHaveTheirOwnPopups() {
        let m = IslandModel(), bluetooth = BluetoothMonitor(model: m, preferences: Preferences(defaults: box.make()))
        bluetooth.post(DeviceEvent(name: "Pods", connected: true, model: .airpodsPro2USBC, exactModel: true))
        bluetooth.post(DeviceEvent(name: "Mouse", connected: false))
        #expect(m.showsDeviceCard && m.activities.count == 2)
    }

    /// Fullscreen windows start below the notch, so the space decides, not the window's frame.
    @Test func fullscreenSpaces() {
        func spaces(_ id: String, _ type: Int) -> [[String: Any]] { [["Display Identifier": id, "Current Space": ["type": type]]] }
        #expect(FullscreenSpace.isFullscreen(spaces("A", 4), displayID: "A"))
        #expect(!FullscreenSpace.isFullscreen(spaces("A", 0), displayID: "A"))
        #expect(!FullscreenSpace.isFullscreen(spaces("B", 4), displayID: "A"))   // another display
        #expect(FullscreenSpace.isFullscreen(spaces("Main", 4), displayID: "A"))
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        #expect(NotchWindowController.covers(CGRect(x: 0, y: 33, width: 735, height: 923), screen))    // split view
        #expect(!NotchWindowController.covers(CGRect(x: 0, y: 33, width: 1470, height: 32), screen))   // its toolbar strip
    }

    @Test func updatingAPopupDoesNotAnnounceIt() {
        let m = IslandModel()
        var a = IslandActivity(id: "p", priority: 5, duration: nil, kind: .message(symbol: "mic.fill", title: "Mic", subtitle: nil))
        m.post(a)
        a.mark = .check
        m.update(a)
        #expect(m.postSerial == 1 && m.current?.mark == .check)
    }
}
