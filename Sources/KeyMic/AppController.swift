import AppKit
import AVFoundation

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let settings = Preferences()
    private let shortcut = GlobalShortcut()
    private let popover = NSPopover()
    private lazy var panel = SettingsPanel(settings: settings)
    private lazy var indicator = Indicator()
    private var statusItem: NSStatusItem!
    private var gate = ShortcutGate()
    private var recording: Dictation?
    private var finishing: Dictation?
    private var meter: Task<Void, Never>?
    private var processing: Task<Void, Never>?
    private var recent: String?
    private var expiration: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = panel
        panel.onRecordShortcut = { [weak self] in self?.shortcut.unregister() }
        panel.onRegister = { [weak self] key in try self?.bind(key) }
        panel.onCopy = { [weak self] in self?.copyRecent() }
        shortcut.onEvent = { [weak self] down in self?.handle(down: down) }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appActivated),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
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
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if popover.isShown { panel.refresh() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        suspend()
        shortcut.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func bind(_ key: Shortcut) throws {
        gate = ShortcutGate()
        setIcon("waveform", title: "KeyMic · \(key.display)")
        try shortcut.register(key)
    }

    private func setIcon(_ symbol: String, title: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = title
    }

    @objc private func togglePanel() {
        if recording != nil {
            cancelRecording()
            return
        }
        if popover.isShown { popover.performClose(nil) } else { showPanel() }
    }

    private func showPanel() {
        guard let button = statusItem.button else { return }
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
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            showPanel()
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { panel.allowMicrophone() }
            return
        }
        let target = InsertionTarget()
        guard !target.isSecure else {
            indicator.show("Secure input is active", symbol: "lock.fill", color: .systemOrange)
            return
        }
        do {
            recording = try Dictation(target: target, settings: settings)
            setIcon("record.circle.fill", title: "Recording · Click to discard")
            indicator.onCancel = { [weak self] in self?.cancelRecording() }
            indicator.recording()
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    self?.updateMeter()
                }
            }
        } catch {
            displayError(error)
        }
    }

    private func updateMeter() {
        guard let recording else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - recording.start
        let state = recording.microphone.buffer.meter
        guard recording.microphone.running, !state.failed, elapsed < 2 || state.frames > 0 else {
            discard()
            displayError(state.failed ? SpeechError.audioConversion : SpeechError.audioUnavailable)
            return
        }
        if elapsed >= Double(SampleBuffer.limitSeconds)
            || state.frames >= Recognizer.sampleRate * SampleBuffer.limitSeconds {
            finishRecording()
            return
        }
        indicator.update(rms: state.rms, seconds: Int(elapsed))
    }

    private func finishRecording() {
        guard let active = recording else { return }
        meter?.cancel()
        recording = nil
        do {
            guard let job = try active.endCapture() else {
                indicator.hide()
                restoreIcon()
                return
            }
            setIcon("ellipsis.circle", title: "Transcribing on this Mac")
            indicator.show("Transcribing…", symbol: "waveform", duration: nil)
            complete(job, for: active)
        } catch {
            active.cancel()
            displayError(error)
        }
    }

    private func complete(_ job: Task<Transcript, Error>, for active: Dictation) {
        finishing = active
        processing = Task {
            defer {
                finishing = nil
                processing = nil
                restoreIcon()
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                try Task.checkCancellation()
                remember(result.text)
                let outcome = await active.deliver(result.text)
                try Task.checkCancellation()
                switch outcome {
                case .inserted, .pasted:
                    indicator.hide()
                case .copied:
                    indicator.show("Copied · Press ⌘V to paste", symbol: "doc.on.doc")
                case .focusChanged, .unavailable:
                    indicator.show("Use Copy last text in KeyMic", symbol: "text.cursor", duration: .seconds(4))
                }
            } catch is CancellationError {
                active.cancel()
                indicator.hide()
            } catch {
                active.cancel()
                displayError(error)
            }
        }
    }

    private func remember(_ text: String?) {
        expiration?.cancel()
        recent = text
        panel.canCopy = text != nil
        if text != nil {
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                self?.remember(nil)
            }
        }
    }

    private func copyRecent() {
        guard let recent, Clipboard.copy(recent) else { return }
        popover.performClose(nil)
        indicator.show("Copied", symbol: "checkmark")
    }

    private func displayError(_ error: Error) {
        restoreIcon()
        indicator.show(error.localizedDescription, symbol: "exclamationmark.circle",
                       color: .systemOrange, duration: .seconds(3))
    }

    private func restoreIcon() {
        setIcon("waveform", title: "KeyMic · \(settings.shortcut.display)")
    }

    @discardableResult
    private func discard() -> Bool {
        meter?.cancel()
        let removed = recording?.cancel() ?? true
        recording = nil
        restoreIcon()
        return removed
    }

    private func cancelRecording() {
        let message = discard() ? "Discarded" : "Stopped · Inserted text kept"
        indicator.show(message, symbol: "xmark", duration: .seconds(2))
    }

    @objc private func suspend() {
        discard()
        processing?.cancel()
        remember(nil)
        indicator.hide()
        gate = ShortcutGate()
    }
}
