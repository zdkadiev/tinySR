import CoreGraphics
import Foundation

/// Reuse immutable closed cycles with identical Bézier topology. Only the
/// compositor interpolates the paths, even during long runs of silence.
@MainActor enum DropletGeometry {
    static let bounds = CGRect(x: 0, y: 0, width: 96, height: 96)
    static let center = CGPoint(x: bounds.midX, y: bounds.midY)
    static let disk = bounds.insetBy(dx: 29, dy: 29)

    private static func polar(_ angle: Double, _ radius: Double, tangent: Double = 0) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle) - tangent * sin(angle),
                y: center.y + radius * sin(angle) + tangent * cos(angle))
    }

    static let contours = cycle { phase in
        let path = CGMutablePath()
        func radius(_ a: Double) -> Double {
            19.2 + 0.9 * sin(phase) + 1.05 * sin(3 * a + phase) + 0.5 * cos(5 * a - 2 * phase)
        }
        let step = Double.pi / 6
        path.move(to: polar(0, radius(0)))
        for index in 0..<12 {
            let a = Double(index) * step, b = a + step
            path.addCurve(to: polar(b, radius(b)), control1: polar(a, radius(a), tangent: 3.3),
                          control2: polar(b, radius(b), tangent: -3.3))
        }
        path.closeSubpath()
        return path
    }

    /// Skew the tip and the two shoulders separately. Neighboring tongues
    /// share a traveling swell, but have different lifetimes and curl.
    static let flames = cycle { phase in
        let path = CGMutablePath()
        for index in 0..<42 {
            let i = Double(index)
            let a = i * .pi / 21 + 0.033 * sin(i * 19 + phase)
            let crest = 0.5 + 0.5 * sin(i * 7.7 - 2 * phase + sin(phase + i))
            let reach = 21.5 + 8.5 * crest * crest + 2.0 * sin(5 * a + phase)
            let curl = 0.15 * sin(4 * a + phase) + 0.09 * cos(2 * phase - i)
            let width = 0.14 + 0.04 * cos(i + phase)
            path.move(to: polar(a - width, 14))
            path.addCurve(to: polar(a + curl, reach), control1: polar(a - width, 23),
                          control2: polar(a - curl * 0.45, reach - 3))
            path.addCurve(to: polar(a + width, 14), control1: polar(a + 0.05, reach - 4),
                          control2: polar(a + width, 22 + 2 * crest))
            path.closeSubpath()
        }
        return path
    }

    /// Thin magnetic arcs emerging from the limb and folding back into it.
    static let prominences = cycle { phase in
        let path = CGMutablePath()
        for index in 0..<9 {
            let i = Double(index)
            let a = i * 2 * .pi / 9 + 0.12 * sin(phase + i * 5)
            let span = 0.21 + 0.13 * cos(i + phase)
            let reach = 33 + 6 * sin(2 * phase - i * 2.6)
            let wind = 0.26 * cos(phase + 2 * i)
            path.move(to: polar(a - span, 17))
            path.addCurve(to: polar(a + span, 17), control1: polar(a - 0.12 + wind, reach),
                          control2: polar(a + span + wind, reach - 2))
        }
        return path
    }

    static let waves = cycle { phase in
        let rise = 9 * sin(phase), fall = 8 * cos(phase)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 21, y: 48 + fall))
        path.addCurve(to: CGPoint(x: 75, y: 48 - rise),
                      control1: CGPoint(x: 35 + rise, y: 14 + 1.5 * fall),
                      control2: CGPoint(x: 58 + fall, y: 82 + 1.6 * rise))
        path.addCurve(to: CGPoint(x: 21, y: 48 + fall),
                      control1: CGPoint(x: 50 + fall, y: 37 + 1.8 * rise),
                      control2: CGPoint(x: 43 + rise, y: 58 - 1.7 * fall))
        path.closeSubpath()
        return path
    }

    private static func cycle(_ draw: (Double) -> CGPath) -> [CGPath] {
        let frames = (0..<16).map { draw(Double($0) * .pi / 8) }
        return frames + [frames[0]]
    }
}
