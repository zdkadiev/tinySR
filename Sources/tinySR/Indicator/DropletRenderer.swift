import AppKit
import QuartzCore

@MainActor
final class DropletRenderer {
    enum Phase {
        case hidden, starting, listening, speaking, processing, success, cancelled

        var recording: Bool { self == .listening || self == .speaking }
        var active: Bool { self == .starting || recording || self == .processing }
    }

    private let layers = DropletLayers()
    var root: CALayer { layers.root }
    private(set) var phase = Phase.hidden
    private var environment = DropletEnvironment()
    private var seed = 0.0
    private var start: CFTimeInterval = 0
    private var processingStart: CFTimeInterval = 0
    private var reaction = SpeechReaction(.silence)

    func activate(in environment: DropletEnvironment, seed: Double = .random(in: 0..<1000),
                  preparing: Bool = false) {
        transaction {
            let restarting = phase != .hidden
            layers.removeAnimations()
            self.environment = environment
            self.seed = seed
            start = CACurrentMediaTime()
            phase = preparing ? .starting : .listening
            reaction = SpeechReaction(.silence)
            root.isHidden = false
            root.opacity = 0
            root.transform = CATransform3DMakeScale(0.25, 0.25, 1)
            layers.body.transform = preparing && !environment.reduceMotion
                ? CATransform3DMakeScale(0.55, 0.55, 1) : CATransform3DIdentity
            layers.wave.transform = CATransform3DMakeRotation(0.26, 0, 0, 1)
            layers.corona.transform = CATransform3DMakeScale(reaction.flareScale, reaction.flareScale, 1)
            layers.halo.opacity = reaction.shine
            layers.core.opacity = environment.reduceMotion ? 0.68 : 1
            layers.heart.opacity = 0
            layers.apply(environment)
            layers.surface.animate(from: start - seed, in: environment)
            if preparing {
                layers.clock.stop()
                layers.rocket.stop()
            } else {
                let now = CACurrentMediaTime()
                layers.clock.start(in: environment, seed: seed)
                layers.rocket.start(in: environment, at: now)
            }
            scheduleColors(blend: restarting)
            scheduleMotion()
            animate(root, "opacity", to: preparing ? 0.58 : 1.0, duration: 0.15, fromPresentation: restarting)
            if environment.reduceMotion {
                root.transform = CATransform3DIdentity
            } else {
                animate(root, "transform.scale", to: 1.0, spring: true, fromPresentation: restarting)
            }
        }
    }

    func ready() {
        guard phase == .starting else { return }
        transaction {
            phase = .listening
            animate(root, "opacity", to: 1.0, duration: 0.12)
            if environment.reduceMotion {
                layers.body.transform = CATransform3DIdentity
            } else {
                animate(layers.body, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), spring: true)
            }
            let now = CACurrentMediaTime()
            layers.clock.start(in: environment, seed: seed)
            layers.rocket.start(in: environment, at: now)
        }
    }

    func setScale(_ scale: CGFloat) { layers.setScale(scale) }

    func refresh(_ next: DropletEnvironment) {
        guard phase.active else { return }
        transaction {
            let motionChanged = environment.reduceMotion != next.reduceMotion
            let loopsChanged = motionChanged || environment.lowPower != next.lowPower
                || environment.reduceTransparency != next.reduceTransparency || environment.maximumFPS != next.maximumFPS
            environment = next
            if motionChanged { layers.removeAnimations() }
            layers.apply(next)
            scheduleColors(blend: true)
            if loopsChanged {
                layers.surface.animate(from: start - seed, in: next)
                scheduleMotion()
            }
            if phase.recording && loopsChanged {
                layers.clock.refresh(next)
                layers.rocket.refresh(next)
            }
            if motionChanged && phase != .starting { respond() }
        }
    }

    func update(_ levels: SpeechLevels) {
        guard phase.recording else { return }
        let sample = SpeechReaction(levels)
        let speaking = sample.isSpeaking(wasSpeaking: phase == .speaking)
        let next = speaking ? sample : SpeechReaction(.silence)
        guard next != reaction else { return }
        transaction {
            let previous = phase
            phase = speaking ? .speaking : .listening
            if phase != previous { scheduleMotion() }
            let rising = next.width > reaction.width
            reaction = next
            respond(attack: rising)
        }
    }

    func process() {
        guard phase.recording else { return }
        transaction {
            phase = .processing
            processingStart = CACurrentMediaTime()
            layers.clock.stop()
            layers.rocket.stop()
            reaction = SpeechReaction(.silence)
            scheduleMotion()
            respond()
        }
    }

    @discardableResult
    func finish(success: Bool) -> Duration {
        let duration = success ? 0.62 : 0.19
        guard phase.active else { return .zero }
        transaction {
            phase = success ? .success : .cancelled
            layers.clock.stop()
            layers.rocket.stop()
            if success {
                let glow = layers.heart.presentation()?.opacity ?? layers.heart.opacity
                let stage = root.presentation() ?? root
                layers.heart.opacity = 0
                sequence(layers.heart, "opacity", [Double(glow), 0.9, 0.36, 0.0], duration)
                if !environment.reduceMotion {
                    sequence(root, "transform.scale", [stage.transform.m11, 1.13, 1.04, 0.72], duration)
                }
                let opacity = Double(stage.opacity)
                root.opacity = 0
                sequence(root, "opacity", [opacity, 1.0, 0.74, 0.0], duration)
            } else {
                animate(root, "opacity", to: 0.0, duration: duration)
                if !environment.reduceMotion {
                    animate(root, "transform.scale", to: 0.12, duration: duration)
                }
            }
        }
        return .seconds(duration)
    }

    func stop() {
        transaction {
            phase = .hidden
            root.isHidden = true
            layers.removeAnimations()
            layers.rocket.stop()
        }
    }

    private func respond(attack: Bool = false) {
        let duration = attack ? 0.08 : 0.15
        if environment.reduceMotion {
            layers.body.transform = CATransform3DIdentity
            layers.wave.transform = CATransform3DMakeRotation(0.26, 0, 0, 1)
            layers.corona.transform = CATransform3DMakeScale(0.95, 0.95, 1)
            // The core remains visible with Reduce Transparency and Increase Contrast.
            let brightness = min(1, 0.68 + Float(reaction.width - 1) * 0.45)
            animate(layers.core, "opacity", to: brightness, duration: duration)
            return
        }
        layers.core.opacity = 1
        // Keep the solar disk round. Most of the horizontal response belongs
        // to the erupting corona, while bass expands the disk itself.
        let pressure = (reaction.height - 1) * 0.5
        let width = 1 + pressure + (reaction.width - 1) * 0.085
        let stretch = CATransform3DMakeScale(width, 1 + pressure, 1)
        animate(layers.body, "transform", to: NSValue(caTransform3D: stretch), duration: duration)
        animate(layers.wave, "transform.rotation.z", to: 0.26 + reaction.wave * 0.085, duration: duration)
        let extent = phase == .processing ? 1.03 : reaction.flareScale
        let jets = CATransform3DMakeScale(extent * (1 + (reaction.width - 1) * 0.45), extent, 1)
        animate(layers.corona, "transform", to: NSValue(caTransform3D: jets), duration: duration)
        animate(layers.halo, "opacity", to: reaction.shine, duration: duration)
    }

    /// The compositor interpolates between measurements. Always retarget from
    /// the in-flight value, including when a new word interrupts a long release.
    private func animate(_ layer: CALayer, _ key: String, to value: Any,
                         duration: Double = 0.2, spring: Bool = false, fromPresentation: Bool = true) {
        let current = fromPresentation ? layer.presentation() ?? layer : layer
        let from = current.value(forKeyPath: key)
        layer.setValue(value, forKeyPath: key)
        let animation: CABasicAnimation
        if spring {
            let bounce = CASpringAnimation(keyPath: key)
            bounce.stiffness = 360
            bounce.damping = 20
            bounce.duration = bounce.settlingDuration
            animation = bounce
        } else {
            animation = CABasicAnimation(keyPath: key)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        animation.fromValue = from
        animation.toValue = value
        animation.preferredFrameRateRange = environment.frameRate(adaptive: !environment.reduceMotion)
        layer.add(animation, forKey: key)
    }

    /// A finite color runway allows time, backlight and appearance changes to
    /// join the current palette without resetting any of the motion clocks.
    private func scheduleColors(blend: Bool) {
        let elapsed = CACurrentMediaTime() - start
        let count = environment.reduceMotion ? 1 : (environment.lowPower ? 8 : 16)
        let duration = environment.reduceMotion ? 0.6 : 24.0
        let frames = (0...count).map { index in
            let offset = duration * Double(index) / Double(count)
            var frame = environment
            frame.hour += offset / 3600
            return DropletPalette.colors(in: frame, seed: seed, time: elapsed + offset)
        }
        func tint(_ layer: CAGradientLayer, _ colors: [[CGColor]]) {
            var values = colors
            if blend, let previous = (layer.presentation()?.colors ?? layer.colors) as? [CGColor] {
                values[0] = previous
            }
            layer.colors = colors.last
            if !environment.reduceMotion || blend {
                sequence(layer, "colors", values, duration, adaptive: false)
            }
        }
        tint(layers.color, frames)
        if !layers.swirl.isHidden {
            let hot = OKLCH(0.69, 0.26, 7 + 18 * sin(seed)).color
            let cool = OKLCH(0.62, 0.26, 282 + 23 * cos(seed)).color
            tint(layers.swirl, frames.map { [$0[0], hot, $0[1], cool, $0[2], $0[0]] })
        } else {
            layers.swirl.removeAnimation(forKey: "colors")
        }
        let gold = OKLCH(0.90, 0.19, 84).color
        let amber = OKLCH(0.76, 0.22, 53).color
        let ember = OKLCH(0.49, 0.20, 26).color.copy(alpha: 0.92)!
        tint(layers.halo, frames.map {
            [gold, amber, ember, $0[1].copy(alpha: 0.51)!, $0[2].copy(alpha: 0.19)!, $0[2].copy(alpha: 0)!]
        })
    }

    private func scheduleMotion() {
        // Changing a frame-rate preference keeps the original motion clock.
        // Convergence gets its own origin at key release to avoid a jump.
        let moving = !environment.reduceMotion
        let detailed = moving && !environment.lowPower && !environment.reduceTransparency
        scheduleBreathing(moving: moving)
        let breath = 3.2 + 0.45 * sin(seed)
        for edge in [layers.mask, layers.rim] {
            loop(edge, "path", DropletGeometry.contours, breath, enabled: moving)
        }
        loop(layers.wave, "path", DropletGeometry.waves, 1.85 + 0.34 * cos(seed), enabled: moving)
        loop(layers.wave, "fillColor", layers.warmCurrent, 3.1 + 0.4 * cos(seed), enabled: moving)
        loop(layers.current, "path", DropletGeometry.waves, 2.47 + 0.35 * sin(seed), enabled: detailed)
        loop(layers.current, "fillColor", layers.coolCurrent, 4.7 + 0.6 * sin(seed), enabled: detailed)
        loop(layers.swirl, "transform.rotation.z", [0.0, 2 * Double.pi], 5.4 + cos(seed), enabled: detailed)
        loop(layers.flames, "path", DropletGeometry.flames, 2.4 + 0.32 * sin(seed), enabled: moving)
        loop(layers.sparks, "path", DropletGeometry.flames, 1.78 + 0.26 * cos(seed), enabled: detailed)
        loop(layers.arcs, "path", DropletGeometry.prominences, 4.3 + 0.56 * cos(seed), enabled: detailed)
        loop(layers.activeRegions, "path", DropletGeometry.activeRegions, 7.3 + sin(seed), enabled: detailed)
        loop(layers.wisps, "transform.rotation.z", [-0.16, 0.14, -0.07, 0.06, -0.16],
             7.4 + cos(seed), enabled: detailed)
        let start = [CGPoint(x: 0.05, y: 0.85), CGPoint(x: 0.02, y: 0.4), CGPoint(x: 0.16, y: 0.72)]
        let end = [CGPoint(x: 0.95, y: 0.15), CGPoint(x: 0.84, y: 0.5), CGPoint(x: 1, y: 0.69)]
        loop(layers.color, "startPoint", start + [start[0]], 6.7 + sin(seed), enabled: detailed)
        loop(layers.color, "endPoint", end + [end[0]], 8.3 + cos(seed), enabled: detailed)
        let flow = phase == .processing && moving
        let stops = [[0, 0.5, 1], [0.18, 0.52, 0.82], [0.37, 0.5, 0.63], [0.12, 0.48, 0.88], [0, 0.5, 1]]
        loop(layers.color, "locations", stops, 1.7, enabled: flow, origin: processingStart)
        loop(layers.heart, "opacity", [0.0, 0.12, 0.34, 0.12, 0.0], 1.7, enabled: flow, origin: processingStart)
        layers.heart.opacity = phase == .processing && !moving ? 0.45 : 0
    }

    /// Energy starts at the heart, reaches the liquid boundary and only
    /// then blooms into the surrounding light. The independent orbits keep
    /// the two currents crossing even when the microphone is silent.
    private func scheduleBreathing(moving: Bool) {
        let period = 2.38 + 0.38 * sin(seed * 1.3)
        let origin = start - seed - 1
        loop(layers.core, "transform.scale", [0.54, 1.42, 0.54], period,
             enabled: moving, origin: origin)
        for layer in [layers.liquid, layers.rim] {
            loop(layer, "transform.scale", [0.96, 1.04, 0.96], period,
                 enabled: moving, origin: origin + 0.16)
        }
        // Keep the glow beyond the flame tips even at the low point of the pulse.
        loop(layers.halo, "transform.scale", [0.84, 1.0, 0.84], period,
             enabled: moving && !layers.halo.isHidden, origin: origin + 0.31)
        let orbit = (0...20).map { i in
            let t = Double(i) * .pi / 10
            return CGPoint(x: 48 + 3.8 * sin(t), y: 48 + 3.3 * sin(2 * t + seed))
        }
        loop(layers.core, "position", orbit, 3.7 + 0.57 * cos(seed), enabled: moving)
    }

    private func loop(_ layer: CALayer, _ key: String, _ values: [Any], _ duration: Double, enabled: Bool,
                      origin: CFTimeInterval? = nil) {
        guard enabled else {
            layer.removeAnimation(forKey: key)
            return
        }
        sequence(layer, key, values, duration, repeatFrom: origin ?? (start - seed), adaptive: phase == .speaking)
    }

    private func sequence(_ layer: CALayer, _ key: String, _ values: [Any], _ duration: Double,
                          repeatFrom: CFTimeInterval? = nil, adaptive: Bool = true) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = duration
        animation.preferredFrameRateRange = environment.frameRate(adaptive: adaptive)
        // Ease at the turning points, never at every sample of a flowing path.
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        if key == "transform.scale", repeatFrom != nil {
            animation.keyTimes = [0, 0.42, 1]
            animation.timingFunctions = [ease, ease]
        } else if key == "startPoint" || key == "endPoint" || key == "fillColor"
                    || (key == "transform.rotation.z" && values.count > 2) {
            animation.timingFunctions = Array(repeating: ease, count: values.count - 1)
        } else if key == "opacity" || key == "locations" || key == "transform.scale" {
            animation.timingFunction = ease
        }
        if let repeatFrom {
            animation.beginTime = repeatFrom
            animation.repeatCount = .infinity
        }
        layer.add(animation, forKey: key)
    }

    private func transaction(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }
}
