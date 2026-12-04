import AppKit

/// The exact AirPods or Beats model, read from the Bluetooth product ID (vendor Apple), else guessed from the name.
///
/// Product IDs (Apple Bluetooth vendor 0x004C), cross-checked in:
/// - AppleDB device identifiers "Device1,<decimal product ID>": https://appledb.dev/device-selection/AirPods.html,
///   .../Beats-Earbuds.html, .../Beats-Headphones.html
/// - AirPodsDesktop, Source/Core/AppleCP.cpp (GetModel): https://github.com/SpriteOvO/AirPodsDesktop
/// - AppleJuice-ESP32 proximity-pairing payloads (model bytes, little endian): https://github.com/ronaldstoner/AppleJuice-ESP32
/// - myhomeiot esphome-components, examples/ble_gateway/airpods.yaml: https://github.com/myhomeiot/esphome-components
/// This Mac's own AirPods Pro 2 (USB-C) report 0x2024 in System Information.
enum HeadphoneModel: String, CaseIterable {
    case airpods1, airpods2, airpods3, airpods4, airpods4ANC, airpods5
    case airpodsPro, airpodsPro2, airpodsPro2USBC, airpodsPro3
    case airpodsMax, airpodsMaxUSBC, airpodsMax2
    case powerbeats3, powerbeats4, powerbeatsPro, powerbeatsPro2, powerbeatsFit
    case beatsX, beatsFlex, studioBuds, studioBudsPlus, soloBuds, fitPro
    case solo3, soloPro, solo4, studio3, studioPro
    /// Name says AirPods or Beats but the exact model is unknown.
    case airpods, beats

    enum Family: CaseIterable {
        case earbudsStem, earbudsShortStem, earbudsTip, overEar, onEar, earHook, neckband, budsNoStem, wingTip
    }

    static let byProductID: [Int: HeadphoneModel] = [
        0x2002: .airpods1, 0x200F: .airpods2, 0x2013: .airpods3, 0x2019: .airpods4, 0x201B: .airpods4ANC,
        0x2030: .airpods5, 0x2036: .airpods5,
        0x200E: .airpodsPro, 0x2014: .airpodsPro2, 0x2024: .airpodsPro2USBC, 0x2027: .airpodsPro3,
        0x200A: .airpodsMax, 0x201F: .airpodsMaxUSBC, 0x202D: .airpodsMax2,
        0x2003: .powerbeats3, 0x200D: .powerbeats4, 0x200B: .powerbeatsPro, 0x201D: .powerbeatsPro2, 0x202F: .powerbeatsFit,
        0x2005: .beatsX, 0x2010: .beatsFlex, 0x2011: .studioBuds, 0x2016: .studioBudsPlus, 0x2026: .soloBuds,
        0x2012: .fitPro,
        0x2006: .solo3, 0x200C: .soloPro, 0x2025: .solo4, 0x2009: .studio3, 0x2017: .studioPro,
    ]

    /// Most specific first: "airpods pro" must win over "airpods".
    private static let byName: [(String, HeadphoneModel)] = [
        ("airpods max", .airpodsMax), ("airpods pro", .airpodsPro), ("airpods", .airpods),
        ("powerbeats pro", .powerbeatsPro), ("powerbeats fit", .powerbeatsFit), ("powerbeats", .powerbeats4),
        ("studio buds", .studioBuds), ("solo buds", .soloBuds), ("fit pro", .fitPro), ("beats flex", .beatsFlex),
        ("beatsx", .beatsX), ("solo", .solo4), ("studio", .studioPro), ("beats", .beats),
    ]

    /// Apple audio product IDs that are speakers: Beats Pill (0x201A).
    static let notHeadphones: Set<Int> = [0x201A]

    /// Apple and Beats audio products live in 0x2000...0x20FF; vendor is the Bluetooth SIG id (0x004C) or the USB one (0x05AC).
    static func detect(vendor: Int?, product: Int?, name: String) -> HeadphoneModel? {
        if let model = exact(vendor: vendor, product: product) { return model }
        let apple = vendor == 0x004C || vendor == 0x05AC
        // Another maker's earbuds stay generic, whatever they're called. Real Apple audio always reports its vendor,
        // so 0 (no Device ID record) counts as another maker; only nil (this macOS can't read the key) falls back to the name.
        if vendor != nil, !apple { return nil }
        // The Beats Pill speaker is Apple audio but not headphones.
        if let product, notHeadphones.contains(product) { return nil }
        if name.lowercased().contains("beats pill") { return nil }
        let n = name.lowercased()
        // Keywords like "solo" or "studio" only count in a name that says AirPods or Beats.
        if n.contains("airpods") || n.contains("beats"), let hit = byName.first(where: { n.contains($0.0) }) { return hit.1 }
        // A renamed device ("peta⚡️") with an unknown, newer Apple audio product ID.
        if apple, let product, (0x2000...0x20FF).contains(product) { return .airpods }
        return nil
    }

    /// The model only when the product ID names it; a guess from the name can't tell generations apart.
    static func exact(vendor: Int?, product: Int?) -> HeadphoneModel? {
        guard vendor == 0x004C || vendor == 0x05AC, let product else { return nil }
        return byProductID[product]
    }

    var isBeats: Bool { !rawValue.hasPrefix("airpods") }

    var family: Family {
        switch self {
        case .airpods1, .airpods2: .earbudsStem
        case .airpods3, .airpods4, .airpods4ANC, .airpods5, .airpods: .earbudsShortStem
        case .airpodsPro, .airpodsPro2, .airpodsPro2USBC, .airpodsPro3: .earbudsTip
        case .airpodsMax, .airpodsMaxUSBC, .airpodsMax2, .studio3, .studioPro, .beats: .overEar
        case .solo3, .soloPro, .solo4: .onEar
        case .powerbeats3, .powerbeats4, .powerbeatsPro, .powerbeatsPro2: .earHook
        case .beatsX, .beatsFlex: .neckband
        case .studioBuds, .studioBudsPlus, .soloBuds: .budsNoStem
        case .fitPro, .powerbeatsFit: .wingTip
        }
    }

    var isEarbuds: Bool { ![.overEar, .onEar].contains(family) }

    var displayName: String {
        switch self {
        case .airpods1: "AirPods (1st gen)"
        case .airpods2: "AirPods (2nd gen)"
        case .airpods3: "AirPods (3rd gen)"
        case .airpods4: "AirPods 4"
        case .airpods4ANC: "AirPods 4 (ANC)"
        case .airpods5: "AirPods 5"
        case .airpodsPro: "AirPods Pro"
        case .airpodsPro2, .airpodsPro2USBC: "AirPods Pro 2"
        case .airpodsPro3: "AirPods Pro 3"
        case .airpodsMax, .airpodsMaxUSBC: "AirPods Max"
        case .airpodsMax2: "AirPods Max 2"
        case .powerbeats3: "Powerbeats3"
        case .powerbeats4: "Powerbeats"
        case .powerbeatsPro: "Powerbeats Pro"
        case .powerbeatsPro2: "Powerbeats Pro 2"
        case .powerbeatsFit: "Powerbeats Fit"
        case .beatsX: "BeatsX"
        case .beatsFlex: "Beats Flex"
        case .studioBuds: "Beats Studio Buds"
        case .studioBudsPlus: "Beats Studio Buds +"
        case .soloBuds: "Beats Solo Buds"
        case .fitPro: "Beats Fit Pro"
        case .solo3: "Beats Solo3"
        case .soloPro: "Beats Solo Pro"
        case .solo4: "Beats Solo 4"
        case .studio3: "Beats Studio3"
        case .studioPro: "Beats Studio Pro"
        case .airpods: "AirPods"
        case .beats: "Beats"
        }
    }

    /// Peek symbol; only names available on macOS 15.
    var symbol: String {
        switch family {
        case .earbudsStem: "airpods"
        case .earbudsShortStem: "airpods.gen3"
        case .earbudsTip: "airpodspro"
        case .overEar: isBeats ? "beats.headphones" : "airpodsmax"
        case .onEar: "beats.headphones"
        case .earHook: self == .powerbeats3 || self == .powerbeats4 ? "beats.powerbeats" : "beats.powerbeatspro"
        case .neckband: "beats.earphones"
        case .budsNoStem: "beats.studiobuds"
        case .wingTip: "beats.fitpro"
        }
    }

    /// The card's symbol for an exact model: the generation's own glyph where this macOS has one (newer releases
    /// add them; the same names CoreTypes uses), else the family `symbol`.
    var cardSymbol: String {
        let specific: String? = switch self {
        case .airpods4, .airpods4ANC, .airpods5: "airpods.gen4"
        case .airpodsPro: "airpods.pro.gen1"
        case .airpodsPro3: "airpods.pro.gen3"
        case .powerbeats3: "beats.powerbeats3"
        case .studioBudsPlus: "beats.studiobuds.plus"
        case .soloBuds: "beats.solobuds"
        default: nil
        }
        return specific.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? symbol
    }

    /// Short key for the --test-device hook.
    static let testKeys: [String: HeadphoneModel] = [
        "airpods1": .airpods1, "airpods2": .airpods2, "airpods3": .airpods3, "airpods4": .airpods4,
        "airpods4anc": .airpods4ANC, "pro": .airpodsPro, "pro2": .airpodsPro2, "airpods": .airpodsPro2USBC,
        "pro2usbc": .airpodsPro2USBC, "pro3": .airpodsPro3, "max": .airpodsMax, "max2": .airpodsMax2,
        "powerbeatspro": .powerbeatsPro, "powerbeats": .powerbeats4, "studiobuds": .studioBuds, "solobuds": .soloBuds,
        "fitpro": .fitPro, "solo": .solo4, "studio": .studioPro, "flex": .beatsFlex,
    ]
}
