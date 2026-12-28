import AppKit

/// Never takes focus away from the editor receiving the transcription.
@MainActor
final class Indicator {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let waveform = Waveform()
    private let glyph = NSImageView()
    private let cancel = NSButton()
    private var dismissal: Task<Void, Never>?
    var onCancel: (() -> Void)?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false

        let plate = NSView()
        plate.wantsLayer = true
        plate.layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.085, blue: 0.115, alpha: 0.97).cgColor
        plate.layer?.cornerRadius = 21
        plate.layer?.borderWidth = 0.5
        plate.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        panel.contentView = plate
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        cancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel recording")
        cancel.isBordered = false
        cancel.target = self
        cancel.action = #selector(cancelTapped)
        cancel.toolTip = "Discard recording"
        cancel.contentTintColor = .lightGray
        for item in [glyph, waveform, label, cancel] { plate.addSubview(item) }
    }

    func recording() {
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.stringValue = "0:00"
        glyph.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Recording")
        glyph.contentTintColor = .systemRed
        waveform.reset()
        present(width: 188, listening: true)
        glyph.frame = NSRect(x: 16, y: 15, width: 12, height: 12)
        waveform.frame = NSRect(x: 39, y: 7, width: 57, height: 28)
        label.frame = NSRect(x: 105, y: 12, width: 43, height: 18)
        cancel.frame = NSRect(x: 151, y: 10, width: 23, height: 22)
    }

    func update(rms: Float, seconds: Int) {
        waveform.push(rms)
        let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
        if label.stringValue != time { label.stringValue = time }
    }

    func show(_ text: String, symbol: String, color: NSColor = .systemMint, duration: Duration? = .seconds(2)) {
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.stringValue = text
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        glyph.contentTintColor = color
        let width = min(max(128, ceil(label.intrinsicContentSize.width) + 60), 430)
        present(width: width, listening: false)
        glyph.frame = NSRect(x: 15, y: 11, width: 19, height: 20)
        label.frame = NSRect(x: 42, y: 12, width: width - 58, height: 18)
        if let duration {
            dismissal = Task { [weak self] in
                do { try await Task.sleep(for: duration) } catch { return }
                self?.hide()
            }
        }
    }

    func hide() {
        dismissal?.cancel()
        panel.orderOut(nil)
    }

    private func present(width: CGFloat, listening: Bool) {
        dismissal?.cancel()
        waveform.isHidden = !listening
        cancel.isHidden = !listening
        panel.ignoresMouseEvents = !listening
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let rect = NSRect(x: (frame.midX - width / 2).rounded(), y: frame.minY + 36, width: width, height: 42)
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
    }

    @objc private func cancelTapped() { onCancel?() }
}

private final class Waveform: NSView {
    private var levels = [CGFloat](repeating: 0, count: 15)

    func reset() { levels = Array(repeating: 0, count: 15) }

    func push(_ rms: Float) {
        levels.removeFirst()
        let decibels = 20 * log10(max(0.0001, rms))
        levels.append(CGFloat(min(1, max(0, (decibels + 54) / 43))))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.4, green: 0.92, blue: 0.83, alpha: 1).setFill()
        for (index, level) in levels.enumerated() {
            let height = 3 + round(level * 22)
            let rect = NSRect(x: CGFloat(index * 4), y: bounds.midY - height / 2, width: 2, height: height)
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        }
    }
}
