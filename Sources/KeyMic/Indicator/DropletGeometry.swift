import CoreGraphics
import Foundation

/// All frames have identical Bézier topology so Core Animation can interpolate
/// paths. The mask and rim share one immutable set across every activation.
@MainActor enum DropletGeometry {
    static let bounds = CGRect(x: 0, y: 0, width: 64, height: 44)

    static let contours = cycle { phase in
        let swell = sin(phase)
        let tilt = sin(phase * 2 + 0.8)
        let crest = cos(phase + 0.6)
        let top = CGPoint(x: 29 + 4 * tilt, y: 39 + 1.4 * swell)
        let right = CGPoint(x: 58 - 1.3 * swell, y: 21 + 2.3 * crest)
        let bottom = CGPoint(x: 33 - 2 * crest, y: 5 - 0.7 * swell)
        let left = CGPoint(x: 6 + 0.8 * swell, y: 22 - 1.3 * tilt)

        let path = CGMutablePath()
        path.move(to: top)
        path.addCurve(to: right, control1: CGPoint(x: top.x + 14, y: top.y),
                      control2: CGPoint(x: right.x, y: right.y + 8 + tilt))
        path.addCurve(to: bottom, control1: CGPoint(x: right.x, y: right.y - 11),
                      control2: CGPoint(x: bottom.x + 16, y: bottom.y))
        path.addCurve(to: left, control1: CGPoint(x: bottom.x - 16, y: bottom.y),
                      control2: CGPoint(x: left.x, y: left.y - 9 - crest))
        path.addCurve(to: top, control1: CGPoint(x: left.x, y: left.y + 10),
                      control2: CGPoint(x: top.x - 12, y: top.y))
        path.closeSubpath()
        return path
    }

    static let waves = cycle { phase in
        let rise = 6 * sin(phase), fall = 5 * cos(phase)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -3, y: 23 + fall))
        path.addCurve(to: CGPoint(x: 67, y: 20 + rise),
                      control1: CGPoint(x: 23 + rise, y: 3 - fall),
                      control2: CGPoint(x: 38 + fall, y: 38 + rise))
        path.addLine(to: CGPoint(x: 67, y: -12))
        path.addLine(to: CGPoint(x: -3, y: -12))
        path.closeSubpath()
        return path
    }

    private static func cycle(_ draw: (Double) -> CGPath) -> [CGPath] {
        let frames = (0..<16).map { draw(Double($0) * .pi / 8) }
        return frames + [frames[0]]
    }
}
