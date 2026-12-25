import AppKit

/// Where the hardware notch sits, in global AppKit coordinates (origin bottom-left).
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let notchRect: CGRect
    /// No hardware notch here: a spot in the middle of the menu bar stands in for it.
    var isPretend = false

    /// The built-in screen with a notch; without one (lid closed, a Mac with no notch) the main screen with a
    /// pretend notch. Nil only when there are no screens at all.
    static func current() -> (NSScreen, NotchGeometry)? {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) else {
            return NSScreen.screens.first.map { ($0, pretend(screenFrame: $0.frame, visibleFrame: $0.visibleFrame)) }
        }
        let frame = screen.frame
        let height = screen.safeAreaInsets.top
        let width = frame.width
            - (screen.auxiliaryTopLeftArea?.width ?? 0)
            - (screen.auxiliaryTopRightArea?.width ?? 0)
        let rect = CGRect(x: frame.midX - width / 2, y: frame.maxY - height, width: width, height: height)
        return (screen, NotchGeometry(screenFrame: frame, notchRect: rect))
    }

    /// A notch-sized spot in the middle of the menu bar: the usual notch width, the menu bar's height
    /// (24 pt when the menu bar hides itself and takes no room).
    static func pretend(screenFrame: CGRect, visibleFrame: CGRect) -> NotchGeometry {
        let menuBar = screenFrame.maxY - visibleFrame.maxY
        let height = menuBar > 0 ? menuBar : 24
        let width: CGFloat = 185
        return NotchGeometry(screenFrame: screenFrame,
                             notchRect: CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height,
                                               width: width, height: height),
                             isPretend: true)
    }

    /// Where a dragged window opens the layouts: the notch strip only. Below it are the title bars of windows at the
    /// top of the screen, which are dragged past here all the time.
    var snapTrigger: CGRect {
        CGRect(x: notchRect.minX - 20, y: notchRect.minY, width: notchRect.width + 40,
               height: notchRect.height + 1)   // the top row of pixels counts too
    }

    /// Rect of `size`, centered on the notch, top edge flush with the screen top.
    func islandRect(size: CGSize) -> CGRect {
        CGRect(x: notchRect.midX - size.width / 2, y: screenFrame.maxY - size.height,
               width: size.width, height: size.height)
    }
}
