import AppKit
import QuartzCore

/// A minute-long orbit starting at twelve o'clock. Each tick pauses for
/// 360 ms, then eases clockwise for 640 ms without a main-thread timer.
@MainActor
final class OrbitClock {
    let planet = CALayer()
    private let globe = CAGradientLayer()
    private let land = CAShapeLayer()
    private let clouds = CAShapeLayer()
    private let ice = CAShapeLayer()
    private let sunlight = CALayer()
    private let track = CAKeyframeAnimation(keyPath: "position")
    private var epoch = 0.0

    init() {
        planet.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        planet.opacity = 0
        planet.shadowPath = CGPath(ellipseIn: planet.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        planet.shadowColor = NSColor.black.cgColor
        planet.shadowRadius = 1.5
        planet.shadowOffset = CGSize(width: 0, height: -0.75)
        planet.shadowOpacity = 0.46

        globe.frame = planet.bounds.insetBy(dx: 8 - Earth.radius, dy: 8 - Earth.radius)
        globe.cornerRadius = globe.bounds.width / 2
        globe.masksToBounds = true
        globe.type = .radial
        globe.startPoint = CGPoint(x: 0.36, y: 0.61)
        globe.endPoint = CGPoint(x: 1, y: 1.3)
        globe.colors = [OKLCH(0.78, 0.15, 223).color, OKLCH(0.57, 0.23, 254).color,
                        OKLCH(0.35, 0.2, 274).color]
        globe.locations = [0, 0.53, 1]
        globe.borderColor = NSColor(srgbRed: 0.7, green: 0.96, blue: 1, alpha: 0.9).cgColor
        globe.borderWidth = 0.31
        planet.addSublayer(globe)
        for layer in [land, clouds, ice, sunlight] {
            layer.frame = globe.bounds
            globe.addSublayer(layer)
        }
        land.path = Earth.continents[0]
        land.fillColor = OKLCH(0.84, 0.2, 137).color
        clouds.path = Earth.clouds[0]
        ice.path = Earth.ice
        ice.fillColor = NSColor.white.cgColor
        clouds.fillColor = NSColor.white.withAlphaComponent(0.92).cgColor
        sunlight.contents = Earth.sunlight

        var times = [NSNumber]()
        for second in 0..<60 {
            times += [NSNumber(value: Double(second) / 60), NSNumber(value: (Double(second) + 0.36) / 60)]
        }
        track.keyTimes = times + [1]
        track.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: times.count)
        track.duration = 60
        track.repeatCount = .infinity
    }

    /// Intersect each six-degree clock ray with a tilted ellipse. Varying
    /// its aspect changes the path without changing where the seconds point.
    private static func orbit(seed: Double) -> [NSValue] {
        let major = 55 + 10 * sin(seed)
        let minor = 39.5 + 1.5 * cos(2.3 * seed)
        let tilt = 0.32 * sin(1.7 * seed)
        let center = DropletGeometry.center
        var positions = [NSValue]()
        positions.reserveCapacity(121)
        for second in 0..<60 {
            let angle = Double(second) * .pi / 30
            let radius = 1 / hypot(sin(angle + tilt) / major, cos(angle + tilt) / minor)
            let point = NSValue(point: CGPoint(x: center.x + radius * sin(angle),
                                               y: center.y + radius * cos(angle)))
            positions += [point, point]
        }
        positions.append(positions[0])
        return positions
    }

    func setScale(_ scale: CGFloat) {
        for layer in [globe, land, clouds, ice] { layer.contentsScale = scale }
    }

    func start(in environment: DropletEnvironment, seed: Double = 0) {
        epoch = CACurrentMediaTime()
        let positions = Self.orbit(seed: seed)
        track.values = positions
        planet.position = positions[0].pointValue
        planet.opacity = 1
        refresh(environment)
    }

    func refresh(_ environment: DropletEnvironment) {
        planet.removeAnimation(forKey: "position")
        sunlight.removeAnimation(forKey: "transform.rotation.z")
        land.removeAnimation(forKey: "path")
        clouds.removeAnimation(forKey: "path")
        guard !environment.reduceMotion else { return }
        track.beginTime = epoch
        track.preferredFrameRateRange = environment.frameRate(adaptive: false)
        planet.add(track, forKey: "position")
        spin(land, through: Earth.continents, duration: 12)
        if !environment.lowPower {
            spin(clouds, through: Earth.clouds, duration: 10.8)
        }
        // Keep the bright side facing the sun as the planet goes around.
        let light = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        light.values = (0...120).map { -Double($0 / 2) * .pi / 30 }
        light.keyTimes = track.keyTimes
        light.timingFunctions = track.timingFunctions
        light.duration = track.duration
        light.repeatCount = .infinity
        light.beginTime = epoch
        light.preferredFrameRateRange = track.preferredFrameRateRange
        sunlight.add(light, forKey: "transform.rotation.z")
    }

    private func spin(_ layer: CAShapeLayer, through frames: [CGPath], duration: Double) {
        let turn = CAKeyframeAnimation(keyPath: "path")
        turn.values = frames
        turn.duration = duration
        turn.beginTime = epoch
        turn.repeatCount = .infinity
        turn.preferredFrameRateRange = track.preferredFrameRateRange
        layer.add(turn, forKey: "path")
    }

    func stop() {
        planet.removeAllAnimations()
        sunlight.removeAllAnimations()
        land.removeAllAnimations()
        clouds.removeAllAnimations()
        planet.opacity = 0
    }
}
