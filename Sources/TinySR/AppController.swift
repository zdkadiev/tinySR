import AppKit
import AVFoundation

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let capture: AudioCapture
    private let settings: Preferences
    private let shortcut: GlobalShortcut
    private let microphoneAccess: () -> AVAuthorizationStatus
    private let playCue: (RecordingCue) -> Void
    private let advanced = AdvancedSettings()
    private let popover = NSPopover()
    private lazy var panel = SettingsPanel(settings: settings)
    private let indicator: Indicator
    private var statusItem: NSStatusItem?
    private var gate = ShortcutGate()
    private var awaitingAccessibility = false
    private var lastPhrase: InsertedPhrase? {
        didSet { panel.enableCorrection(lastPhrase != nil) }
    }
    private var recording: Dictation?
    private var finishing: Dictation?
    private var meter: Task<Void, Never>?
    private var processing: Task<Void, Never>?

    init(settings: Preferences = Preferences(), indicator: Indicator = Indicator(),
         capture: AudioCapture = AudioCapture(), shortcut: GlobalShortcut = GlobalShortcut(),
         playCue: @escaping (RecordingCue) -> Void = { $0.play() },
         microphoneAccess: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }) {
        self.settings = settings
        self.indicator = indicator
        self.capture = capture
        self.shortcut = shortcut
        self.playCue = playCue
        self.microphoneAccess = microphoneAccess
        super.init()
        shortcut.onEvent = { [weak self] down in self?.handle(down: down) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.target = self
        statusItem?.button?.action = #selector(togglePanel)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = panel
        panel.onCorrection = { [weak self] in
            guard let self, let lastPhrase else { return }
            popover.performClose(nil)
            do { try advanced.remember(lastPhrase, settings: settings) }
            catch { displayError(error) }
        }
        panel.onAdvanced = { [weak self] in
            guard let self else { return }
            popover.performClose(nil)
            advanced.show(settings)
        }
        panel.onRecordShortcut = { [weak self] in
            self?.awaitingAccessibility = false
            self?.shortcut.beginCapture { [weak self] in self?.panel.recordForceClick() }
        }
        panel.onRegister = { [weak self] key in try self?.bind(key) }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appActivated),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        SettingsPanel.requestAccessibility()
        do {
            try bind(settings.shortcut)
        } catch {
            panel.showError(error.localizedDescription)
            showPanel()
            return
        }
        if !UserDefaults.standard.bool(forKey: "hasShownLiveSettings") {
            showPanel()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recording == nil && processing == nil { showPanel() }
        return true
    }

    @objc private func appActivated() {
        recording?.appActivated()
        finishing?.appActivated()
        retryShortcutIfTrusted()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        retryShortcutIfTrusted()
        if popover.isShown { panel.refresh() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        suspend()
        shortcut.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func retryShortcutIfTrusted() {
        guard awaitingAccessibility, AXIsProcessTrusted() else { return }
        do {
            try bind(settings.shortcut)
            panel.showError(nil)
        } catch {
            panel.showError(error.localizedDescription)
        }
    }

    private func bind(_ key: Shortcut) throws {
        gate = ShortcutGate()
        setIcon("circle.fill", title: "TinySR · \(key.display)")
        awaitingAccessibility = false
        do {
            try shortcut.register(key)
        } catch GlobalShortcut.Failure.accessibility {
            awaitingAccessibility = key == settings.shortcut
            throw GlobalShortcut.Failure.accessibility
        }
    }

    private func setIcon(_ symbol: String, title: String) {
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        if symbol == "circle.fill" {
            image = image?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        }
        image?.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = title
    }

    @objc private func togglePanel() {
        if recording != nil {
            cancelRecording()
            return
        }
        if popover.isShown { popover.performClose(nil) } else { showPanel() }
    }

    private func showPanel() {
        guard let button = statusItem?.button else { return }
        NSApp.activate()
        panel.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.view.window?.makeKey()
        UserDefaults.standard.set(true, forKey: "hasShownLiveSettings")
    }

    func popoverDidClose(_ notification: Notification) {
        panel.cancelShortcut()
    }

    private func handle(down: Bool) {
        let action = gate.handle(down: down, mode: settings.mode, recording: recording != nil)
        guard let action, processing == nil else { return }
        if popover.isShown {
            popover.performClose(nil)
            indicator.show("Focus a text field and try again", symbol: "text.cursor")
            return
        }
        switch action {
        case .start: startRecording()
        case .finish: finishRecording()
        }
    }

    private func startRecording() {
        let access = microphoneAccess()
        guard access == .authorized else {
            showPanel()
            if access == .notDetermined { panel.allowMicrophone() }
            return
        }
        lastPhrase = nil
        let session = Dictation(capture: capture, settings: settings)
        recording = session
        setIcon("mic", title: "Starting microphone")
        indicator.recording(preparing: true)

        // Count startup as recording for the shortcut gate. A release or
        // discard while AX or Core Audio is busy cancels this exact session.
        meter = Task {
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            let target = await InsertionTarget(pid: pid)
            guard !Task.isCancelled else { return }
            guard !target.isSecure else {
                discard()
                indicator.show("Secure input is active", symbol: "lock.fill", color: .systemOrange)
                return
            }
            do {
                try await session.start(for: target)
                try Task.checkCancellation()
                let start = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    let state = try await capture.status(session.id)
                    try Task.checkCancellation()
                    session.checkFocus()
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    guard elapsed < 2 || state.frames > 0 else { throw SpeechError.audioUnavailable }
                    if state.frames > 0 && !session.ready {
                        // Engine startup can return before the tap supplies audio.
                        // Earth marks the first captured samples.
                        session.ready = true
                        setIcon("record.circle.fill", title: "Recording · Click to discard")
                        indicator.ready()
                        if settings.dictationSounds { playCue(.start) }
                    } else {
                        indicator.update(state.levels, insertionStopped: session.insertionStopped)
                    }
                    if elapsed >= Double(SampleBuffer.limitSeconds)
                        || state.frames >= Recognizer.sampleRate * SampleBuffer.limitSeconds {
                        finishRecording()
                        return
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
            } catch {
                guard !Task.isCancelled else { return }
                discard()
                displayError(error)
            }
        }
    }

    private func finishRecording() {
        guard let active = recording else { return }
        guard active.ready else {
            discard()
            indicator.show("Microphone wasn’t ready · Try again", symbol: "mic.slash", color: .systemOrange)
            return
        }
        meter?.cancel()
        meter = nil
        recording = nil
        finishing = active
        setIcon("ellipsis.circle", title: "Transcribing on this Mac")
        indicator.processing()
        processing = Task {
            defer {
                finishing = nil
                processing = nil
                restoreIcon()
            }
            do {
                let delivery = try await active.endCapture {
                    if settings.dictationSounds { playCue(.stop) }
                }
                guard let outcome = delivery else {
                    if !Task.isCancelled { indicator.cancel() }
                    return
                }
                try Task.checkCancellation()
                lastPhrase = active.receipt
                switch outcome {
                case .inserted, .pasted:
                    indicator.success(sound: false)
                case .copied:
                    indicator.success(sound: false, copied: true)
                case .focusChanged:
                    indicator.show("Focus changed · Insertion stopped", symbol: "text.cursor")
                case .unavailable:
                    indicator.show("Couldn’t insert text", symbol: "exclamationmark.circle")
                }
            } catch {
                // Cleanup must survive cancellation of the processing task.
                _ = await Task { await active.cancel() }.value
                if !Task.isCancelled { displayError(error) }
            }
        }
    }

    private func displayError(_ error: Error) {
        restoreIcon()
        let symbol = (error as? SpeechError) == .noSpeech ? "mic.slash.fill" : "exclamationmark.circle"
        indicator.show(error.localizedDescription, symbol: symbol,
                       color: .systemOrange, duration: .seconds(3))
    }

    private func restoreIcon() {
        setIcon("circle.fill", title: "TinySR · \(settings.shortcut.display)")
    }

    private func discard(reportRetainedText: Bool = false) {
        meter?.cancel()
        meter = nil
        if let active = recording {
            Task {
                let removed = await active.cancel()
                if reportRetainedText, !removed, recording == nil, processing == nil,
                   indicator.phase == .cancelled {
                    indicator.show("Stopped · Inserted text kept", symbol: "xmark")
                }
            }
        }
        recording = nil
        restoreIcon()
    }

    private func cancelRecording() {
        discard(reportRetainedText: true)
        indicator.cancel()
    }

    @objc private func suspend() {
        lastPhrase = nil
        discard()
        processing?.cancel()
        indicator.hide()
        shortcut.resetGesture()
        gate = ShortcutGate()
    }
}
