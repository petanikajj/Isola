import CoreGraphics
import Testing
@testable import Isola

@MainActor
struct WindowSnapTests {
    @Test func cellsCoverTheScreenWithoutOverlap() {
        let area = CGRect(x: 0, y: 37, width: 1511, height: 907)   // odd, so halves and thirds must round
        for layout in SnapLayout.allCases {
            let frames = layout.cells.indices.map { SnapSpot(layout: layout, cell: $0).frame(in: area) }
            #expect(frames.reduce(0) { $0 + $1.width * $1.height } == area.width * area.height, "\(layout)")
            #expect(frames.reduce(CGRect.null) { $0.union($1) } == area, "\(layout)")
            for i in frames.indices { for j in frames.indices where i < j {
                let common = frames[i].intersection(frames[j])
                #expect(common.isNull || common.width * common.height == 0, "\(layout) \(i) \(j)")
            } }
        }
    }

    @Test func everyCellIsFoundWhereItIsDrawn() {
        #expect(SnapPicker.size == CGSize(width: IslandModel.contentWidth, height: IslandLayout.cardHeight))
        for layout in SnapLayout.allCases { for (i, cell) in layout.cells.enumerated() {
            let start = SnapPicker.origin(of: layout)
            let middle = CGPoint(x: start.x + cell.midX * SnapPicker.tile.width, y: start.y + cell.midY * SnapPicker.tile.height)
            #expect(SnapPicker.spot(at: middle) == SnapSpot(layout: layout, cell: i))
        } }
        // No dead spots inside, nothing outside.
        for x in stride(from: 0.5, to: SnapPicker.size.width, by: 1) { for y in [0.5, 48, 95] {
            #expect(SnapPicker.spot(at: CGPoint(x: x, y: y)) != nil, "\(x) \(y)")
        } }
        #expect(SnapPicker.spot(at: CGPoint(x: 100, y: -1)) == nil && SnapPicker.spot(at: CGPoint(x: -1, y: 40)) == nil)
        #expect(SnapPicker.spot(at: CGPoint(x: 100, y: 97)) == nil && SnapPicker.spot(at: CGPoint(x: 353, y: 40)) == nil)
    }

    @Test func contentFitsTheIslandAndTheNotchStripIsNoSpot() {
        for style in IslandStyle.allCases {
            let m = IslandModel()
            m.style = style
            m.expand()
            let origin = m.contentOrigin
            #expect(origin.x >= 0 && origin.y >= m.notchSize.height, "\(style)")
            #expect(origin.y + SnapPicker.size.height + IslandModel.contentPadding == m.size.height, "\(style)")
        }
    }

    @Test func triggerIsTheNotchStripOnly() {
        let g = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                              notchRect: CGRect(x: 663, y: 950, width: 185, height: 32))
        #expect(g.snapTrigger.contains(CGPoint(x: 756, y: 982)) && g.snapTrigger.contains(CGPoint(x: 756, y: 951)))
        #expect(!g.snapTrigger.contains(CGPoint(x: 756, y: 945)))   // a title bar right under the menu bar
    }

    @Test func movingIsToldFromResizing() {
        func drag() -> WindowDrag { WindowDrag(id: 1, pid: 1, frame: CGRect(x: 100, y: 100, width: 500, height: 400)) }
        var still = drag()
        still.update(still.frame)
        #expect(!still.isMoving)
        var moved = drag()
        moved.update(CGRect(x: 110, y: 100, width: 500, height: 400))
        #expect(moved.isMoving)
        var resized = drag()   // from the top left corner: origin and size change together
        resized.update(CGRect(x: 90, y: 90, width: 510, height: 410))
        #expect(!resized.isMoving)
        var untiled = drag()   // a tiled window takes its old size back, then moves
        untiled.update(CGRect(x: 120, y: 100, width: 300, height: 200))
        #expect(!untiled.isMoving)
        untiled.update(CGRect(x: 125, y: 100, width: 300, height: 200))
        #expect(untiled.isMoving)
    }

    @Test func framesFlipBetweenCoordinateSystems() {
        // A second screen left of and above a 982 pt high primary one.
        let second = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let flipped = WindowSnapper.flip(second, primaryHeight: 982)
        #expect(flipped == CGRect(x: -1920, y: -298, width: 1920, height: 1080))
        #expect(WindowSnapper.flip(flipped, primaryHeight: 982) == second)
    }

    @Test func stubbornWindowsStayOnScreen() {
        let area = CGRect(x: 0, y: 32, width: 1500, height: 900)
        let right = CGRect(x: 1000, y: 32, width: 500, height: 900)
        #expect(WindowSnapper.fitted(CGSize(width: 800, height: 900), at: right, in: area) == CGPoint(x: 700, y: 32))
        #expect(WindowSnapper.fitted(CGSize(width: 300, height: 200), at: right, in: area) == right.origin)
        #expect(WindowSnapper.fitted(CGSize(width: 2000, height: 1000), at: right, in: area) == area.origin)
    }

    @Test func offerEndsWhenSpotsOrWindowsRunOut() {
        let windows = [SnapWindow(id: 1, pid: 1, title: "a")]
        #expect(SnapPhase.nextCell(.thirds, filled: [0, 2]) == 1)
        #expect(SnapPhase.offer(.halves, filled: [1], windows: windows) == .offering(.halves, filled: [1], windows: windows))
        #expect(SnapPhase.offer(.halves, filled: [1, 0], windows: windows) == nil)
        #expect(SnapPhase.offer(.full, filled: [0], windows: windows) == nil)
        #expect(SnapPhase.offer(.halves, filled: [1], windows: []) == nil)
    }

    @Test func closingTheIslandEndsSnapping() {
        let m = IslandModel()
        m.snap = .picking(nil)
        m.expand()
        m.collapse()
        #expect(m.snap == nil)
        #expect(!Feature.windowSnap.enabledByDefault && !Feature.windowSnap.hasWidget)
    }
}
