import AppKit

private final class Controls: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@main @MainActor
private final class Preview: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private enum Stage: Int { case listen, speak, process, success, cancel }
    private let names = ["Morning", "Day", "Afternoon", "Evening", "Night"]
    private let hours = [7.0, 12, 16, 20, 2]
    private let indicator = Indicator()
    private let once = CommandLine.arguments.dropFirst().contains("--once")
    private let window = Controls(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
    private lazy var palette = NSSegmentedControl(labels: names, trackingMode: .selectOne, target: self,
                                                  action: #selector(changeEnvironment))
    private lazy var stages = NSSegmentedControl(labels: ["Listen", "Speak", "Process", "Success"],
                                                trackingMode: .selectOne, target: self, action: #selector(selectStage))
    private let dark = NSButton()
    private let power = NSButton()
    private let motion = NSButton()
    private let sound = NSButton()
    private let play = NSButton()
    private var playback: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let preview = Preview()
        app.delegate = preview
        withExtendedLifetime(preview) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "TinySR · Living Sun"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.level = .floating
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        for group in [palette, stages] {
            group.segmentDistribution = .fillEqually
            stack.addArrangedSubview(group)
            group.widthAnchor.constraint(equalToConstant: 440).isActive = true
        }
        let options = NSStackView()
        options.spacing = 12
        for (button, title) in [(play, "Cycle"), (dark, "Dark"), (power, "Low power"),
                                (motion, "Reduce motion"), (sound, "Sound")] {
            button.setButtonType(.switch)
            button.title = title
            button.controlSize = .small
            button.target = self
            button.action = button == play ? #selector(toggleCycle) : #selector(changeEnvironment)
            options.addArrangedSubview(button)
        }
        stack.addArrangedSubview(options)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: (frame.midX - window.frame.width / 2).rounded(), y: frame.minY + 126))
        }
        if !once { window.orderFrontRegardless() }
        motion.state = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .on : .off
        palette.selectedSegment = 0
        play.state = .on
        toggleCycle()
    }

    @objc private func changeEnvironment() {
        var scene = DropletEnvironment.current(screen: window.screen, appearance: window.effectiveAppearance)
        scene.hour = hours[palette.selectedSegment]
        scene.dark = dark.state == .on
        scene.lowPower = power.state == .on
        scene.reduceMotion = motion.state == .on
        window.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
        indicator.environmentOverride = scene
    }

    @objc private func toggleCycle() {
        guard play.state == .on else { manual(.listen); return }
        playback?.cancel()
        playback = Task {
            do {
                let first = palette.selectedSegment
                repeat {
                    // One uninterrupted orbit. Scene changes never restart the clock.
                    for offset in names.indices {
                        let index = (first + offset) % names.count
                        palette.selectedSegment = index
                        dark.state = index >= 3 ? .on : .off
                        power.state = index == 2 ? .on : .off
                        changeEnvironment()
                        print("Previewing \(names[index]) · \(dark.state == .on ? "dark" : "light") · \(power.state == .on ? "low power" : "normal")")
                        if offset == 0 {
                            indicator.recording(preparing: true)
                            try await Task.sleep(for: .milliseconds(300))
                            indicator.ready()
                        }
                        show(.listen)
                        try await speak(for: 2.5, silent: true)
                        try await speak(for: 9.5)
                    }
                    show(.process)
                    try await Task.sleep(for: .seconds(1.4))
                    show(.success)
                    try await Task.sleep(for: .seconds(1.05))
                    begin()
                    try await Task.sleep(for: .seconds(1.5))
                    show(.cancel)
                    try await Task.sleep(for: .seconds(0.7))
                } while !once
                NSApp.terminate(nil)
            } catch { /* A manual selection replaced playback. */ }
        }
    }

    @objc private func selectStage() {
        if let stage = Stage(rawValue: stages.selectedSegment) { manual(stage) }
    }

    private func manual(_ stage: Stage) {
        playback?.cancel()
        play.state = .off
        if !indicator.phase.recording && !(stage == .success && indicator.phase == .processing) { begin() }
        show(stage)
        if stage == .speak || stage == .listen {
            playback = Task { try? await speak(for: .infinity, silent: stage == .listen) }
        }
    }

    private func begin() {
        indicator.recording()
        show(.listen)
    }

    private func show(_ stage: Stage) {
        stages.selectedSegment = stage == .cancel ? -1 : stage.rawValue
        switch stage {
        case .listen: indicator.update(.silence)
        case .speak: break
        case .process: indicator.processing()
        case .success:
            indicator.processing()
            indicator.success(sound: sound.state == .on)
        case .cancel: indicator.cancel()
        }
    }

    private func speak(for duration: Double, silent: Bool = false) async throws {
        if !silent { show(.speak) }
        let origin = CACurrentMediaTime()
        while CACurrentMediaTime() - origin < duration {
            try Task.checkCancellation()
            let now = CACurrentMediaTime()
            let levels = silent ? SpeechLevels.silence : SimulatedSpeech.sample(at: now - origin)
            indicator.update(levels)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        playback?.cancel()
        indicator.hide()
    }
}
