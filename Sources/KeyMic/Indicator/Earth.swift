import CoreGraphics
import Foundation

/// Orthographic projection of a sphere turning on an inclined axis. Each
/// latitude row gives its western and eastern borders in geographic degrees.
@MainActor
enum Earth {
    nonisolated static let radius = 7.25
    private static let tilt = 23.44 * Double.pi / 180
    private typealias Row = (latitude: Double, west: Double, east: Double)

    static let continents = revolution([
        // North and South America, Greenland
        [(72, -155, -88), (64, -165, -94), (58, -136, -97), (53, -129, -57),
         (47, -124, -66), (38, -123, -75), (31, -116, -81), (28, -112, -98),
         (20, -106, -95), (18, -103, -87), (15, -94, -83), (8, -84, -78)],
        [(62, -78, -70), (53, -80, -56)], [(30, -85, -81), (25, -81, -80)],
        [(12, -74, -68), (7, -78, -55), (0, -81, -49), (-7, -80, -35),
         (-20, -71, -40), (-34, -73, -55), (-54, -72, -66)],
        [(82, -61, -22), (70, -54, -23), (59, -49, -42)],
        // Europe, Asia and the Indian subcontinent
        [(74, 58, 117), (68, 34, 178), (62, 17, 163), (56, 6, 138), (48, -5, 139),
         (43, -9, 130), (37, 26, 123), (30, 34, 122), (22, 53, 117), (20, 92, 109),
         (10, 99, 108), (4, 101, 105)],
        [(26, 39, 55), (13, 43, 53)], [(58, -7, -3), (51, -5, 1)],
        [(28, 68, 91), (19, 73, 85), (7, 77, 80)],
        [(44, 140, 145), (34, 133, 140), (31, 130, 133)],
        // Africa, Madagascar, Indonesia and Australia
        [(36, -7, 11), (30, -11, 32), (23, -16, 36), (12, -17, 51), (6, -10, 46),
         (4, 10, 43), (0, 9, 42), (-12, 14, 40), (-17, 11, 37), (-28, 16, 33), (-34, 18, 25)],
        [(-13, 48, 51), (-22, 44, 48), (-25, 44, 46)],
        [(4, 109, 119), (-5, 113, 120)], [(-3, 131, 146), (-10, 143, 152)],
        [(-12, 129, 143), (-22, 114, 151), (-32, 116, 153), (-39, 140, 147)]
    ])

    static let clouds = revolution([
        [(54, -90, -79), (50, -106, -83), (44, -131, -98), (39, -136, -122)],
        [(23, -57, -30), (19, -36, -8), (14, -25, -10)],
        [(-12, -33, -19), (-19, -58, -27), (-24, -71, -47), (-27, -68, -53)],
        [(38, 40, 65), (34, 32, 54), (28, 25, 37)],
        [(14, 131, 145), (9, 106, 143), (5, 82, 113), (3, 89, 99)],
        [(-34, 101, 112), (-37, 86, 107), (-40, 58, 90)],
        [(-3, -175, -154), (-7, -163, -128), (-11, -140, -127)],
        [(50, 165, 170), (45, 136, 168), (41, 118, 148)]
    ])

    /// Two adjacent copies of the world let longitude cross the date line
    /// continuously. Clip to the visible hemisphere, leaving a subpixel
    /// separation at the limb. CA would discard coincident vertices and
    /// interpolate between unrelated landmasses.
    private static func revolution(_ regions: [[Row]]) -> [CGPath] {
        let c = cos(tilt), s = sin(tilt)
        return (0...48).map { frame in
            let path = CGMutablePath()
            let angle = 65 + 360 * Double(frame) / 48
            for longitude in [angle, angle - 360] {
                func project(_ row: Row, west: Bool) -> CGPoint {
                    let edge = west ? row.west : row.east
                    let lat = row.latitude * .pi / 180
                    let lon = max(-90, min(90, edge + longitude)) * .pi / 180
                    let x = cos(lat) * sin(lon) + (west ? -0.0005 : 0.0005)
                    let y = sin(lat)
                    return CGPoint(x: radius * (1 + x * c + y * s), y: radius * (1 - x * s + y * c))
                }
                for region in regions {
                    path.move(to: project(region[0], west: true))
                    for row in region.dropFirst() { path.addLine(to: project(row, west: true)) }
                    for row in region.reversed() { path.addLine(to: project(row, west: false)) }
                    path.closeSubpath()
                }
            }
            return path
        }
    }

    /// Shade a unit sphere once. The sun is below the globe at twelve
    /// o'clock. Rotate this lighting field independently of the continents.
    static let sunlight: CGImage? = {
        let size = 64
        let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmap),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for row in 0..<size {
            for col in 0..<size {
                let x = Double(2 * col + 1) / Double(size) - 1
                let y = 1 - Double(2 * row + 1) / Double(size)
                let z = sqrt(max(0, 1 - x * x - y * y))
                let incidence = max(0, 0.6 * z - 0.8 * y)
                let shade = 0.72 * pow(1 - incidence, 1.65)
                let rim = 0.66 * pow(1 - z, 2.5)
                let glint = 0.38 * pow(max(0, 0.8944 * z - 0.4472 * y), 30)
                let i = (row * size + col) * 4
                pixels[i] = UInt8(255 * (glint + 0.26 * rim + 0.03 * shade))
                pixels[i + 1] = UInt8(255 * (glint + 0.80 * rim + 0.07 * shade))
                pixels[i + 2] = UInt8(255 * (glint + rim + 0.25 * shade))
                pixels[i + 3] = UInt8(255 * min(1, glint + rim + shade * (1 - rim)))
            }
        }
        return context.makeImage()
    }()

    static let ice: CGPath = {
        let path = CGMutablePath()
        for sign in [-1.0, 1.0] {
            path.addEllipse(in: CGRect(x: radius - 4, y: radius + sign * radius - 1.2, width: 8, height: 2.4))
        }
        var axis = CGAffineTransform(translationX: radius, y: radius).rotated(by: -tilt)
            .translatedBy(x: -radius, y: -radius)
        return path.copy(using: &axis) ?? path
    }()
}
