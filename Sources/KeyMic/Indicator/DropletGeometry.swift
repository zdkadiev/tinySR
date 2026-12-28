import CoreGraphics
import Foundation

/// Reuse immutable closed cycles with identical Bézier topology. Only the
/// compositor interpolates the paths, even during long runs of silence.
@MainActor enum DropletGeometry {
    static let bounds = CGRect(x: 0, y: 0, width: 96, height: 96)
    static let center = CGPoint(x: bounds.midX, y: bounds.midY)
    static let disk = bounds.insetBy(dx: 29, dy: 29)

    private static func polar(_ angle: Double, _ radius: Double) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    static let contours = cycle { phase in
        let path = CGMutablePath()
        for i in 0..<72 {
            let a = Double(i) * .pi / 36
            let radius = 19.8 + 0.26 * sin(7 * a + phase) + 0.18 * cos(17 * a - 2 * phase)
            let point = polar(a, radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    /// Skew the tip and the two shoulders separately. Neighboring tongues
    /// share a traveling swell, but have different lifetimes and curl.
    static let flames = cycle { phase in
        let path = CGMutablePath()
        for index in 0..<52 {
            let i = Double(index)
            let a = i * .pi / 26 + 0.034 * sin(i * 19 + phase)
            let crest = 0.5 + 0.5 * sin(i * 7.7 - 2 * phase + sin(phase + i))
            let reach = 23.2 + 11 * crest * crest * crest + 2.5 * sin(5 * a + phase)
            let curl = 0.20 * sin(4 * a + phase) + 0.14 * cos(2 * phase - i)
            let width = 0.086 + 0.032 * cos(i + phase)
            path.move(to: polar(a - width, 10))
            path.addCurve(to: polar(a + curl, reach), control1: polar(a - width, 22),
                          control2: polar(a - curl * 0.45, reach - 3))
            path.addCurve(to: polar(a + width, 10), control1: polar(a + 0.05, reach - 4),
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
            let reach = 35 + 8 * sin(2 * phase - i * 2.6)
            let wind = 0.26 * cos(phase + 2 * i)
            let thickness = 1.7 + 0.8 * sin(phase + 4.7 * i)
            path.move(to: polar(a - span, 17))
            path.addCurve(to: polar(a + span, 17), control1: polar(a - 0.12 + wind, reach),
                          control2: polar(a + span + wind, reach - 2))
            path.addCurve(to: polar(a - span + 0.045, 17),
                          control1: polar(a + span + wind - 0.02, reach - 2.25),
                          control2: polar(a - 0.10 + wind, reach - thickness))
            path.closeSubpath()
        }
        return path
    }

    /// Orthographic projection on a rotating photosphere. The front meridian
    /// moves fastest. A feature approaches zero apparent width at the limb.
    private static func surface(_ longitude: Double, _ latitude: Double) -> CGPoint {
        let x = cos(latitude) * sin(longitude), y = sin(latitude)
        return CGPoint(x: center.x + 20.8 * x, y: center.y + 20.8 * y)
    }

    /// Traveling streams wrap around the curved surface at different latitudes.
    static let waves = cycle(count: 32) { phase in
        let path = CGMutablePath()
        @MainActor func edge(_ index: Int, side: Double) -> CGPoint {
            let lon = (Double(index) / 32 - 0.5) * .pi
            let wave = 2 * lon - phase
            let latitude = 0.48 * sin(wave) + 0.18 * cos(3 * lon - 2 * phase)
            let width = (0.25 + 0.13 * cos(wave - 0.7)) * cos(lon)
            return surface(lon, latitude + side * width)
        }
        path.move(to: edge(0, side: 1))
        for index in 1...32 { path.addLine(to: edge(index, side: 1)) }
        for index in (1..<32).reversed() { path.addLine(to: edge(index, side: -1)) }
        path.closeSubpath()
        return path
    }

    /// Bright convection cells turn with the sphere. A cell behind the
    /// horizon shrinks below pixel size. Nonzero edges prevent CA from
    /// dropping vertices and connecting separate regions mid-interpolation.
    static let activeRegions = cycle(count: 40) { phase in
        let path = CGMutablePath()
        for index in 0..<24 {
            let i = Double(index)
            let latitude = 1.12 * sin(1.37 * i)
            let longitude = 2.4 * i + phase
            let facing = max(0, cos(latitude) * cos(longitude))
            let size = (0.14 + 0.07 * sin(4.1 * i + 2 * phase)) * max(0.018, min(1, facing * 4))
            for vertex in 0..<9 {
                let t = Double(vertex) * 2 * .pi / 9
                let r = size * (1 + 0.32 * sin(3 * t + phase + i))
                let lon = longitude + r * cos(t)
                let lat = latitude + r * (0.48 * sin(t) + 0.3 * cos(t + i))
                let point = surface(lon, lat)
                if vertex == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
        }
        return path
    }

    private static func cycle(count: Int = 16, _ draw: (Double) -> CGPath) -> [CGPath] {
        let frames = (0..<count).map { draw(2 * Double.pi * Double($0) / Double(count)) }
        return frames + [frames[0]]
    }
}
