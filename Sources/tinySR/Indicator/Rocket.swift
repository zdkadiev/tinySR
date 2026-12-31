import AppKit
import QuartzCore

/// Geometry for the rocket that launches from the recording Earth, releases
/// a satellite into orbit and then falls back to burn in the atmosphere.
/// Points are relative to the planet centre, in the planet's own space.
@MainActor enum RocketGeometry {
    static let center = CGPoint(x: 8, y: 8)
    static let launchDelay = RecordingTimeline.liftOff
    static let launchDuration = 1.5
    static let deorbitDuration = 2.4
    static let orbitDuration = 5.0
    static let semiMajor = 13.2
    static let semiMinor = 9.8
    static let tilt = 0.2
    static let insertionParameter = Double.pi / 4
    static let launchRadius = Earth.radius + 1.15
    static let launchSamples = 48
    static let deorbitSamples = 48
    static let orbitSamples = 120
    static let stationaryParameter = insertionParameter - 0.9
    static let entryAngle = 25.0 * .pi / 180
    static let entryRadius = Earth.radius + 0.22

    private static let reach = 3.1
    private static let approach = 2.2
    private static let descentReach = 2.2
    private static let descentPull = 1.6

    /// Clockwise motion: the ellipse parameter decreases from its insertion
    /// value around the full cycle.
    static func orbitPoint(_ theta: Double) -> CGPoint {
        let x = semiMajor * cos(theta), y = semiMinor * sin(theta)
        let c = cos(tilt), s = sin(tilt)
        return CGPoint(x: x * c - y * s, y: x * s + y * c)
    }

    private static func orbitVelocity(_ theta: Double) -> CGPoint {
        let dx = semiMajor * sin(theta), dy = -semiMinor * cos(theta)
        let c = cos(tilt), s = sin(tilt)
        let x = dx * c - dy * s, y = dx * s + dy * c
        let length = hypot(x, y)
        return CGPoint(x: x / length, y: y / length)
    }

    static func orbitTangentAngle(_ theta: Double) -> Double {
        let velocity = orbitVelocity(theta)
        return atan2(velocity.y, velocity.x)
    }

    static let insertionPoint = orbitPoint(insertionParameter)

    static let launchAngle = atan2(insertionPoint.y, insertionPoint.x)

    static let startPoint = CGPoint(x: launchRadius * cos(launchAngle),
                                    y: launchRadius * sin(launchAngle))

    static let launchControl1 = CGPoint(x: startPoint.x + reach * cos(launchAngle),
                                        y: startPoint.y + reach * sin(launchAngle))

    static let launchControl2: CGPoint = {
        let velocity = orbitVelocity(insertionParameter)
        return CGPoint(x: insertionPoint.x - approach * velocity.x,
                       y: insertionPoint.y - approach * velocity.y)
    }()

    static func launchPoint(_ u: Double) -> CGPoint {
        let t = 1 - u
        let a = t * t * t, b = 3 * t * t * u, c = 3 * t * u * u, d = u * u * u
        return CGPoint(x: a * startPoint.x + b * launchControl1.x + c * launchControl2.x + d * insertionPoint.x,
                       y: a * startPoint.y + b * launchControl1.y + c * launchControl2.y + d * insertionPoint.y)
    }

    static func launchTangentAngle(_ u: Double) -> Double {
        let t = 1 - u
        let a = 3 * t * t, b = 6 * t * u, c = 3 * u * u
        let dx = a * (launchControl1.x - startPoint.x) + b * (launchControl2.x - launchControl1.x)
            + c * (insertionPoint.x - launchControl2.x)
        let dy = a * (launchControl1.y - startPoint.y) + b * (launchControl2.y - launchControl1.y)
            + c * (insertionPoint.y - launchControl2.y)
        return atan2(dy, dx)
    }

    /// Lift-off eases from rest and arrives at the orbit with its first
    /// sample matching the orbit's insertion point and direction.
    static func launchFrames(count: Int = launchSamples) -> (positions: [CGPoint], angles: [Double]) {
        let frames = (0...count).map { index -> (CGPoint, Double) in
            let progress = Double(index) / Double(count)
            let u = pow(progress, 1.55)
            return (launchPoint(u), launchTangentAngle(u))
        }
        return (frames.map(\.0), frames.map(\.1))
    }

    static func orbitFrames(count: Int = orbitSamples) -> (positions: [CGPoint], angles: [Double]) {
        var positions = [CGPoint](), angles = [Double]()
        for index in 0...count {
            let theta = insertionParameter - 2 * .pi * Double(index) / Double(count)
            positions.append(orbitPoint(theta))
            let raw = orbitTangentAngle(theta)
            if let last = angles.last {
                var delta = (raw - last).truncatingRemainder(dividingBy: 2 * .pi)
                if delta > .pi { delta -= 2 * .pi }
                if delta < -.pi { delta += 2 * .pi }
                angles.append(last + delta)
            } else {
                angles.append(raw)
            }
        }
        positions[count] = positions[0]
        angles[count] = angles[0] - 2 * .pi
        return (positions, angles)
    }

    /// The spent booster leaves the insertion point along the orbit tangent
    /// and curves down into Earth's atmosphere on its sunward side.
    static let entryPoint = CGPoint(x: entryRadius * cos(entryAngle), y: entryRadius * sin(entryAngle))

    static let descentControl1: CGPoint = {
        let velocity = orbitVelocity(insertionParameter)
        return CGPoint(x: insertionPoint.x + velocity.x * descentReach,
                       y: insertionPoint.y + velocity.y * descentReach)
    }()

    static let descentControl2 = CGPoint(x: entryPoint.x + cos(entryAngle) * descentPull,
                                         y: entryPoint.y + sin(entryAngle) * descentPull)

    static func descentPoint(_ u: Double) -> CGPoint {
        let t = 1 - u
        let a = t * t * t, b = 3 * t * t * u, c = 3 * t * u * u, d = u * u * u
        return CGPoint(x: a * insertionPoint.x + b * descentControl1.x + c * descentControl2.x + d * entryPoint.x,
                       y: a * insertionPoint.y + b * descentControl1.y + c * descentControl2.y + d * entryPoint.y)
    }

    static func descentTangentAngle(_ u: Double) -> Double {
        let t = 1 - u
        let a = 3 * t * t, b = 6 * t * u, c = 3 * u * u
        let dx = a * (descentControl1.x - insertionPoint.x) + b * (descentControl2.x - descentControl1.x)
            + c * (entryPoint.x - descentControl2.x)
        let dy = a * (descentControl1.y - insertionPoint.y) + b * (descentControl2.y - descentControl1.y)
            + c * (entryPoint.y - descentControl2.y)
        return atan2(dy, dx)
    }

    static func deorbitFrames(count: Int = deorbitSamples) -> (positions: [CGPoint], angles: [Double]) {
        let frames = (0...count).map { index -> (CGPoint, Double) in
            let progress = Double(index) / Double(count)
            let u = pow(progress, 1.15)
            return (descentPoint(u), descentTangentAngle(u))
        }
        return (frames.map(\.0), frames.map(\.1))
    }

    /// Keyframes are built once and reused for every recording.
    static let launchKeyframes: (positions: [NSValue], angles: [Double]) = {
        let frames = launchFrames()
        return (frames.positions.map { NSValue(point: CGPoint(x: center.x + $0.x, y: center.y + $0.y)) },
                frames.angles)
    }()

    static let orbitKeyframes: (positions: [NSValue], angles: [Double]) = {
        let frames = orbitFrames()
        return (frames.positions.map { NSValue(point: CGPoint(x: center.x + $0.x, y: center.y + $0.y)) },
                frames.angles)
    }()

    static let deorbitKeyframes: (positions: [NSValue], angles: [Double]) = {
        let frames = deorbitFrames()
        return (frames.positions.map { NSValue(point: CGPoint(x: center.x + $0.x, y: center.y + $0.y)) },
                frames.angles)
    }()
}

/// Pre-rendered sprites for the rocket, flame and satellite. A few layers
/// keep the recording panel light on layers and animations.
@MainActor enum RocketArt {
    private static let outline = OKLCH(0.27, 0.05, 258).color
    private static let hull = OKLCH(0.98, 0.015, 210).color
    private static let accent = OKLCH(0.65, 0.21, 27).color
    private static let glass = OKLCH(0.84, 0.13, 215).color
    private static let ember = OKLCH(0.74, 0.2, 52).color
    private static let core = OKLCH(0.94, 0.15, 98).color
    private static let panel = OKLCH(0.58, 0.18, 250).color
    private static let gold = OKLCH(0.9, 0.12, 86).color

    /// One 16-point square drawn at 8× resolution reads crisply on Retina.
    static let ship: CGImage? = draw { context in
        func point(_ x: Double, _ y: Double, upper: Bool) -> CGPoint {
            CGPoint(x: x, y: upper ? y : 16 - y)
        }
        for upper in [true, false] {
            let fin = CGMutablePath()
            fin.move(to: point(6.7, 8.74, upper: upper))
            fin.addQuadCurve(to: point(5.2, 9.55, upper: upper), control: point(5.65, 9.0, upper: upper))
            fin.addQuadCurve(to: point(5.55, 8.55, upper: upper), control: point(5.25, 9.1, upper: upper))
            fin.closeSubpath()
            shape(context, fin, fill: accent, stroke: outline)
        }
        let body = CGPath(roundedRect: CGRect(x: 5.55, y: 7.18, width: 3.1, height: 1.64),
                          cornerWidth: 0.58, cornerHeight: 0.58, transform: nil)
        shape(context, body, fill: hull, stroke: outline)
        let nose = CGMutablePath()
        nose.move(to: CGPoint(x: 8.52, y: 7.18))
        nose.addQuadCurve(to: CGPoint(x: 10.6, y: 8), control: CGPoint(x: 9.8, y: 7.32))
        nose.addQuadCurve(to: CGPoint(x: 8.52, y: 8.82), control: CGPoint(x: 9.8, y: 8.68))
        nose.closeSubpath()
        shape(context, nose, fill: accent, stroke: outline)
        shape(context, ellipse(CGRect(x: 7.05, y: 7.55, width: 0.9, height: 0.9)), fill: outline)
        shape(context, ellipse(CGRect(x: 7.19, y: 7.69, width: 0.62, height: 0.62)), fill: glass)
        shape(context, ellipse(CGRect(x: 7.28, y: 7.86, width: 0.2, height: 0.2)),
              fill: NSColor.white.withAlphaComponent(0.9).cgColor)
    }

    static let flame: CGImage? = draw { context in
        let outer = CGMutablePath()
        outer.move(to: CGPoint(x: 5.72, y: 7.34))
        outer.addQuadCurve(to: CGPoint(x: 2.3, y: 8), control: CGPoint(x: 4.2, y: 7.22))
        outer.addQuadCurve(to: CGPoint(x: 5.72, y: 8.66), control: CGPoint(x: 4.2, y: 8.78))
        outer.closeSubpath()
        shape(context, outer, fill: ember)
        let inner = CGMutablePath()
        inner.move(to: CGPoint(x: 5.72, y: 7.62))
        inner.addQuadCurve(to: CGPoint(x: 3.45, y: 8), control: CGPoint(x: 4.6, y: 7.54))
        inner.addQuadCurve(to: CGPoint(x: 5.72, y: 8.38), control: CGPoint(x: 4.6, y: 8.46))
        inner.closeSubpath()
        shape(context, inner, fill: core)
    }

    static let satellite: CGImage? = draw { context in
        let cells = NSColor.white.withAlphaComponent(0.55).cgColor
        for rect in [CGRect(x: 6.2, y: 6.0, width: 3.6, height: 0.9),
                     CGRect(x: 6.2, y: 9.1, width: 3.6, height: 0.9)] {
            let wing = CGPath(roundedRect: rect, cornerWidth: 0.16, cornerHeight: 0.16, transform: nil)
            shape(context, wing, fill: panel, stroke: outline, width: 0.2)
            context.setStrokeColor(cells)
            context.setLineWidth(0.14)
            for x in [7.1, 8.0, 8.9] {
                context.move(to: CGPoint(x: x, y: rect.minY + 0.16))
                context.addLine(to: CGPoint(x: x, y: rect.maxY - 0.16))
                context.strokePath()
            }
        }
        context.setStrokeColor(outline)
        context.setLineWidth(0.34)
        context.move(to: CGPoint(x: 8, y: 6.9))
        context.addLine(to: CGPoint(x: 8, y: 7.05))
        context.move(to: CGPoint(x: 8, y: 8.95))
        context.addLine(to: CGPoint(x: 8, y: 9.1))
        context.strokePath()
        let body = CGPath(roundedRect: CGRect(x: 7.0, y: 7.0, width: 2.0, height: 2.0),
                          cornerWidth: 0.34, cornerHeight: 0.34, transform: nil)
        shape(context, body, fill: gold, stroke: outline)
        shape(context, ellipse(CGRect(x: 7.72, y: 7.72, width: 0.56, height: 0.56)), fill: glass)
    }

    private static let spriteScale = 8.0

    private static func ellipse(_ rect: CGRect) -> CGPath {
        CGPath(ellipseIn: rect, transform: nil)
    }

    private static func draw(_ body: (CGContext) -> Void) -> CGImage? {
        let side = Int(16 * spriteScale)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: spriteScale, y: spriteScale)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        body(context)
        return context.makeImage()
    }

    private static func shape(_ context: CGContext, _ path: CGPath, fill: CGColor,
                              stroke: CGColor? = nil, width: CGFloat = 0.22) {
        context.addPath(path)
        context.setFillColor(fill)
        if let stroke {
            context.setStrokeColor(stroke)
            context.setLineWidth(width)
            context.drawPath(using: .fillStroke)
        } else {
            context.fillPath()
        }
    }
}

/// The recording rocket: it waits out the first three minutes, launches at
/// the start of the fourth, releases a satellite into orbit and falls back
/// to burn in the atmosphere. Motion is driven entirely by compositor
/// keyframes tied to the moment the recording becomes ready.
@MainActor
final class Rocket {
    let layer = CALayer()
    let ship = CALayer()
    let flame = CALayer()
    let satellite = CALayer()
    private(set) var active = false
    private var epoch: CFTimeInterval = 0
    private var environment = DropletEnvironment()

    private static let tail = 5.6

    init() {
        layer.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        layer.position = RocketGeometry.center
        layer.isHidden = true

        ship.frame = layer.bounds
        ship.contents = RocketArt.ship
        ship.contentsGravity = .resize
        ship.opacity = 0
        layer.addSublayer(ship)

        flame.bounds = ship.bounds
        flame.anchorPoint = CGPoint(x: Self.tail / 16, y: 0.5)
        flame.position = CGPoint(x: Self.tail, y: 8)
        flame.contents = RocketArt.flame
        flame.contentsGravity = .resize
        flame.opacity = 0
        ship.addSublayer(flame)

        satellite.frame = layer.bounds
        satellite.contents = RocketArt.satellite
        satellite.contentsGravity = .resize
        satellite.opacity = 0
        layer.addSublayer(satellite)
    }

    func setScale(_ scale: CGFloat) { Self.applyScale(layer, scale) }

    func start(in environment: DropletEnvironment, at origin: CFTimeInterval = CACurrentMediaTime()) {
        self.environment = environment
        epoch = origin
        active = true
        layer.isHidden = false
        apply()
    }

    func refresh(_ next: DropletEnvironment) {
        guard active else { return }
        environment = next
        apply()
    }

    func stop() {
        active = false
        clearAnimations()
        layer.isHidden = true
        ship.opacity = 0
        flame.opacity = 0
        satellite.opacity = 0
    }

    private func apply() {
        clearAnimations()
        let rate = environment.frameRate(adaptive: false)
        let liftOff = epoch + RocketGeometry.launchDelay
        layer.position = RocketGeometry.center
        layer.opacity = 1

        guard !environment.reduceMotion else {
            ship.opacity = 0
            ship.transform = CATransform3DIdentity
            flame.opacity = 0
            let point = RocketGeometry.orbitPoint(RocketGeometry.stationaryParameter)
            satellite.opacity = 1
            satellite.position = CGPoint(x: RocketGeometry.center.x + point.x,
                                         y: RocketGeometry.center.y + point.y)
            satellite.setAffineTransform(CGAffineTransform(rotationAngle: RocketGeometry.orbitTangentAngle(
                RocketGeometry.stationaryParameter)))
            appear(at: liftOff, rate: rate)
            return
        }

        ship.transform = CATransform3DIdentity
        ship.opacity = 0
        flame.opacity = 0
        satellite.transform = CATransform3DIdentity
        satellite.opacity = 1

        let launch = RocketGeometry.launchKeyframes
        let orbit = RocketGeometry.orbitKeyframes
        let descent = RocketGeometry.deorbitKeyframes
        let insertion = liftOff + RocketGeometry.launchDuration
        let burnEnd = insertion + RocketGeometry.deorbitDuration

        ship.position = launch.positions[0].pointValue
        satellite.position = orbit.positions[0].pointValue
        appear(at: liftOff, rate: rate)

        // The ship waits on the surface, then climbs to the release point.
        let ascent = CAKeyframeAnimation(keyPath: "position")
        ascent.values = launch.positions
        ascent.duration = RocketGeometry.launchDuration
        ascent.beginTime = liftOff
        ascent.fillMode = .backwards
        ascent.preferredFrameRateRange = rate
        ship.add(ascent, forKey: "ascent")

        let pitch = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        pitch.values = launch.angles
        pitch.duration = RocketGeometry.launchDuration
        pitch.beginTime = liftOff
        pitch.fillMode = .backwards
        pitch.preferredFrameRateRange = rate
        ship.add(pitch, forKey: "pitch")

        // After the release the booster peels away and dives into the atmosphere.
        let descentTrack = CAKeyframeAnimation(keyPath: "position")
        descentTrack.values = descent.positions
        descentTrack.duration = RocketGeometry.deorbitDuration
        descentTrack.beginTime = insertion
        descentTrack.preferredFrameRateRange = rate
        ship.add(descentTrack, forKey: "descent")

        let tumble = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tumble.values = descent.angles
        tumble.duration = RocketGeometry.deorbitDuration
        tumble.beginTime = insertion
        tumble.preferredFrameRateRange = rate
        ship.add(tumble, forKey: "descent.rotation")

        let total = RocketGeometry.launchDuration + RocketGeometry.deorbitDuration
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1.0, 1.0, 1.0, 0.0]
        fade.keyTimes = [0, NSNumber(value: RocketGeometry.launchDuration / total), 0.84, 1]
        fade.duration = total
        fade.beginTime = liftOff
        fade.preferredFrameRateRange = rate
        ship.add(fade, forKey: "descent.fade")

        // The satellite appears at the release point and keeps orbiting Earth.
        let release = CAKeyframeAnimation(keyPath: "opacity")
        release.values = [0.0, 1.0]
        release.duration = 0.18
        release.beginTime = insertion
        release.fillMode = .backwards
        release.preferredFrameRateRange = rate
        satellite.add(release, forKey: "release")

        let track = CAKeyframeAnimation(keyPath: "position")
        track.values = orbit.positions
        track.duration = RocketGeometry.orbitDuration
        track.beginTime = insertion
        track.repeatCount = .infinity
        track.preferredFrameRateRange = rate
        satellite.add(track, forKey: "orbit")

        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = orbit.angles
        spin.duration = RocketGeometry.orbitDuration
        spin.beginTime = insertion
        spin.repeatCount = .infinity
        spin.preferredFrameRateRange = rate
        satellite.add(spin, forKey: "spin")

        // Lift-off flame, then a re-entry burn as the ship meets the air.
        let cutoff = RocketGeometry.launchDuration + 0.22
        let burn = CAKeyframeAnimation(keyPath: "opacity")
        burn.values = (0...40).map { index -> Double in
            let t = cutoff * Double(index) / 40
            let envelope: Double
            if t < 0.04 {
                envelope = 0.15 + 0.85 * (t / 0.04)
            } else if t <= RocketGeometry.launchDuration {
                envelope = 1
            } else {
                envelope = max(0, 1 - (t - RocketGeometry.launchDuration) / 0.22)
            }
            let shimmer = 0.86 + 0.09 * sin(2 * .pi * 4.6 * t + 0.7) + 0.05 * sin(2 * .pi * 7.3 * t)
            return t >= cutoff ? 0 : envelope * shimmer
        }
        burn.duration = cutoff
        burn.beginTime = liftOff
        burn.preferredFrameRateRange = rate
        flame.add(burn, forKey: "burn")

        let reentryStart = insertion + RocketGeometry.deorbitDuration * 0.68
        let reentry = CAKeyframeAnimation(keyPath: "opacity")
        reentry.values = [0.0, 0.5, 1.0, 0.55, 0.0]
        reentry.keyTimes = [0, 0.3, 0.62, 0.84, 1]
        reentry.duration = burnEnd - reentryStart
        reentry.beginTime = reentryStart
        reentry.preferredFrameRateRange = rate
        flame.add(reentry, forKey: "reentry")
    }

    /// The rocket stays hidden for the first three minutes, then fades in
    /// as it lifts off.
    private func appear(at liftOff: CFTimeInterval, rate: CAFrameRateRange) {
        let appear = CAKeyframeAnimation(keyPath: "opacity")
        appear.values = [0.0, 1.0]
        appear.duration = 0.12
        appear.beginTime = liftOff
        appear.fillMode = .backwards
        appear.preferredFrameRateRange = rate
        layer.add(appear, forKey: "appear")
    }

    private func clearAnimations() {
        func clear(_ layer: CALayer) {
            layer.removeAllAnimations()
            layer.sublayers?.forEach(clear)
        }
        clear(layer)
    }

    private static func applyScale(_ layer: CALayer, _ scale: CGFloat) {
        layer.contentsScale = scale
        layer.sublayers?.forEach { applyScale($0, scale) }
    }
}
