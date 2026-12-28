import AppKit
import QuartzCore

/// Unflipped, in points. Separate the entrance/exit transform from the audio
/// transform so the first syllable never interrupts the activation spring.
@MainActor
struct DropletLayers {
    let root = CALayer()
    let body = CALayer()
    let halo = CAGradientLayer()
    let corona = CALayer()
    let fire = CAGradientLayer()
    let flames = CAShapeLayer()
    let arcs = CAShapeLayer()
    let sparks = CAShapeLayer()
    let wisps = CALayer()
    let liquid = CALayer()
    let mask = CAShapeLayer()
    let color = CAGradientLayer()
    let wave = CAShapeLayer()
    let surface = CALayer()
    let core = CAGradientLayer()
    let heart = CAGradientLayer()
    let rim = CAShapeLayer()

    init() {
        let bounds = DropletGeometry.bounds
        root.bounds = bounds
        root.isHidden = true
        body.frame = bounds
        root.addSublayer(body)
        for layer in [halo, corona, liquid, rim, heart] {
            layer.frame = bounds
            body.addSublayer(layer)
        }
        for layer in [fire, arcs, sparks, wisps] {
            layer.frame = bounds
            corona.addSublayer(layer)
        }
        for layer in [color, surface, wave, core] {
            layer.frame = bounds
            liquid.addSublayer(layer)
        }
        for layer in [halo, fire, core, heart] {
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
        }
        let white = NSColor.white
        let lemon = NSColor(srgbRed: 1, green: 0.96, blue: 0.62, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.72, blue: 0.08, alpha: 1)
        let orange = NSColor(srgbRed: 1, green: 0.29, blue: 0.018, alpha: 1)
        halo.locations = [0, 0.39, 0.59, 0.82, 1]
        flames.frame = bounds
        flames.path = DropletGeometry.flames[0]
        fire.mask = flames
        fire.colors = [white.cgColor, lemon.cgColor, gold.cgColor, orange.cgColor,
                       orange.withAlphaComponent(0.0).cgColor]
        fire.locations = [0, 0.36, 0.435, 0.495, 0.63]
        arcs.path = DropletGeometry.prominences[0]
        arcs.fillColor = nil
        arcs.lineWidth = 0.42
        arcs.strokeColor = lemon.withAlphaComponent(0.42).cgColor
        sparks.path = DropletGeometry.flames[7]
        sparks.fillColor = lemon.withAlphaComponent(0.54).cgColor
        sparks.setAffineTransform(CGAffineTransform(rotationAngle: 0.46).scaledBy(x: 0.84, y: 0.84))

        wisps.contents = Plasma.corona
        mask.frame = bounds
        liquid.mask = mask
        mask.path = DropletGeometry.contours[0]
        rim.path = mask.path
        rim.fillColor = nil
        color.frame = DropletGeometry.disk.insetBy(dx: -2, dy: -2)
        color.startPoint = CGPoint(x: 0.05, y: 0.85)
        color.endPoint = CGPoint(x: 0.95, y: 0.15)
        color.locations = [0, 0.5, 1]
        surface.frame = color.frame
        surface.contents = Plasma.surface
        surface.opacity = 0.72
        wave.path = DropletGeometry.waves[0]
        wave.fillColor = lemon.withAlphaComponent(0.4).cgColor
        wave.strokeColor = white.withAlphaComponent(0.48).cgColor
        wave.lineWidth = 0.42
        core.colors = [white.cgColor, lemon.cgColor, gold.withAlphaComponent(0.89).cgColor,
                       orange.withAlphaComponent(0.23).cgColor, gold.withAlphaComponent(0.64).cgColor,
                       lemon.cgColor]
        core.locations = [0, 0.12, 0.235, 0.33, 0.38, 0.43]
        heart.colors = [white.cgColor, lemon.withAlphaComponent(0.9).cgColor,
                        gold.withAlphaComponent(0.42).cgColor, orange.withAlphaComponent(0).cgColor]
        heart.locations = [0, 0.29, 0.55, 1]
        heart.opacity = 0
    }

    func apply(_ environment: DropletEnvironment) {
        let solid = environment.reduceTransparency || environment.increaseContrast
        let simple = environment.lowPower || environment.reduceTransparency
        liquid.opacity = solid ? 1 : 0.97
        halo.isHidden = solid
        arcs.isHidden = simple
        sparks.isHidden = simple
        surface.isHidden = simple
        wisps.isHidden = simple
        rim.strokeColor = environment.increaseContrast && !environment.dark
            ? NSColor.black.cgColor : NSColor(srgbRed: 1, green: 0.98, blue: 0.73, alpha: 0.92).cgColor
        rim.lineWidth = environment.increaseContrast ? 1.5 : 0.75
    }

    func setScale(_ scale: CGFloat) {
        for layer in [mask, wave, flames, arcs, sparks, rim] { layer.contentsScale = scale }
    }

    func removeAnimations() {
        func clear(_ layer: CALayer) {
            layer.removeAllAnimations()
            layer.mask?.removeAllAnimations()
            layer.sublayers?.forEach(clear)
        }
        clear(root)
    }
}
