import CoreGraphics
import Foundation
import QuartzCore

/// Project a narrow, periodic belt of moving plasma through the visible
/// hemisphere. Adjacent samples are less than one pixel apart at the equator.
@MainActor
final class Photosphere {
    private static let side = 88
    private static let count = 24
    private static let columns = 6
    private static let rows = count / columns
    private static let atlas = makeAtlas()
    let layer = CALayer()
    private let next = CALayer()

    init() {
        layer.frame = DropletGeometry.disk.insetBy(dx: -2, dy: -2)
        next.frame = layer.bounds
        layer.contentsRect = Self.rect(0)
        next.contentsRect = Self.rect(0)
        next.opacity = 0
        layer.addSublayer(next)
    }

    /// The two layers share the same atlas. Each changes tile only when the
    /// other is fully visible. CA blends between them at the display cadence.
    func animate(from origin: Double, in environment: DropletEnvironment) {
        // A prepared panel needs no texture storage until the first activation.
        if layer.contents == nil {
            layer.contents = Self.atlas
            next.contents = Self.atlas
        }
        layer.removeAnimation(forKey: "contentsRect")
        next.removeAllAnimations()
        guard !environment.reduceMotion, !environment.lowPower else { return }
        let count = Self.count
        let times = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
        func play(_ target: CALayer, key: String, values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.keyTimes = times
            animation.calculationMode = key == "contentsRect" ? .discrete : .linear
            animation.duration = 2.8
            animation.repeatCount = .infinity
            animation.beginTime = origin
            animation.preferredFrameRateRange = environment.frameRate(adaptive: false)
            target.add(animation, forKey: key)
        }
        play(layer, key: "contentsRect", values: (0...count).map { Self.rect((($0 + 1) / 2 * 2) % count) })
        play(next, key: "contentsRect", values: (0...count).map { Self.rect(($0 / 2 * 2 + 1) % count) })
        play(next, key: "opacity", values: (0...count).map { Double($0 % 2) })
    }

    private static func rect(_ frame: Int) -> CGRect {
        let w = 1 / Double(columns), h = 1 / Double(rows)
        return CGRect(x: Double(frame % columns) * w, y: Double(frame / columns) * h, width: w, height: h)
    }

    private static func makeAtlas() -> CGImage? {
        let width = side * columns, height = side * rows
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        // A seamless longitude strip. Advancing its index rotates the fine
        // granules eastward while the larger turbulent field evolves below.
        let belt = (0..<(count * 144)).map { i in
            let x = Double(i % count), y = Double(i / count)
            return 0.6 * Plasma.noise(x, y) + 0.4 * Plasma.noise(x * 0.54 + 7, y * 0.51)
        }
        let phase = (0..<count).map { sin(Double($0) * 2 * .pi / Double(count)) }
        for y in 0..<side {
            for x in 0..<side {
                let px = Double(2 * x + 1) / Double(side) - 1
                let py = Double(2 * y + 1) / Double(side) - 1
                let depth = sqrt(max(0, 1 - px * px - py * py))
                let longitude = atan2(px, depth), latitude = asin(py)
                let u = longitude * 4.3, v = latitude * 4.3
                let a = u + Plasma.noise(u, v), b = v + Plasma.noise(u + 13, v + 4)
                let curl = Plasma.noise(a * 2.1, b * 2.1)
                let cells = Plasma.noise(a * 5, b * 5)
                let ridge = max(0, 1 - 6 * abs(0.7 * curl + 0.3 * cells - 0.51))
                let base = 0.18 + depth * 0.22 + 0.22 * (cells - 0.5) + 0.38 * ridge
                let lon = Int((longitude / (.pi * 2) + 0.5) * 288 + 5 * curl)
                let lat = Int((latitude / .pi + 0.5) * 138 + 4 * cells)
                for frame in 0..<count {
                    let grain = belt[lat * count + (lon - frame) % count]
                    let heat = base + 0.6 * (grain - 0.5) + 0.065 * phase[(frame + lat / 9) % count]
                    let index = 4 * ((y + frame / columns * side) * width + x + frame % columns * side)
                    pixels[index] = UInt8(clamping: Int(198 + 210 * heat))
                    pixels[index + 1] = UInt8(clamping: Int(15 + 251 * heat))
                    pixels[index + 2] = UInt8(clamping: Int(297 * heat - 132))
                    pixels[index + 3] = 255
                }
            }
        }
        return context.makeImage()
    }
}
