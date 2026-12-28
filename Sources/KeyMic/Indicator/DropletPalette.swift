import CoreGraphics
import Foundation

struct OKLCH {
    let lightness: Double
    let chroma: Double
    let hue: Double

    init(_ lightness: Double, _ chroma: Double, _ hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    /// OKLCH → OKLab → linear sRGB → encoded sRGB. Reduce chroma along
    /// the same hue for vivid colors that fall outside the display gamut.
    var color: CGColor {
        let radians = hue * .pi / 180
        let u = cos(radians), v = sin(radians)
        func linear(_ c: Double) -> SIMD3<Double> {
            let a = c * u, b = c * v
            let l = lightness + 0.3963377774 * a + 0.2158037573 * b
            let m = lightness - 0.1055613458 * a - 0.0638541728 * b
            let s = lightness - 0.0894841775 * a - 1.2914855480 * b
            let x = l * l * l, y = m * m * m, z = s * s * s
            return SIMD3(4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z,
                        -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z,
                        -0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z)
        }
        func fits(_ rgb: SIMD3<Double>) -> Bool {
            rgb.min() >= -0.00001 && rgb.max() <= 1.00001
        }
        var rgb = linear(chroma)
        if !fits(rgb) {
            var low = 0.0, high = chroma
            for _ in 0..<12 {
                let mid = (low + high) / 2
                if fits(linear(mid)) { low = mid } else { high = mid }
            }
            rgb = linear(low)
        }
        func encode(_ channel: Double) -> CGFloat {
            let value = min(1, max(0, channel))
            return value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        return CGColor(srgbRed: encode(rgb.x), green: encode(rgb.y), blue: encode(rgb.z), alpha: 1)
    }
}

enum DropletPalette {
    // Smoothly cross the short hue arc for each stop. Repeat night across midnight.
    private static let anchors: [(hour: Double, stops: [OKLCH])] = [
        (2,  [OKLCH(0.44, 0.18, 262), OKLCH(0.62, 0.23, 297), OKLCH(0.76, 0.16, 187)]),
        (7,  [OKLCH(0.66, 0.22, 23),  OKLCH(0.79, 0.16, 49),  OKLCH(0.86, 0.16, 84)]),
        (12, [OKLCH(0.75, 0.16, 207), OKLCH(0.85, 0.17, 174), OKLCH(0.57, 0.24, 255)]),
        (16, [OKLCH(0.84, 0.18, 78),  OKLCH(0.70, 0.21, 41),  OKLCH(0.61, 0.25, 343)]),
        (20, [OKLCH(0.64, 0.23, 298), OKLCH(0.52, 0.23, 272), OKLCH(0.74, 0.22, 346)])
    ]

    static func colors(in environment: DropletEnvironment, seed: Double, time: Double) -> [CGColor] {
        let local = (environment.hour + time / 3600).truncatingRemainder(dividingBy: 24)
        let hour = local < anchors[0].hour ? local + 24 : local
        let index = anchors.lastIndex { $0.hour <= hour } ?? 0
        let current = anchors[index], next = anchors[(index + 1) % anchors.count]
        let end = next.hour > current.hour ? next.hour : next.hour + 24
        let fraction = (hour - current.hour) / (end - current.hour)
        let t = fraction * fraction * (3 - 2 * fraction)
        let shift = 13 * sin(seed + time * 0.22) + 10 * sin(seed * 3.7 + time * 0.41)
        let lift = (environment.dark ? 0.035 : -0.025) + (environment.brightness - 0.5) * 0.09
        return zip(current.stops, next.stops).enumerated().map { index, pair in
            let (a, b) = pair
            let delta = (b.hue - a.hue + 540).truncatingRemainder(dividingBy: 360) - 180
            let shimmer = sin(seed * 1.9 + Double(index) * 2.1 + time * 0.67)
            return OKLCH(a.lightness + (b.lightness - a.lightness) * t + lift + 0.022 * shimmer,
                         a.chroma + (b.chroma - a.chroma) * t, a.hue + delta * t + shift + 6 * shimmer).color
        }
    }
}
