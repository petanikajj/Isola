import AppKit
import SwiftUI

/// The Isola logo: a sun over a round island, a wave beneath. One fillable shape, drawn on a 100-unit grid.
nonisolated struct IsolaMark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * s, y: rect.midY - 50 * s)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * s, y: origin.y + y * s) }

        var path = Path(ellipseIn: CGRect(origin: p(54, 14), size: CGSize(width: 26 * s, height: 26 * s)))   // sun
        var hill = Path()
        hill.move(to: p(10, 66))
        hill.addCurve(to: p(90, 66), control1: p(26, 30), control2: p(70, 30))
        hill.closeSubpath()
        path.addPath(hill)
        var wave = Path()
        wave.move(to: p(14, 82))
        wave.addCurve(to: p(50, 82), control1: p(26, 74), control2: p(38, 90))
        wave.addCurve(to: p(86, 82), control1: p(62, 74), control2: p(74, 90))
        path.addPath(wave.strokedPath(StrokeStyle(lineWidth: 7 * s, lineCap: .round)))
        return path
    }

    /// Template image for the menu bar (tinted by macOS for light/dark menu bars).
    static func templateImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(IsolaMark().path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Isola"
        return image
    }
}
