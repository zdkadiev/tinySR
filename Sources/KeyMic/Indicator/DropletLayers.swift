import AppKit
import QuartzCore

/// Unflipped, in points. Separate the entrance/exit transform from the audio
/// transform so the first syllable never interrupts the activation spring.
@MainActor
struct DropletLayers {
    let root = CALayer()
    let body = CALayer()
    let halo = CAGradientLayer()
    let liquid = CALayer()
    let mask = CAShapeLayer()
    let color = CAGradientLayer()
    let wave = CAShapeLayer()
    let undertow = CAShapeLayer()
    let shade = CAGradientLayer()
    let glint = CAShapeLayer()
    let heart = CAGradientLayer()
    let rim = CAShapeLayer()

    init() {
        let bounds = DropletGeometry.bounds
        root.bounds = bounds
        root.isHidden = true
        body.frame = bounds
        root.addSublayer(body)
        for layer in [halo, liquid, rim] {
            layer.frame = bounds
            body.addSublayer(layer)
        }
        mask.frame = bounds
        liquid.mask = mask
        mask.path = DropletGeometry.contours[0]
        rim.path = mask.path
        rim.fillColor = nil
        for layer in [color, undertow, wave, shade, glint, heart] {
            layer.frame = bounds
            liquid.addSublayer(layer)
        }
        let white = NSColor.white, blue = NSColor(srgbRed: 0.03, green: 0.03, blue: 0.24, alpha: 1)
        func radial(_ layer: CAGradientLayer, _ colors: [NSColor]) {
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.colors = colors.map(\.cgColor)
        }
        halo.frame = bounds.insetBy(dx: -10, dy: -9).offsetBy(dx: 0, dy: -2)
        radial(halo, [blue.withAlphaComponent(0.35), blue.withAlphaComponent(0.2), blue.withAlphaComponent(0)])
        halo.locations = [0, 0.48, 1]
        color.startPoint = CGPoint(x: 0.05, y: 0.85)
        color.endPoint = CGPoint(x: 0.95, y: 0.15)
        color.locations = [0, 0.5, 1]

        wave.path = DropletGeometry.waves[0]
        wave.fillColor = white.withAlphaComponent(0.19).cgColor
        wave.strokeColor = white.withAlphaComponent(0.32).cgColor
        wave.lineWidth = 0.55
        undertow.path = DropletGeometry.waves[5]
        undertow.fillColor = blue.withAlphaComponent(0.26).cgColor
        undertow.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        radial(shade, [white.withAlphaComponent(0.44), white.withAlphaComponent(0),
                       blue.withAlphaComponent(0.22), white.withAlphaComponent(0.57)])
        shade.startPoint = CGPoint(x: 0.44, y: 0.61)
        shade.endPoint = CGPoint(x: 0.93, y: 1.15)
        shade.locations = [0, 0.53, 0.75, 1]

        // Curved upper reflection and a small returning caustic at the lower edge.
        let highlight = CGMutablePath()
        highlight.move(to: CGPoint(x: 12, y: 27))
        highlight.addCurve(to: CGPoint(x: 34, y: 35), control1: CGPoint(x: 14, y: 33),
                           control2: CGPoint(x: 23, y: 38))
        highlight.addCurve(to: CGPoint(x: 12, y: 27), control1: CGPoint(x: 22, y: 35),
                           control2: CGPoint(x: 18, y: 30))
        highlight.addEllipse(in: CGRect(x: 10, y: 23, width: 1.8, height: 2.5))
        highlight.move(to: CGPoint(x: 34, y: 8))
        highlight.addCurve(to: CGPoint(x: 54, y: 19), control1: CGPoint(x: 46, y: 8),
                           control2: CGPoint(x: 53, y: 12))
        highlight.addCurve(to: CGPoint(x: 34, y: 8), control1: CGPoint(x: 50, y: 13),
                           control2: CGPoint(x: 45, y: 10))
        glint.path = highlight
        glint.fillColor = white.cgColor
        radial(heart, [white, white.withAlphaComponent(0.64), white.withAlphaComponent(0)])
        heart.opacity = 0
    }

    func apply(_ environment: DropletEnvironment) {
        let solid = environment.reduceTransparency || environment.increaseContrast
        let simple = environment.lowPower || environment.reduceTransparency
        liquid.opacity = solid ? 1 : 0.93
        halo.isHidden = simple
        undertow.isHidden = simple
        shade.isHidden = simple
        let edge: NSColor = environment.dark ? .white : .black
        rim.strokeColor = environment.increaseContrast ? edge.cgColor
            : NSColor.white.withAlphaComponent(environment.dark ? 0.68 : 0.52).cgColor
        rim.lineWidth = environment.increaseContrast ? 1.5 : 0.7
    }

    func setScale(_ scale: CGFloat) {
        for layer in [mask, wave, undertow, glint, rim] { layer.contentsScale = scale }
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
