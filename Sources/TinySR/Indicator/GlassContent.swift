import AppKit

/// The panel and the alerts each have a single glass surface, right against the desktop.
@MainActor
enum GlassContent {
    static func wrap(_ content: NSView, radius: CGFloat) -> NSView {
        content.autoresizingMask = [.width, .height]
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: content.bounds)
            // Let AppKit adjust contrast for text over arbitrary editor backgrounds.
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = content
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: content.bounds)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        effect.addSubview(content)
        return effect
    }
}
