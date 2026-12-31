import AppKit
import QuartzCore

/// Geometry for the rocket that launches from the recording Earth and
/// settles into a tilted orbit around it. Points are relative to the
/// planet centre, in the planet's own coordinate space.
@MainActor enum RocketGeometry {
    static let center = CGPoint(x: 8, y: 8)
    static let launchDuration = 1.5
    static let orbitDuration = 5.0
    static let fadeDuration = 0.55
    static let semiMajor = 13.2
    static let semiMinor = 9.8
    static let tilt = 0.2
    static let insertionParameter = Double.pi / 4
    static let launchRadius = Earth.radius + 1.15
    static let launchSamples = 48
    static let orbitSamples = 120
    static let trailOpacity: Float = 0.62
    static let stationaryParameter = insertionParameter - 0.9

    private static let reach = 3.1
    private static let approach = 2.2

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

    /// A dotted track around the planet that fades in once the rocket
    /// reaches orbit.
    static let trailPath: CGPath = {
        let path = CGMutablePath()
        let count = 72
        for index in 0...count {
            let theta = 2 * .pi * Double(index) / Double(count)
            let point = orbitPoint(theta)
            let location = CGPoint(x: center.x + point.x, y: center.y + point.y)
            if index == 0 { path.move(to: location) } else { path.addLine(to: location) }
        }
        path.closeSubpath()
        return path
    }()
}

/// Pre-rendered sprites for the rocket. A single ship layer and a single
/// flame layer keep the recording panel light on layers and animations.
@MainActor enum RocketArt {
    private static let outline = OKLCH(0.27, 0.05, 258).color
    private static let hull = OKLCH(0.98, 0.015, 210).color
    private static let accent = OKLCH(0.65, 0.21, 27).color
    private static let glass = OKLCH(0.84, 0.13, 215).color
    private static let ember = OKLCH(0.74, 0.2, 52).color
    private static let core = OKLCH(0.94, 0.15, 98).color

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

/// The recording rocket: a small ship with a launch flame and an orbital
/// track. Its motion is driven entirely by compositor keyframes, tied to
/// the moment the Earth appears.
@MainActor
final class Rocket {
    let layer = CALayer()
    let ship = CALayer()
    let flame = CALayer()
    let trail = CAShapeLayer()
    private(set) var active = false
    private var epoch: CFTimeInterval = 0
    private var environment = DropletEnvironment()

    private static let tail = 5.6

    init() {
        layer.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        layer.position = RocketGeometry.center
        layer.isHidden = true

        trail.frame = layer.bounds
        trail.path = RocketGeometry.trailPath
        trail.fillColor = nil
        trail.strokeColor = OKLCH(0.93, 0.06, 210).color
        trail.lineWidth = 0.5
        trail.lineCap = .round
        trail.lineDashPattern = [1.1, 1.7]
        trail.opacity = 0
        trail.shadowColor = NSColor.black.cgColor
        trail.shadowOpacity = 0.45
        trail.shadowRadius = 0.7
        trail.shadowOffset = CGSize(width: 0, height: -0.35)
        layer.addSublayer(trail)

        ship.frame = layer.bounds
        ship.contents = RocketArt.ship
        ship.contentsGravity = .resize
        layer.addSublayer(ship)

        flame.bounds = ship.bounds
        flame.anchorPoint = CGPoint(x: Self.tail / 16, y: 0.5)
        flame.position = CGPoint(x: Self.tail, y: 8)
        flame.contents = RocketArt.flame
        flame.contentsGravity = .resize
        flame.opacity = 0
        ship.addSublayer(flame)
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
        trail.opacity = 0
        flame.opacity = 0
    }

    private func apply() {
        clearAnimations()
        guard !environment.reduceMotion else {
            let point = RocketGeometry.orbitPoint(RocketGeometry.stationaryParameter)
            layer.position = CGPoint(x: RocketGeometry.center.x + point.x,
                                     y: RocketGeometry.center.y + point.y)
            ship.setAffineTransform(CGAffineTransform(rotationAngle: RocketGeometry.orbitTangentAngle(
                RocketGeometry.stationaryParameter)))
            trail.opacity = RocketGeometry.trailOpacity
            flame.opacity = 0
            return
        }
        ship.transform = CATransform3DIdentity
        let center = RocketGeometry.center
        let rate = environment.frameRate(adaptive: false)
        let launch = RocketGeometry.launchKeyframes
        let orbit = RocketGeometry.orbitKeyframes

        layer.position = CGPoint(x: center.x + RocketGeometry.insertionPoint.x,
                                 y: center.y + RocketGeometry.insertionPoint.y)

        let ascent = CAKeyframeAnimation(keyPath: "position")
        ascent.values = launch.positions
        ascent.duration = RocketGeometry.launchDuration
        ascent.beginTime = epoch
        ascent.preferredFrameRateRange = rate
        layer.add(ascent, forKey: "ascent")

        let pitch = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        pitch.values = launch.angles
        pitch.duration = RocketGeometry.launchDuration
        pitch.beginTime = epoch
        pitch.preferredFrameRateRange = rate
        ship.add(pitch, forKey: "pitch")

        let insertion = epoch + RocketGeometry.launchDuration
        let track = CAKeyframeAnimation(keyPath: "position")
        track.values = orbit.positions
        track.duration = RocketGeometry.orbitDuration
        track.beginTime = insertion
        track.repeatCount = .infinity
        track.preferredFrameRateRange = rate
        layer.add(track, forKey: "orbit")

        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = orbit.angles
        spin.duration = RocketGeometry.orbitDuration
        spin.beginTime = insertion
        spin.repeatCount = .infinity
        spin.preferredFrameRateRange = rate
        ship.add(spin, forKey: "spin")

        trail.opacity = RocketGeometry.trailOpacity
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, Double(RocketGeometry.trailOpacity)]
        fade.duration = RocketGeometry.fadeDuration
        fade.beginTime = insertion - RocketGeometry.fadeDuration * 0.55
        fade.fillMode = .backwards
        fade.preferredFrameRateRange = rate
        trail.add(fade, forKey: "fade")

        // Ignite, hold a shimmering flame, then cut off at insertion.
        let cutoff = RocketGeometry.launchDuration + 0.22
        flame.opacity = 0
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
        burn.beginTime = epoch
        burn.preferredFrameRateRange = rate
        flame.add(burn, forKey: "burn")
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
