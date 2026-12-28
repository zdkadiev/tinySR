import AppKit
import AVFoundation
import Carbon.HIToolbox

@MainActor
final class Preferences {
    private let store: UserDefaults
    var shortcut: Shortcut {
        didSet { store.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") }
    }
    var mode: PressMode { didSet { store.set(mode.rawValue, forKey: "mode") } }
    var language: Language { didSet { store.set(language.rawValue, forKey: "language") } }
    var completionSound: Bool { didSet { store.set(completionSound, forKey: "completionSound") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        shortcut = store.data(forKey: "shortcut").flatMap(Shortcut.restore)
            ?? .initial
        mode = store.string(forKey: "mode").flatMap(PressMode.init(rawValue:)) ?? .toggle
        language = store.string(forKey: "language").flatMap(Language.init(rawValue:)) ?? .automatic
        completionSound = store.bool(forKey: "completionSound")
    }
}

@MainActor
final class SettingsPanel: NSViewController {
    private let settings: Preferences
    private let stack = NSStackView()
    private let shortcut = NSButton()
    private let forceClick = NSButton()
    private let help = NSTextField(labelWithString: "")
    private let mode = NSSwitch()
    private let holdLabel = NSTextField(labelWithString: "Hold to talk")
    private let toggleLabel = NSTextField(labelWithString: "Toggle")
    private let languages = NSSegmentedControl(labels: ["Auto", "🇬🇧", "🇷🇺", "🇺🇦"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let microphone = NSButton()
    private let insertion = NSButton()
    private var recorder = ShortcutRecorder()
    private var timeout: Task<Void, Never>?
    private var keyMonitor: Any?
    private var panelError: String?
    var onRecordShortcut: (() -> Void)?
    var onRegister: ((Shortcut) throws -> Void)?

    init(settings: Preferences) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 14, right: 18)
        // Measure the stack independently of the popover's previous content height.
        view = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor)
        ])

        func row(_ views: [NSView], spacing: CGFloat = 9) -> NSStackView {
            let group = NSStackView(views: views)
            group.alignment = .centerY
            group.spacing = spacing
            group.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(group)
            return group
        }
        func spacer() -> NSView {
            let flexible = NSView()
            flexible.setContentHuggingPriority(.init(1), for: .horizontal)
            return flexible
        }
        func divide() {
            let line = NSBox()
            line.boxType = .separator
            line.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(line)
        }
        func icon(_ name: String) -> NSImageView {
            let image = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!)
            image.contentTintColor = .secondaryLabelColor
            image.widthAnchor.constraint(equalToConstant: 19).isActive = true
            return image
        }
        func button(_ item: NSButton, title: String, action: Selector) {
            item.bezelStyle = .rounded
            item.setButtonType(.momentaryPushIn)
            item.title = title
            item.target = self
            item.action = action
        }

        button(shortcut, title: settings.shortcut.display, action: #selector(startRecordingShortcut))
        shortcut.font = .systemFont(ofSize: 13, weight: .medium)
        shortcut.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        shortcut.imagePosition = .imageRight
        shortcut.widthAnchor.constraint(greaterThanOrEqualToConstant: 106).isActive = true
        shortcut.setAccessibilityLabel("Change dictation shortcut")
        shortcut.toolTip = "Click to record a new shortcut"
        let keyRow = row([icon("keyboard"), NSTextField(labelWithString: "Shortcut"), spacer(), shortcut])
        stack.setCustomSpacing(6, after: keyRow)
        help.font = .systemFont(ofSize: 11)
        help.lineBreakMode = .byWordWrapping
        help.maximumNumberOfLines = 3
        help.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(help)
        button(forceClick, title: "Use Force Click", action: #selector(chooseForceClick))
        forceClick.image = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: nil)
        forceClick.imagePosition = .imageLeading
        forceClick.toolTip = "Press firmly on a Force Touch trackpad"
        stack.addArrangedSubview(forceClick)
        mode.target = self
        mode.action = #selector(choosePressMode)
        mode.setAccessibilityLabel("Toggle recording instead of holding the shortcut")
        _ = row([icon("record.circle"), NSTextField(labelWithString: "Mode"), spacer(),
                 holdLabel, mode, toggleLabel])

        languages.segmentDistribution = .fillEqually
        languages.widthAnchor.constraint(equalToConstant: 176).isActive = true
        for (index, language) in Language.allCases.enumerated() {
            languages.setToolTip(language.title, forSegment: index)
        }
        languages.target = self
        languages.action = #selector(changeLanguage)
        languages.setAccessibilityLabel("Speech language")
        _ = row([icon("globe"), NSTextField(labelWithString: "Language"), spacer(), languages])

        let sound = NSSwitch()
        sound.setAccessibilityLabel("Completion sound")
        sound.state = settings.completionSound ? .on : .off
        sound.target = self
        sound.action = #selector(changeCompletionSound)
        _ = row([icon("speaker.wave.1"), NSTextField(labelWithString: "Completion sound"), spacer(), sound])

        divide()
        button(microphone, title: "Allow", action: #selector(allowMicrophone))
        button(insertion, title: "Enable", action: #selector(allowInsertion))
        _ = row([icon("mic"), NSTextField(labelWithString: "Microphone"), spacer(), microphone])
        _ = row([icon("text.cursor"), NSTextField(labelWithString: "Accessibility"), spacer(), insertion])
        divide()
        let quit = NSButton()
        button(quit, title: "Quit", action: #selector(quitApp))
        quit.controlSize = .small
        _ = row([spacer(), quit])
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        let audio = AVCaptureDevice.authorizationStatus(for: .audio)
        let trusted = AXIsProcessTrusted()
        microphone.isEnabled = audio != .authorized
        microphone.title = audio == .authorized ? "Allowed" : audio == .notDetermined ? "Allow" : "Settings…"
        insertion.isEnabled = !trusted
        insertion.title = trusted ? "Enabled" : "Enable…"
        mode.state = settings.mode == .toggle ? .on : .off
        holdLabel.textColor = settings.mode == .hold ? .labelColor : .secondaryLabelColor
        toggleLabel.textColor = settings.mode == .toggle ? .labelColor : .secondaryLabelColor
        languages.selectedSegment = Language.allCases.firstIndex(of: settings.language) ?? 0
        shortcut.title = keyMonitor == nil ? settings.shortcut.display : "Press keys…"
        shortcut.contentTintColor = keyMonitor == nil ? nil : .controlAccentColor
        forceClick.isHidden = keyMonitor == nil
        help.isHidden = keyMonitor == nil && panelError == nil
        help.textColor = panelError == nil ? .secondaryLabelColor : .systemRed
        help.stringValue = panelError ?? "Press two keys together, double-tap one key, or press a function key. Esc cancels."
        preferredContentSize = stack.fittingSize
    }

    func showError(_ message: String?) {
        panelError = message
        refresh()
    }

    @objc private func choosePressMode() {
        settings.mode = mode.state == .on ? .toggle : .hold
        refresh()
    }

    @objc private func changeLanguage() {
        guard Language.allCases.indices.contains(languages.indexOfSelectedItem) else { return }
        settings.language = Language.allCases[languages.indexOfSelectedItem]
    }

    @objc private func changeCompletionSound(_ sender: NSSwitch) {
        settings.completionSound = sender.state == .on
    }

    @objc func startRecordingShortcut() {
        if keyMonitor != nil {
            cancelShortcut()
            return
        }
        panelError = nil
        onRecordShortcut?()
        let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .pressure]
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self else { return event }
            if event.type == .pressure {
                if event.stage == 2 { self.save(.forceClick) }
                return event
            }
            if event.type != .keyDown || !event.isARepeat { self.capture(event) }
            return nil
        }
        refresh()
    }

    private func capture(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == kVK_Escape,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            cancelShortcut()
            return
        }
        if panelError != nil { showError(nil) }
        timeout?.cancel()
        if let next = recorder.record(event) {
            save(next)
        } else if recorder.waiting {
            let deadline = ContinuousClock.now.advanced(by: .seconds(GestureMatcher.interval))
            timeout = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                guard let self, self.recorder.waiting else { return }
                if let shortcut = self.recorder.timeout() { self.save(shortcut) }
                else { self.showError("Press two keys together or tap the same key twice.") }
            }
        }
    }

    @objc private func chooseForceClick() {
        save(.forceClick)
    }

    private func save(_ next: Shortcut) {
        timeout?.cancel()
        recorder = ShortcutRecorder()
        do {
            try onRegister?(next)
            settings.shortcut = next
            stopListening()
            showError(nil)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func stopListening() {
        timeout?.cancel()
        timeout = nil
        recorder = ShortcutRecorder()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    func cancelShortcut() {
        guard keyMonitor != nil else { return }
        stopListening()
        do {
            try onRegister?(settings.shortcut)
            showError(nil)
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc func allowMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                refresh()
            }
        } else {
            openPrivacy("Microphone")
        }
    }

    @discardableResult
    static func requestAccessibility() -> Bool {
        guard !AXIsProcessTrusted() else { return true }
        // Swift 6 imports kAXTrustedCheckOptionPrompt as mutable global storage.
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    @objc private func allowInsertion() {
        if !Self.requestAccessibility() { openPrivacy("Accessibility") }
        refresh()
    }

    private func openPrivacy(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(page)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }
}
