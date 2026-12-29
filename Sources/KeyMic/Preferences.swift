import AppKit
import AVFoundation
import Carbon.HIToolbox

enum OutputTiming: String {
    case live, onRelease
}

@MainActor
final class Preferences {
    private let store: UserDefaults
    var shortcut: Shortcut {
        didSet { store.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") }
    }
    var mode: PressMode { didSet { store.set(mode.rawValue, forKey: "mode") } }
    var output: OutputTiming { didSet { store.set(output.rawValue, forKey: "outputTiming") } }
    var language: Language { didSet { store.set(language.rawValue, forKey: "language") } }
    var dictationSounds: Bool { didSet { store.set(dictationSounds, forKey: "dictationSounds") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        shortcut = store.data(forKey: "shortcut").flatMap(Shortcut.restore)
            ?? .initial
        mode = store.string(forKey: "mode").flatMap(PressMode.init(rawValue:)) ?? .toggle
        output = store.string(forKey: "outputTiming").flatMap(OutputTiming.init(rawValue:)) ?? .live
        language = store.string(forKey: "language").flatMap(Language.init(rawValue:)) ?? .automatic
        dictationSounds = store.object(forKey: "dictationSounds") as? Bool
            ?? store.object(forKey: "completionSound") as? Bool ?? true
    }
}

@MainActor
final class SettingsPanel: NSViewController {
    private let settings: Preferences
    private let stack = NSStackView()
    private let shortcut = NSButton()
    private let forceClick = NSButton()
    private let help = NSTextField(labelWithString: "")
    private let sound = NSSwitch()
    private let mode = NSSegmentedControl(labels: ["Hold to talk", "Toggle"],
                                        trackingMode: .selectOne, target: nil, action: nil)
    private let output = NSSegmentedControl(labels: ["Live", "On Release"],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private let languages = NSSegmentedControl(labels: ["Auto", "🇺🇸", "🇷🇺", "🇺🇦"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let microphone = PermissionControl()
    private let insertion = PermissionControl()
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
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
        // Measure the stack independently of the popover's previous content height.
        view = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor)
        ])

        let rowWidth: CGFloat = 304
        let controlWidth: CGFloat = 180
        @discardableResult
        func row(_ views: [NSView]) -> NSStackView {
            let group = NSStackView(views: views)
            group.alignment = .centerY
            group.spacing = 9
            group.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            group.heightAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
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
            line.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            stack.addArrangedSubview(line)
        }
        func icon(_ name: String) -> NSImageView {
            let image = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!)
            image.symbolConfiguration = .init(pointSize: 13, weight: .medium)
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

        languages.segmentDistribution = .fillEqually
        languages.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        for (index, language) in Language.allCases.enumerated() {
            languages.setToolTip(language.title, forSegment: index)
        }
        languages.target = self
        languages.action = #selector(changeLanguage)
        languages.setAccessibilityLabel("Speech language")
        row([icon("globe"), NSTextField(labelWithString: "Language"), spacer(), languages])

        sound.setAccessibilityLabel("Dictation sounds")
        sound.toolTip = "Play a tone when the microphone is ready and when recording stops"
        sound.target = self
        sound.action = #selector(changeDictationSounds)
        row([icon("speaker.wave.1"), NSTextField(labelWithString: "Dictation sounds"), spacer(), sound])

        divide()
        button(microphone.button, title: "Allow", action: #selector(allowMicrophone))
        button(insertion.button, title: "Enable…", action: #selector(allowInsertion))
        microphone.button.toolTip = "Allow KeyMic to record speech"
        insertion.button.toolTip = "Allow KeyMic to type into the focused editor"
        row([icon("mic"), NSTextField(labelWithString: "Microphone"), spacer(), microphone])
        row([icon("accessibility"), NSTextField(labelWithString: "Accessibility"), spacer(), insertion])
        divide()

        button(shortcut, title: settings.shortcut.display, action: #selector(startRecordingShortcut))
        shortcut.font = .systemFont(ofSize: 13, weight: .medium)
        shortcut.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        shortcut.imagePosition = .imageRight
        shortcut.widthAnchor.constraint(greaterThanOrEqualToConstant: controlWidth).isActive = true
        shortcut.setAccessibilityLabel("Change dictation shortcut")
        shortcut.toolTip = "Click to record a new shortcut"
        let keyRow = row([icon("keyboard"), NSTextField(labelWithString: "Shortcut"), spacer(), shortcut])
        stack.setCustomSpacing(6, after: keyRow)
        help.font = .systemFont(ofSize: 11)
        help.lineBreakMode = .byWordWrapping
        help.maximumNumberOfLines = 3
        help.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        stack.addArrangedSubview(help)
        button(forceClick, title: "Use Force Click", action: #selector(chooseForceClick))
        forceClick.image = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: nil)
        forceClick.imagePosition = .imageLeading
        forceClick.toolTip = "Press firmly on a Force Touch trackpad"
        stack.addArrangedSubview(forceClick)
        mode.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        mode.segmentDistribution = .fillEqually
        mode.target = self
        mode.action = #selector(choosePressMode)
        mode.setAccessibilityLabel("Recording mode")
        mode.setToolTip("Hold the shortcut to record and release to finish", forSegment: 0)
        mode.setToolTip("Press once to start and again to finish", forSegment: 1)
        row([icon("record.circle"), NSTextField(labelWithString: "Mode"), spacer(), mode])

        output.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        output.segmentDistribution = .fillEqually
        output.target = self
        output.action = #selector(chooseOutput)
        output.setAccessibilityLabel("Text output")
        output.setToolTip("Type as you speak", forSegment: 0)
        output.setToolTip("Insert the whole transcript when recording stops", forSegment: 1)
        row([icon("text.cursor"), NSTextField(labelWithString: "Output"), spacer(), output])

        divide()
        let quit = NSButton()
        button(quit, title: "Quit", action: #selector(quitApp))
        quit.controlSize = .small
        row([spacer(), quit])
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone.showStatus("Allowed")
        case .restricted: microphone.showStatus("Restricted", restricted: true)
        case .notDetermined: microphone.showAction("Allow")
        case .denied: microphone.showAction("Settings…")
        @unknown default: microphone.showAction("Settings…")
        }
        if AXIsProcessTrusted() {
            insertion.showStatus("Enabled")
        } else {
            insertion.showAction("Enable…")
        }
        sound.state = settings.dictationSounds ? .on : .off
        mode.selectedSegment = settings.mode == .hold ? 0 : 1
        output.selectedSegment = settings.output == .live ? 0 : 1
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
        settings.mode = mode.selectedSegment == 0 ? .hold : .toggle
        refresh()
    }

    @objc private func chooseOutput() {
        settings.output = output.selectedSegment == 0 ? .live : .onRelease
    }

    @objc private func changeLanguage() {
        guard Language.allCases.indices.contains(languages.indexOfSelectedItem) else { return }
        settings.language = Language.allCases[languages.indexOfSelectedItem]
    }

    @objc private func changeDictationSounds(_ sender: NSSwitch) {
        settings.dictationSounds = sender.state == .on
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

private final class PermissionControl: NSStackView {
    let button = NSButton()
    private let symbol = NSImageView()
    private let status = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        alignment = .centerY
        spacing = 5
        status.textColor = .secondaryLabelColor
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        addArrangedSubview(button)
        addArrangedSubview(symbol)
        addArrangedSubview(status)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showAction(_ title: String) {
        button.title = title
        button.isHidden = false
        symbol.isHidden = true
        status.isHidden = true
    }

    func showStatus(_ title: String, restricted: Bool = false) {
        button.isHidden = true
        symbol.image = NSImage(systemSymbolName: restricted ? "lock.fill" : "checkmark.circle.fill",
                               accessibilityDescription: nil)
        symbol.contentTintColor = restricted ? .secondaryLabelColor : .systemGreen
        status.stringValue = title
        symbol.isHidden = false
        status.isHidden = false
    }
}
