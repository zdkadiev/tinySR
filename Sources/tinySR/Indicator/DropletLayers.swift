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
    let surface = Photosphere()
    let activeRegions = CAShapeLayer()
    let limb = CAGradientLayer()
    let core = CAGradientLayer()
    let heart = CAGradientLayer()
    let rim = CAShapeLayer()
    let clock = OrbitClock()
    let rocket = Rocket()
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
        root.addSublayer(clock.dust)
        root.addSublayer(clock.planet)
        clock.planet.addSublayer(rocket.layer)
        for layer in [halo, corona, liquid, rim, heart] {
            layer.frame = bounds
            body.addSublayer(layer)
        }
        for layer in [fire, arcs, sparks, wisps] {
            layer.frame = bounds
            corona.addSublayer(layer)
        }
        for layer in [color, swirl, activeRegions, current, wave, core, limb] {
            layer.frame = bounds
            liquid.addSublayer(layer)
        }
        liquid.insertSublayer(surface.layer, above: swirl)
        for layer in [halo, fire, core, heart, limb] {
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
        }
        let lemon = NSColor(srgbRed: 1, green: 0.96, blue: 0.62, alpha: 1)
        let gold = NSColor(srgbRed: 1, green: 0.72, blue: 0.08, alpha: 1)
        let orange = NSColor(srgbRed: 1, green: 0.29, blue: 0.018, alpha: 1)
        halo.locations = [0, 0.41, 0.52, 0.70, 0.85, 1]
        flames.frame = bounds
        flames.path = DropletGeometry.flames[0]
        fire.mask = flames
        fire.colors = [gold.cgColor, lemon.cgColor, gold.cgColor, orange.cgColor,
                       NSColor(srgbRed: 1, green: 0.09, blue: 0.02, alpha: 0.6).cgColor,
                       orange.withAlphaComponent(0).cgColor]
        fire.locations = [0, 0.38, 0.47, 0.54, 0.65, 0.8]
        arcs.path = DropletGeometry.prominences[0]
        arcs.fillColor = gold.withAlphaComponent(0.75).cgColor
        sparks.path = DropletGeometry.flames[7]
        sparks.fillColor = lemon.withAlphaComponent(0.34).cgColor
        sparks.setAffineTransform(CGAffineTransform(rotationAngle: 0.46).scaledBy(x: 0.9, y: 0.9))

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
        surface.layer.opacity = 0.93
        activeRegions.path = DropletGeometry.activeRegions[0]
        activeRegions.fillColor = NSColor(srgbRed: 0.6, green: 0.065, blue: 0, alpha: 0.46).cgColor
        activeRegions.setAffineTransform(CGAffineTransform(rotationAngle: 0.26))
        limb.frame = surface.layer.frame
        limb.colors = [orange.withAlphaComponent(0).cgColor, orange.withAlphaComponent(0).cgColor,
                       NSColor(srgbRed: 0.74, green: 0.075, blue: 0.01, alpha: 0.34).cgColor,
                       gold.withAlphaComponent(0.48).cgColor]
        limb.locations = [0, 0.67, 0.88, 0.98]
        current.path = DropletGeometry.waves[4]
        current.fillColor = coolCurrent[0]
        current.opacity = 0.18
        current.setAffineTransform(CGAffineTransform(rotationAngle: -0.75))
        wave.path = DropletGeometry.waves[0]
        wave.fillColor = warmCurrent[0]
        wave.opacity = 0.22
        core.frame = DropletGeometry.disk
        core.colors = [lemon.withAlphaComponent(0.48).cgColor, gold.withAlphaComponent(0.26).cgColor,
                       orange.withAlphaComponent(0).cgColor]
        core.locations = [0, 0.46, 1]
        heart.colors = [lemon.withAlphaComponent(0.7).cgColor, gold.withAlphaComponent(0.58).cgColor,
                        orange.withAlphaComponent(0.3).cgColor, orange.withAlphaComponent(0).cgColor]
        heart.locations = [0, 0.35, 0.58, 1]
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
        activeRegions.isHidden = simple
        wisps.isHidden = environment.reduceTransparency
        rim.isHidden = !environment.increaseContrast
        rim.strokeColor = environment.dark ? NSColor.white.cgColor : NSColor.black.cgColor
        rim.lineWidth = 1.5
    }

    func setScale(_ scale: CGFloat) {
        clock.setScale(scale)
        rocket.setScale(scale)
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
