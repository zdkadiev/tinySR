import AppKit
import QuartzCore

/// A minute-long orbit starting at twelve o'clock. Each tick pauses for
/// 360 ms, then eases clockwise for 640 ms without a main-thread timer.
/// Earth waits out the first minute hidden, gathers from sun dust through
/// the next two minutes and begins orbiting once it has fully formed.
@MainActor
final class OrbitClock {
    let planet = CALayer()
    let dust = CALayer()
    private let dustRings: [CAShapeLayer] = (0..<4).map { _ in CAShapeLayer() }
    private let globe = CAGradientLayer()
    private let land = CAShapeLayer()
    private let clouds = CAShapeLayer()
    private let ice = CAShapeLayer()
    private let sunlight = CALayer()
    private let track = CAKeyframeAnimation(keyPath: "position")
    private var epoch = 0.0
    private var birth = DropletGeometry.center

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

        dust.bounds = DropletGeometry.bounds
        dust.position = DropletGeometry.center
        dust.opacity = 0
        let fills = [OKLCH(0.95, 0.08, 96).color, OKLCH(0.88, 0.16, 84).color,
                     OKLCH(0.83, 0.18, 70).color, OKLCH(0.9, 0.14, 88).color]
        for (index, ring) in dustRings.enumerated() {
            ring.frame = dust.bounds
            ring.path = Self.dustRing(index: index)
            ring.fillColor = fills[index]
            ring.shadowColor = NSColor.black.cgColor
            ring.shadowOpacity = 0.5
            ring.shadowRadius = 0.75
            ring.shadowOffset = CGSize(width: 0, height: -0.3)
            dust.addSublayer(ring)
        }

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

    /// Four belts of sun dust at increasing orbital radii. Inner belts hold
    /// tighter, faster orbits; the sprites share the sun's centre.
    private static let dustRadii: [Double] = [18, 24, 30, 36]
    private static let dustTurns: [Double] = [8, 5, 3, 2]

    private static func dustRing(index: Int) -> CGPath {
        let path = CGMutablePath()
        let center = DropletGeometry.center
        let radius = dustRadii[index]
        let count = [16, 20, 24, 24][index]
        for i in 0..<count {
            let t = Double(i) + Double(index) * 3.1
            let angle = 2 * .pi * Double(i) / Double(count) + 0.28 * sin(t * 1.9)
            let orbit = radius + 0.9 * sin(t * 2.3 + 0.6)
            let size = 0.42 + 0.68 * (0.5 + 0.5 * cos(t * 1.57 + 0.3))
            let x = center.x + orbit * cos(angle)
            let y = center.y + orbit * sin(angle)
            path.addEllipse(in: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size))
        }
        return path
    }

    func setScale(_ scale: CGFloat) {
        for layer in [globe, land, clouds, ice] + dustRings { layer.contentsScale = scale }
    }

    func start(in environment: DropletEnvironment, seed: Double = 0) {
        epoch = CACurrentMediaTime()
        let positions = Self.orbit(seed: seed)
        track.values = positions
        birth = positions[0].pointValue
        planet.position = birth
        planet.opacity = 1
        planet.transform = CATransform3DIdentity
        dust.position = birth
        dust.transform = CATransform3DIdentity
        dust.opacity = 0
        refresh(environment)
    }

    func refresh(_ environment: DropletEnvironment) {
        planet.removeAnimation(forKey: "position")
        planet.removeAnimation(forKey: "formation.opacity")
        planet.removeAnimation(forKey: "formation.scale")
        dust.removeAllAnimations()
        for ring in dustRings { ring.removeAllAnimations() }
        sunlight.removeAnimation(forKey: "transform.rotation.z")
        land.removeAnimation(forKey: "path")
        clouds.removeAnimation(forKey: "path")
        scheduleFormation(environment)
        guard !environment.reduceMotion else { return }
        let origin = epoch + RecordingTimeline.orbitStart
        track.beginTime = origin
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
        light.beginTime = origin
        light.preferredFrameRateRange = track.preferredFrameRateRange
        sunlight.add(light, forKey: "transform.rotation.z")
    }

    /// Earth stays invisible through the first minute, then condenses from
    /// the dust through the second and third. Reduce Motion keeps the same
    /// opacity timeline without the swirl, contraction or growth.
    private func scheduleFormation(_ environment: DropletEnvironment) {
        let rate = environment.frameRate(adaptive: false)
        let begin = epoch + RecordingTimeline.formationStart
        let duration = RecordingTimeline.formationEnd - RecordingTimeline.formationStart
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)

        planet.opacity = 1
        let appear = CAKeyframeAnimation(keyPath: "opacity")
        appear.values = [0.0, 0.0, 1.0, 1.0]
        appear.keyTimes = [0, 0.42, 0.9, 1]
        appear.timingFunctions = [ease, ease, ease]
        appear.duration = duration
        appear.beginTime = begin
        appear.fillMode = .backwards
        appear.preferredFrameRateRange = rate
        planet.add(appear, forKey: "formation.opacity")

        dust.opacity = 0
        guard !environment.reduceMotion else {
            planet.transform = CATransform3DIdentity
            return
        }
        let grow = CAKeyframeAnimation(keyPath: "transform.scale")
        grow.values = [0.42, 0.42, 1.0, 1.0]
        grow.keyTimes = [0, 0.42, 0.92, 1]
        grow.timingFunctions = [ease, ease, ease]
        grow.duration = duration
        grow.beginTime = begin
        grow.fillMode = .backwards
        grow.preferredFrameRateRange = rate
        planet.add(grow, forKey: "formation.scale")

        let veil = CAKeyframeAnimation(keyPath: "opacity")
        veil.values = [0.0, 1.0, 0.95, 0.72, 0.0]
        veil.keyTimes = [0, 0.07, 0.55, 0.86, 1]
        veil.timingFunctions = Array(repeating: ease, count: 4)
        veil.duration = duration
        veil.beginTime = begin
        veil.fillMode = .backwards
        veil.preferredFrameRateRange = rate
        dust.add(veil, forKey: "formation.opacity")

        // The belts circle the sun under gravity while the whole disk drifts
        // toward Earth's birth spot and contracts into it.
        for (index, ring) in dustRings.enumerated() {
            let turns = Self.dustTurns[index]
            let orbit = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            orbit.values = (0...Int(turns)).map { -2 * Double.pi * Double($0) }
            orbit.keyTimes = (0...Int(turns)).map { NSNumber(value: Double($0) / turns) }
            orbit.duration = duration
            orbit.beginTime = begin
            orbit.preferredFrameRateRange = rate
            ring.add(orbit, forKey: "formation.orbit")
        }

        let gather = CAKeyframeAnimation(keyPath: "position")
        gather.values = [NSValue(point: DropletGeometry.center), NSValue(point: DropletGeometry.center),
                         NSValue(point: birth), NSValue(point: birth)]
        gather.keyTimes = [0, 0.45, 0.94, 1]
        gather.timingFunctions = [ease, ease, ease]
        gather.duration = duration
        gather.beginTime = begin
        gather.fillMode = .backwards
        gather.preferredFrameRateRange = rate
        dust.add(gather, forKey: "formation.gather")

        let contract = CAKeyframeAnimation(keyPath: "transform.scale")
        contract.values = [1.0, 1.02, 0.66, 0.13]
        contract.keyTimes = [0, 0.4, 0.78, 1]
        contract.timingFunctions = [ease, ease, ease]
        contract.duration = duration
        contract.beginTime = begin
        contract.fillMode = .backwards
        contract.preferredFrameRateRange = rate
        dust.add(contract, forKey: "formation.scale")
    }

    private func spin(_ layer: CAShapeLayer, through frames: [CGPath], duration: Double) {
        let turn = CAKeyframeAnimation(keyPath: "path")
        turn.values = frames
        turn.duration = duration
        turn.beginTime = epoch + RecordingTimeline.orbitStart
        turn.repeatCount = .infinity
        turn.preferredFrameRateRange = track.preferredFrameRateRange
        layer.add(turn, forKey: "path")
    }

    func stop() {
        planet.removeAllAnimations()
        dust.removeAllAnimations()
        for ring in dustRings { ring.removeAllAnimations() }
        sunlight.removeAllAnimations()
        land.removeAllAnimations()
        clouds.removeAllAnimations()
        planet.opacity = 0
        planet.transform = CATransform3DIdentity
        dust.opacity = 0
    }
}
