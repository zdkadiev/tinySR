import AppKit

/// Never takes focus away from the editor receiving the transcription.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class CancelButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class DropletView: NSView {
    static let size = NSSize(width: 218, height: 108)
    let renderer = DropletRenderer()
    let elapsed = NSTextField(labelWithString: "0:00")
    let cancel = CancelButton()
    private let controls = NSView()
    private let badges = CAShapeLayer()
    var onEnvironmentChange: (() -> Void)?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        controls.frame = bounds.insetBy(dx: 4, dy: (bounds.height - 34) / 2)
        controls.wantsLayer = true
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(x: 0, y: 3, width: 50, height: 28), cornerWidth: 14, cornerHeight: 14)
        path.addEllipse(in: CGRect(x: 178, y: 3, width: 28, height: 28))
        badges.frame = controls.bounds
        badges.path = path
        badges.lineWidth = 0.5
        controls.layer?.addSublayer(badges)
        controls.isHidden = true
        addSubview(controls)

        elapsed.frame = NSRect(x: 3, y: 8, width: 44, height: 18)
        elapsed.alignment = .center
        elapsed.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        controls.addSubview(elapsed)
        cancel.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel recording")
        cancel.setAccessibilityLabel("Cancel recording")
        cancel.isBordered = false
        cancel.refusesFirstResponder = true
        cancel.toolTip = "Discard recording"
        cancel.frame = NSRect(x: 178, y: 3, width: 28, height: 28)
        controls.addSubview(cancel)

        renderer.root.position = CGPoint(x: bounds.midX, y: bounds.midY)
        controls.layer?.zPosition = 1
        layer?.addSublayer(renderer.root)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ environment: DropletEnvironment) {
        let background: NSColor = environment.dark ? .black : .white
        let text: NSColor = environment.dark ? .white : .black
        let solid = environment.increaseContrast || environment.reduceTransparency
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badges.fillColor = background.withAlphaComponent(solid ? 1 : 0.9).cgColor
        badges.strokeColor = text.withAlphaComponent(environment.increaseContrast ? 1 : 0.18).cgColor
        CATransaction.commit()
        elapsed.textColor = text
        cancel.contentTintColor = text
    }

    func setHovered(_ hovered: Bool) {
        controls.isHidden = !hovered || !renderer.phase.recording
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEnvironmentChange?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        badges.contentsScale = window?.backingScaleFactor ?? 1
        renderer.setScale(window?.backingScaleFactor ?? 1)
    }
}

@MainActor
final class Indicator {
    let panel: NSPanel
    private let surface = DropletView()
    private var renderer: DropletRenderer { surface.renderer }
    var phase: DropletRenderer.Phase { renderer.phase }
    private let notice = NSView()
    private let label = NSTextField(labelWithString: "")
    private let glyph = NSImageView()
    private var pending: Task<Void, Never>?
    private var completionSound: NSSound?
    private var seconds = 0
    var onCancel: (() -> Void)?
    var environmentOverride: DropletEnvironment? { didSet { refresh() } }

    init() {
        panel = FloatingPanel(contentRect: surface.bounds, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.contentView = surface
        surface.cancel.target = self
        surface.cancel.action = #selector(cancelTapped)
        surface.onEnvironmentChange = { [weak self] in self?.refresh() }

        notice.wantsLayer = true
        notice.layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.085, blue: 0.115, alpha: 0.97).cgColor
        notice.layer?.cornerRadius = 21
        notice.layer?.borderWidth = 0.5
        notice.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        notice.addSubview(label)
        notice.addSubview(glyph)
        glyph.frame = NSRect(x: 15, y: 11, width: 19, height: 20)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: .NSProcessInfoPowerStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    func recording() {
        pending?.cancel()
        completionSound?.stop()
        seconds = 0
        surface.elapsed.stringValue = "0:00"
        panel.ignoresMouseEvents = false
        panel.setAccessibilityLabel("Recording")
        position(surface, size: DropletView.size)
        let environment = currentEnvironment()
        surface.apply(environment)
        renderer.setScale(panel.backingScaleFactor)
        renderer.activate(in: environment)
        panel.orderFrontRegardless()
        surface.setHovered(surface.bounds.contains(panel.mouseLocationOutsideOfEventStream))
        // Refill the 24-second color sequence well before it runs out.
        pending = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(18)) } catch { return }
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func update(_ levels: SpeechLevels, seconds: Int) {
        guard phase.recording else { return }
        renderer.update(levels)
        if self.seconds != seconds {
            self.seconds = seconds
            surface.elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
    }

    func processing() {
        guard phase.recording else { return }
        panel.ignoresMouseEvents = true
        surface.setHovered(false)
        panel.setAccessibilityLabel("Transcribing")
        renderer.process()
    }

    func success(sound: Bool, copied: Bool = false) {
        guard phase == .processing else { return }
        let duration = renderer.finish(success: true)
        panel.setAccessibilityLabel("Complete")
        if sound {
            if completionSound == nil { completionSound = NSSound(named: "Pop") }
            completionSound?.volume = 0.14
            completionSound?.play()
        }
        dismiss(after: duration, copied: copied)
    }

    func cancel() {
        guard phase.recording || phase == .processing else { return }
        panel.ignoresMouseEvents = true
        surface.setHovered(false)
        dismiss(after: renderer.finish(success: false))
    }

    func show(_ text: String, symbol: String, color: NSColor = .systemMint, duration: Duration = .seconds(2)) {
        hide()
        panel.ignoresMouseEvents = true
        panel.setAccessibilityLabel(text)
        label.stringValue = text
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        glyph.contentTintColor = color
        let width = min(max(128, ceil(label.intrinsicContentSize.width) + 60), 430)
        label.frame = NSRect(x: 42, y: 12, width: width - 58, height: 18)
        position(notice, size: NSSize(width: width, height: 42))
        panel.orderFrontRegardless()
        dismiss(after: duration)
    }

    func hide() {
        pending?.cancel()
        pending = nil
        renderer.stop()
        surface.setHovered(false)
        completionSound?.stop()
        panel.orderOut(nil)
    }

    private func dismiss(after duration: Duration, copied: Bool = false) {
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            if copied {
                self?.show("Copied · Press ⌘V to paste", symbol: "doc.on.doc")
            } else {
                self?.hide()
            }
        }
    }

    private func currentEnvironment() -> DropletEnvironment {
        var result = environmentOverride ?? .current(screen: panel.screen, appearance: panel.effectiveAppearance)
        if let screen = panel.screen { result.maximumFPS = screen.maximumFramesPerSecond }
        return result
    }

    @objc private func refresh() {
        guard phase.recording || phase == .processing else { return }
        let environment = currentEnvironment()
        surface.apply(environment)
        renderer.refresh(environment)
    }

    private func position(_ view: NSView, size: NSSize) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = NSPoint(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 57 - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        if panel.contentView !== view { panel.contentView = view }
    }

    @objc private func cancelTapped() {
        if phase.recording { onCancel?() }
    }
}
