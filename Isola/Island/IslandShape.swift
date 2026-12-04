import SwiftUI

/// One silhouette for every island style so a spring can morph between them.
/// The body is inset `ear` from each side and `topInset` from the top; the concave "ears"
/// fill the side inset at the top edge (hardware-notch look). `topRadius` rounds the body's
/// top corners convexly (pill / floating). Corners are cubic squircle-ish curves.
nonisolated struct IslandShape: Shape {
    var ear: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var topInset: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(ear, topRadius), AnimatablePair(bottomRadius, topInset)) }
        set {
            ear = newValue.first.first; topRadius = newValue.first.second
            bottomRadius = newValue.second.first; topInset = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = max(0, min(ear, rect.width / 4))
        let inset = max(0, min(topInset, rect.height))
        let x0 = rect.minX + ear, x1 = rect.maxX - ear
        let y0 = rect.minY + inset, y1 = rect.maxY
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return Path() }

        // Squircle-ish: start the curve a bit farther out than the radius.
        let t = max(0, min(topRadius, w / 2, h / 2)), b = max(0, min(bottomRadius, w / 2, h / 2))
        let tx = min(t * 1.2, w / 2), ty = min(t * 1.2, h / 2)
        let bx = min(b * 1.2, w / 2), by = min(b * 1.2, h / 2)
        let k: CGFloat = 0.62

        func corner(_ p: inout Path, from a: CGPoint, via c: CGPoint, to e: CGPoint) {
            p.addCurve(to: e,
                       control1: CGPoint(x: a.x + (c.x - a.x) * k, y: a.y + (c.y - a.y) * k),
                       control2: CGPoint(x: e.x + (c.x - e.x) * k, y: e.y + (c.y - e.y) * k))
        }

        var p = Path()
        p.move(to: CGPoint(x: x0 + tx, y: y0))
        p.addLine(to: CGPoint(x: x1 - tx, y: y0))
        corner(&p, from: CGPoint(x: x1 - tx, y: y0), via: CGPoint(x: x1, y: y0), to: CGPoint(x: x1, y: y0 + ty))
        p.addLine(to: CGPoint(x: x1, y: y1 - by))
        corner(&p, from: CGPoint(x: x1, y: y1 - by), via: CGPoint(x: x1, y: y1), to: CGPoint(x: x1 - bx, y: y1))
        p.addLine(to: CGPoint(x: x0 + bx, y: y1))
        corner(&p, from: CGPoint(x: x0 + bx, y: y1), via: CGPoint(x: x0, y: y1), to: CGPoint(x: x0, y: y1 - by))
        p.addLine(to: CGPoint(x: x0, y: y0 + ty))
        corner(&p, from: CGPoint(x: x0, y: y0 + ty), via: CGPoint(x: x0, y: y0), to: CGPoint(x: x0 + tx, y: y0))
        p.closeSubpath()

        if ear > 0 {   // concave ears; unioned with the body under the non-zero fill rule
            let e = min(ear, h)
            p.move(to: CGPoint(x: rect.minX, y: y0))
            p.addQuadCurve(to: CGPoint(x: x0, y: y0 + e), control: CGPoint(x: x0, y: y0))
            p.addLine(to: CGPoint(x: x0, y: y0))
            p.closeSubpath()
            p.move(to: CGPoint(x: rect.maxX, y: y0))
            p.addQuadCurve(to: CGPoint(x: x1, y: y0 + e), control: CGPoint(x: x1, y: y0))
            p.addLine(to: CGPoint(x: x1, y: y0))
            p.closeSubpath()
        }
        return p
    }
}
