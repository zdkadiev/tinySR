import AppKit

/// Leave the native material visible unless the user needs a solid reading surface.
@MainActor
final class ReadableContentView: NSView {
    private let radius: CGFloat

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateContrast),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func updateContrast() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let workspace = NSWorkspace.shared
        guard workspace.accessibilityDisplayShouldReduceTransparency
                || workspace.accessibilityDisplayShouldIncreaseContrast else { return }
        NSColor.textBackgroundColor.withAlphaComponent(1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// A noninteractive message, shared by the standalone panel and the in-recording warning.
@MainActor
enum NoticeView {
    static func make(_ text: String, symbol: String, color: NSColor, maxWidth: CGFloat = 430) -> NSView {
        let inset: CGFloat = 17
        let iconWidth: CGFloat = 20
        let gap: CGFloat = 9
        let available = maxWidth - inset * 2 - iconWidth - gap
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = available - 4
        let textSize = label.intrinsicContentSize
        let width = min(available, ceil(textSize.width) + 4)
        let height = ceil(textSize.height)
        let size = NSSize(width: width + inset * 2 + iconWidth + gap, height: max(44, height + 22))
        let radius = min(size.height / 2, 22)
        let content = ReadableContentView(radius: radius)
        content.frame = NSRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        let glyph = NSImageView(frame: NSRect(x: inset, y: (size.height - iconWidth) / 2,
                                               width: iconWidth, height: iconWidth))
        glyph.image = image
        glyph.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        glyph.contentTintColor = color
        label.frame = NSRect(x: inset + iconWidth + gap, y: floor((size.height - height) / 2),
                             width: width, height: height)
        content.addSubview(glyph)
        content.addSubview(label)

        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: content.frame)
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = content
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: content.frame)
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
