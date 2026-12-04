import AppKit

/// Where the hardware notch sits, in global AppKit coordinates (origin bottom-left).
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let notchRect: CGRect

    /// The built-in screen with a notch, or nil (e.g. lid closed, external display only).
    static func current() -> (NSScreen, NotchGeometry)? {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) else { return nil }
        let frame = screen.frame
        let height = screen.safeAreaInsets.top
        let width = frame.width
            - (screen.auxiliaryTopLeftArea?.width ?? 0)
            - (screen.auxiliaryTopRightArea?.width ?? 0)
        let rect = CGRect(x: frame.midX - width / 2, y: frame.maxY - height, width: width, height: height)
        return (screen, NotchGeometry(screenFrame: frame, notchRect: rect))
    }

    /// Rect of `size`, centered on the notch, top edge flush with the screen top.
    func islandRect(size: CGSize) -> CGRect {
        CGRect(x: notchRect.midX - size.width / 2, y: screenFrame.maxY - size.height,
               width: size.width, height: size.height)
    }
}
