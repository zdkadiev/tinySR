import AppKit

/// Never takes focus away from the editor receiving the transcription.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DropletView: NSView {
    static let size = NSSize(width: 218, height: 114)
    let renderer = DropletRenderer()
    var onEnvironmentChange: (() -> Void)?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        renderer.root.position = CGPoint(x: bounds.midX, y: bounds.midY)
        layer?.addSublayer(renderer.root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEnvironmentChange?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if renderer.phase != .hidden { renderer.setScale(window?.backingScaleFactor ?? 1) }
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
    private var interruption: NSTextField?
    private var completionSound: NSSound?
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
        panel.ignoresMouseEvents = true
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

    func recording(preparing: Bool = false) {
        pending?.cancel()
        clearInterruption()
        completionSound?.stop()
        panel.setAccessibilityLabel(preparing ? "Starting microphone" : "Recording")
        position(surface, size: DropletView.size)
        let environment = currentEnvironment()
        renderer.setScale(panel.backingScaleFactor)
        renderer.activate(in: environment, preparing: preparing)
        panel.orderFrontRegardless()
        // Refill the 24-second color sequence well before it runs out.
        pending = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(18)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    func ready() {
        guard phase == .starting else { return }
        panel.setAccessibilityLabel("Recording")
        renderer.ready()
    }

    func update(_ levels: SpeechLevels, insertionStopped: Bool = false) {
        renderer.update(levels)
        guard insertionStopped, phase.recording, interruption == nil else { return }
        let warning = NSTextField(labelWithString: "Insertion stopped")
        warning.textColor = .systemOrange
        warning.backgroundColor = .black
        warning.drawsBackground = true
        warning.alignment = .center
        let width = ceil(warning.intrinsicContentSize.width) + 18
        warning.frame = NSRect(x: (surface.bounds.width - width) / 2, y: surface.bounds.height + 2,
                               width: width, height: 19)
        var frame = panel.frame
        frame.size.height += 24
        panel.setFrame(frame, display: true)
        surface.addSubview(warning)
        interruption = warning
        panel.setAccessibilityLabel("Recording · Insertion stopped")
    }

    private func clearInterruption() {
        guard let interruption else { return }
        interruption.removeFromSuperview()
        self.interruption = nil
        var frame = panel.frame
        frame.size = DropletView.size
        panel.setFrame(frame, display: false)
    }

    func processing() {
        guard phase.recording else { return }
        clearInterruption()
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
        guard phase.active else { return }
        clearInterruption()
        dismiss(after: renderer.finish(success: false))
    }

    func show(_ text: String, symbol: String, color: NSColor = .systemMint, duration: Duration = .seconds(2)) {
        hide()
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
        clearInterruption()
        renderer.stop()
        completionSound?.stop()
        panel.orderOut(nil)
    }

    private func dismiss(after duration: Duration, copied: Bool = false) {
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled else { return }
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
        guard phase.active else { return }
        let environment = currentEnvironment()
        renderer.refresh(environment)
    }

    private func position(_ view: NSView, size: NSSize) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = NSPoint(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 57 - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        if panel.contentView !== view { panel.contentView = view }
    }
}
