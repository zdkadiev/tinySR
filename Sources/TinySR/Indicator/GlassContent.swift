import AppKit

/// The panel and the alerts each have a single glass surface, right against the desktop.
@MainActor
final class GlassContent: NSView {
    private let radius: CGFloat

    init(size: NSSize, radius: CGFloat) {
        self.radius = radius
        super.init(frame: NSRect(origin: .zero, size: size))
        autoresizingMask = [.width, .height]
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateContrast),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func wrapInGlass() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .clear
            glass.cornerRadius = radius
            glass.contentView = self
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: bounds)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        effect.addSubview(self)
        return effect
    }

    @objc private func updateContrast() { needsDisplay = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateContrast()
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let workspace = NSWorkspace.shared
        if workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast {
            NSColor.textBackgroundColor.withAlphaComponent(1).setFill()
            shape.fill()
            return
        }

        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            // Clear glass can sit above either a blank page or a busy editor.
            // Match the contrast layer to the labels' actual appearance.
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let base: NSColor = dark ? .black : .white
            let wash = NSGradient(starting: base.withAlphaComponent(dark ? 0.56 : 0.59),
                                  ending: base.withAlphaComponent(dark ? 0.64 : 0.50))
            wash?.draw(in: shape, angle: -70)
        }
        #endif
    }
}
