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
    let swirl = CAGradientLayer()
    let wave = CAShapeLayer()
    let current = CAShapeLayer()
    let surface = CALayer()
    let activeRegions = CAShapeLayer()
    let limb = CAGradientLayer()
    let core = CAGradientLayer()
    let heart = CAGradientLayer()
    let rim = CAShapeLayer()
    let clock = OrbitClock()
    let coolCurrent: [CGColor]
    let warmCurrent: [CGColor]

    init() {
        let cyan = OKLCH(0.87, 0.18, 194).color.copy(alpha: 0.72)!
        let iris = OKLCH(0.70, 0.23, 292).color.copy(alpha: 0.8)!
        let pink = OKLCH(0.70, 0.27, 351).color.copy(alpha: 0.74)!
        let amber = OKLCH(0.87, 0.19, 84).color.copy(alpha: 0.78)!
        let ice = NSColor.white.withAlphaComponent(0.65).cgColor
        coolCurrent = [cyan, ice, iris, cyan]
        warmCurrent = [pink, amber, ice, pink]
        let bounds = DropletGeometry.bounds
        root.bounds = bounds
        root.isHidden = true
        body.frame = bounds
        root.addSublayer(body)
        // Keep the planet round and its clock independent of speech deformation.
        root.addSublayer(clock.planet)
        for layer in [halo, corona, liquid, rim, heart] {
            layer.frame = bounds
            body.addSublayer(layer)
        }
        for layer in [fire, arcs, sparks, wisps] {
            layer.frame = bounds
            corona.addSublayer(layer)
        }
        for layer in [color, swirl, surface, activeRegions, current, wave, core, limb] {
            layer.frame = bounds
            liquid.addSublayer(layer)
        }
        for layer in [halo, fire, core, heart, limb] {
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
                       NSColor(srgbRed: 1, green: 0.08, blue: 0.16, alpha: 0.54).cgColor,
                       orange.withAlphaComponent(0).cgColor]
        fire.locations = [0, 0.36, 0.435, 0.5, 0.57, 0.68]
        arcs.path = DropletGeometry.prominences[0]
        arcs.fillColor = gold.withAlphaComponent(0.75).cgColor
        sparks.path = DropletGeometry.flames[7]
        sparks.fillColor = lemon.withAlphaComponent(0.54).cgColor
        sparks.setAffineTransform(CGAffineTransform(rotationAngle: 0.46).scaledBy(x: 0.84, y: 0.84))

        wisps.contents = Plasma.corona
        mask.frame = bounds
        liquid.mask = mask
        mask.path = DropletGeometry.contours[0]
        rim.path = mask.path
        rim.fillColor = nil
        color.frame = DropletGeometry.disk.insetBy(dx: -4, dy: -4)
        color.startPoint = CGPoint(x: 0.05, y: 0.85)
        color.endPoint = CGPoint(x: 0.95, y: 0.15)
        color.locations = [0, 0.5, 1]
        swirl.type = .conic
        swirl.frame = color.frame
        swirl.startPoint = CGPoint(x: 0.5, y: 0.5)
        swirl.endPoint = CGPoint(x: 1, y: 0.5)
        swirl.opacity = 0.84
        surface.frame = DropletGeometry.disk.insetBy(dx: -2, dy: -2)
        surface.contents = Plasma.surface
        surface.opacity = 0.33
        activeRegions.path = DropletGeometry.activeRegions[0]
        activeRegions.fillColor = lemon.withAlphaComponent(0.47).cgColor
        activeRegions.setAffineTransform(CGAffineTransform(rotationAngle: 0.26))
        limb.frame = surface.frame
        limb.colors = [white.withAlphaComponent(0.09).cgColor, white.withAlphaComponent(0).cgColor,
                       orange.withAlphaComponent(0.16).cgColor,
                       NSColor(srgbRed: 0.48, green: 0.04, blue: 0.09, alpha: 0.44).cgColor,
                       lemon.withAlphaComponent(0.9).cgColor]
        limb.locations = [0, 0.54, 0.74, 0.89, 1]
        current.path = DropletGeometry.waves[4]
        current.fillColor = coolCurrent[0]
        current.strokeColor = white.withAlphaComponent(0.55).cgColor
        current.lineWidth = 0.42
        current.setAffineTransform(CGAffineTransform(rotationAngle: -0.75))
        wave.path = DropletGeometry.waves[0]
        wave.fillColor = warmCurrent[0]
        wave.strokeColor = white.withAlphaComponent(0.64).cgColor
        wave.lineWidth = 0.36
        core.frame = DropletGeometry.disk
        core.colors = [white.cgColor, white.withAlphaComponent(0.98).cgColor,
                       lemon.withAlphaComponent(0.88).cgColor, gold.withAlphaComponent(0.33).cgColor,
                       orange.withAlphaComponent(0).cgColor]
        core.locations = [0, 0.16, 0.37, 0.73, 1]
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
        current.isHidden = simple
        swirl.isHidden = simple
        surface.isHidden = simple
        activeRegions.isHidden = simple
        wisps.isHidden = simple
        rim.strokeColor = environment.increaseContrast && !environment.dark
            ? NSColor.black.cgColor : NSColor(srgbRed: 1, green: 0.98, blue: 0.73, alpha: 0.92).cgColor
        rim.lineWidth = environment.increaseContrast ? 1.5 : 0.55
    }

    func setScale(_ scale: CGFloat) {
        clock.setScale(scale)
        for layer in [mask, wave, current, flames, arcs, sparks, rim, activeRegions] { layer.contentsScale = scale }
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
