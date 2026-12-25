import CoreGraphics

/// The layouts offered when a window is dragged into the notch. Cells are fractions of the screen, origin top-left.
nonisolated enum SnapLayout: Int, CaseIterable {
    case halves, twoThirds, thirds, quarters, full

    var cells: [CGRect] {
        func columns(_ edges: [CGFloat]) -> [CGRect] {
            zip(edges, edges.dropFirst()).map { CGRect(x: $0, y: 0, width: $1 - $0, height: 1) }
        }
        return switch self {
        case .halves: columns([0, 0.5, 1])
        case .twoThirds: columns([0, 2 / 3, 1])
        case .thirds: columns([0, 1 / 3, 2 / 3, 1])
        case .quarters: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                         CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        case .full: columns([0, 1])
        }
    }
}

nonisolated struct SnapSpot: Equatable {
    let layout: SnapLayout
    let cell: Int

    /// The part of `area` (origin top-left) this spot covers. Edges are rounded, so neighbours share them exactly.
    func frame(in area: CGRect) -> CGRect {
        let c = layout.cells[cell]
        let left = (area.minX + c.minX * area.width).rounded(), right = (area.minX + c.maxX * area.width).rounded()
        let top = (area.minY + c.minY * area.height).rounded(), bottom = (area.minY + c.maxY * area.height).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// Another open window that can fill an empty spot.
nonisolated struct SnapWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let title: String
}

nonisolated enum SnapPhase: Equatable {
    /// A window is being dragged over the island; the spot under the pointer, if any.
    case picking(SnapSpot?)
    /// A window was snapped; these can fill the rest.
    case offering(SnapLayout, filled: [Int], windows: [SnapWindow])

    /// Nil when nothing is left to fill or to fill it with.
    static func offer(_ layout: SnapLayout, filled: [Int], windows: [SnapWindow]) -> SnapPhase? {
        nextCell(layout, filled: filled) == nil || windows.isEmpty ? nil : .offering(layout, filled: filled, windows: windows)
    }

    static func nextCell(_ layout: SnapLayout, filled: [Int]) -> Int? {
        layout.cells.indices.first { !filled.contains($0) }
    }
}

/// Where the layouts are drawn in the island's content area (origin top-left). The view draws from it, and the window
/// controller finds the spot under the pointer with it: another app owns the drag, so SwiftUI sees no hover.
nonisolated enum SnapPicker {
    static let size = CGSize(width: 352, height: 96)   // IslandModel.contentWidth x IslandLayout.cardHeight (tested)
    static let gap: CGFloat = 8
    static let tile = CGSize(width: 64, height: 44)

    static func origin(of layout: SnapLayout) -> CGPoint {
        CGPoint(x: CGFloat(layout.rawValue) * (tile.width + gap), y: (size.height - tile.height) / 2)
    }

    /// A layout is a target over the full height and half the gap beside it, so there are no dead spots between.
    static func spot(at point: CGPoint) -> SnapSpot? {
        guard CGRect(origin: .zero, size: size).contains(point),
              let layout = SnapLayout(rawValue: Int((point.x + gap / 2) / (tile.width + gap))) else { return nil }
        let start = origin(of: layout)
        func fraction(_ value: CGFloat, _ length: CGFloat) -> CGFloat { min(max(value / length, 0), 0.999) }
        let p = CGPoint(x: fraction(point.x - start.x, tile.width), y: fraction(point.y - start.y, tile.height))
        return layout.cells.firstIndex { $0.contains(p) }.map { SnapSpot(layout: layout, cell: $0) }
    }
}
