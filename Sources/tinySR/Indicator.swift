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
    private var pending: Task<Void, Never>?
    private var interruption: NSView?
    private var warningText: String?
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

    func update(_ levels: SpeechLevels, insertionStopped: Bool = false, remaining: Int? = nil) {
        renderer.update(levels)
        let message = insertionStopped ? "Insertion paused" : remaining.map { "\($0) seconds left" }
        guard let message else {
            if interruption != nil {
                clearInterruption()
                panel.setAccessibilityLabel("Recording")
            }
            return
        }
        guard phase.recording, message != warningText else { return }
        clearInterruption()
        warningText = message
        let warning = NoticeView.make(message, symbol: insertionStopped ? "text.cursor" : "clock", color: .systemOrange,
                                      maxWidth: DropletView.size.width)
        let gap: CGFloat = 4
        warning.setFrameOrigin(NSPoint(x: (DropletView.size.width - warning.frame.width) / 2,
                                       y: DropletView.size.height + gap))
        var frame = panel.frame
        frame.size.height += warning.frame.height + gap
        panel.setFrame(frame, display: true)
        surface.addSubview(warning)
        interruption = warning
        panel.setAccessibilityLabel("Recording · " + message)
    }

    private func clearInterruption() {
        guard let interruption else { return }
        interruption.removeFromSuperview()
        self.interruption = nil
        warningText = nil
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
        let notice = NoticeView.make(text, symbol: symbol, color: color)
        position(notice, size: notice.frame.size)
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
        let origin = NSPoint(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + max(12, 57 - size.height / 2))
        panel.hasShadow = view !== surface
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        if panel.contentView !== view { panel.contentView = view }
    }
}
