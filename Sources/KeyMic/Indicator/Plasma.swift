import CoreGraphics
import Foundation

/// Shared turbulence fields for the solar surface and corona.
@MainActor enum Plasma {
    static let corona = texture(size: 192) { x, y in
        let radius = hypot(x, y)
        guard radius > 0.19, radius < 0.8 else { return (0, 0, 0) }
        // Stretch the noise radially. Distort it tangentially as hot gas rises.
        let angle = atan2(y, x) + 0.27 * noise(x * 5, y * 5) + 0.14 * noise(x * 11, y * 11) + 0.28 * radius
        let u = cos(angle) * 13, v = sin(angle) * 13
        let plume = noise(u + radius * 2, v)
        let strand = noise(3 * u, 3 * v - radius * 6)
        let heat = 0.61 * plume + 0.39 * strand
        let falloff = max(0, min(1, (0.41 + 0.39 * heat - radius) * 5))
        return (0.07 + 0.87 * heat, 0.32 * heat, falloff * min(1, 1.75 * heat * heat))
    }

    static func noise(_ x: Double, _ y: Double) -> Double {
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
