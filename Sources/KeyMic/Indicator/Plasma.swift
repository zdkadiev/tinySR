import CoreGraphics
import Foundation

/// Two small, shared turbulence fields. CA rotates them in opposite directions
/// under the moving paths. There is no texture generation on animation frames.
@MainActor enum Plasma {
    static let surface = texture(size: 128) { x, y in
        let u = (x + 1) * 3.6, v = (y + 1) * 3.6
        let a = u + noise(u, v), b = v + noise(u + 13, v + 4)
        let flow = 0.72 * noise(2 * a, 2 * b) + 0.28 * noise(5 * a, 5 * b)
        let ridge = max(0, 1 - 4 * abs(flow - 0.48))
        return (0.18 + 0.79 * ridge, 0.03 + 0.59 * ridge * ridge, 0.9)
    }

    static let corona = texture(size: 192) { x, y in
        let radius = hypot(x, y)
        guard radius > 0.26, radius < 0.8 else { return (0, 0, 0) }
        // Stretch the noise radially. Distort it tangentially as hot gas rises.
        let angle = atan2(y, x) + 0.28 * noise(x * 5, y * 5) + 0.35 * radius
        let u = cos(angle) * 11, v = sin(angle) * 11
        let plume = noise(u + radius * 2, v)
        let strand = noise(3 * u, 3 * v - radius * 6)
        let heat = 0.66 * plume + 0.34 * strand
        let falloff = max(0, min(1, (0.41 + 0.39 * heat - radius) * 4.4))
        return (0.21 + 0.79 * heat, 0.34 * heat, falloff * min(1, heat * 1.6))
    }

    private static func noise(_ x: Double, _ y: Double) -> Double {
        let i = floor(x), j = floor(y)
        func value(_ u: Double, _ v: Double) -> Double {
            let t = sin(u * 127.1 + v * 311.7) * 43758.5453
            return t - floor(t)
        }
        func ease(_ f: Double) -> Double { f * f * (3 - 2 * f) }
        let a = ease(x - i), b = ease(y - j)
        let lower = value(i, j) * (1 - a) + value(i + 1, j) * a
        let upper = value(i, j + 1) * (1 - a) + value(i + 1, j + 1) * a
        return lower * (1 - b) + upper * b
    }

    private static func texture(size: Int, sample: (Double, Double) -> (Double, Double, Double)) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let (green, blue, alpha) = sample(Double(2 * x + 1) / Double(size) - 1,
                                                  Double(2 * y + 1) / Double(size) - 1)
                let i = (size * y + x) * 4
                pixels[i] = UInt8(255 * alpha)
                pixels[i + 1] = UInt8(255 * green * alpha)
                pixels[i + 2] = UInt8(255 * blue * alpha)
                pixels[i + 3] = pixels[i]
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
