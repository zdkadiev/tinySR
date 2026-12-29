import AppKit
import AVFoundation
import Carbon.HIToolbox

enum OutputTiming: String, CaseIterable {
    case live, onRelease, continuous
}

@MainActor
final class Preferences {
    private let store: UserDefaults
    private(set) var profiles: Profiles
    private let profilesURL: URL

    func save(_ updated: Profiles) throws {
        // Never overwrite unreadable settings with factory defaults.
        _ = try Profiles.read(from: profilesURL)
        try updated.save(to: profilesURL)
        profiles = updated
    }
    var undoShortcut: Shortcut? {
        didSet {
            if let undoShortcut { store.set(try? JSONEncoder().encode(undoShortcut), forKey: "undoShortcut") }
            else { store.removeObject(forKey: "undoShortcut") }
        }
    }
    var shortcut: Shortcut {
        didSet { store.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") }
    }
    var mode: PressMode { didSet { store.set(mode.rawValue, forKey: "mode") } }
    var output: OutputTiming { didSet { store.set(output.rawValue, forKey: "outputTiming") } }
    var language: Language { didSet { store.set(language.rawValue, forKey: "language") } }
    var dictationSounds: Bool { didSet { store.set(dictationSounds, forKey: "dictationSounds") } }

    static func migrateSettings(in store: UserDefaults, from domain: String) {
        guard !store.bool(forKey: "didMigrateSettings"),
              let previous = store.persistentDomain(forName: domain) else { return }
        let keys = ["shortcut", "mode", "outputTiming", "language", "dictationSounds", "completionSound"]
        for key in keys where store.object(forKey: key) == nil {
            if let value = previous[key] { store.set(value, forKey: key) }
        }
        store.set(true, forKey: "didMigrateSettings")
    }

    init(store: UserDefaults = .standard, profilesURL: URL = Profiles.location) {
        self.profilesURL = profilesURL
        profiles = (try? Profiles.read(from: profilesURL)) ?? Profiles()
        self.store = store
        undoShortcut = store.data(forKey: "undoShortcut").flatMap(Shortcut.restore)
        shortcut = store.data(forKey: "shortcut").flatMap(Shortcut.restore)
            ?? .initial
        mode = store.string(forKey: "mode").flatMap(PressMode.init(rawValue:)) ?? .toggle
        output = store.string(forKey: "outputTiming").flatMap(OutputTiming.init(rawValue:)) ?? .live
        let savedLanguage = store.string(forKey: "language")
        language = savedLanguage.flatMap(Language.init(rawValue:)) ?? .automatic
        if let savedLanguage, savedLanguage != language.rawValue {
            store.set(language.rawValue, forKey: "language")
        }
        dictationSounds = store.object(forKey: "dictationSounds") as? Bool
            ?? store.object(forKey: "completionSound") as? Bool ?? true
    }
}

@MainActor
final class SettingsPanel: NSViewController {
    private enum PendingClick { case light, forceClick, cancelled }

    private let settings: Preferences
    private let stack = NSStackView()
    private let shortcut = NSButton()
    private let errorLabel = NSTextField(labelWithString: "")
    private let sound = NSSwitch()
    private let mode = NSSegmentedControl(labels: ["Hold to talk", "Toggle"],
                                        trackingMode: .selectOne, target: nil, action: nil)
    private let output = NSSegmentedControl(labels: ["Live", "On Release", "Continuous"],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private let languages = NSSegmentedControl(labels: ["Auto", "🇺🇸", "🇷🇺"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let microphone = PermissionControl()
    private let insertion = PermissionControl()
    private var recorder = ShortcutRecorder()
    private var timeout: Task<Void, Never>?
    private var inputMonitor: Any?
    private var pendingClick: PendingClick?
    private var panelError: String?
    var onUndo: (() -> Void)?
    private let undo = NSButton()
    var onCorrection: (() -> Void)?
    private let correction = NSButton()
    var onAdvanced: (() -> Void)?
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
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20)
        view = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor)
        ])

        let rowWidth: CGFloat = 320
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
        func title(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.textColor = .labelColor
            label.font = .systemFont(ofSize: 13, weight: .medium)
            return label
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
            item.controlSize = .large
            item.font = .systemFont(ofSize: 13, weight: .medium)
            item.title = title
            item.target = self
            item.action = action
        }

        for control in [languages, mode, output] {
            control.controlSize = .large
            control.font = .systemFont(ofSize: 13, weight: .medium)
            control.segmentDistribution = .fillEqually
            control.widthAnchor.constraint(equalToConstant: control === output ? 232 : controlWidth).isActive = true
            control.target = self
        }
        for (index, language) in Language.allCases.enumerated() {
            languages.setToolTip(language.title, forSegment: index)
        }
        languages.action = #selector(changeLanguage)
        languages.setAccessibilityLabel("Speech language")
        row([icon("globe"), title("Language"), spacer(), languages])

        sound.setAccessibilityLabel("Dictation sounds")
        sound.toolTip = "Play a tone when the microphone is ready and when recording stops"
        sound.target = self
        sound.action = #selector(changeDictationSounds)
        row([icon("speaker.wave.1"), title("Dictation sounds"), spacer(), sound])

        divide()
        button(microphone.button, title: "Allow", action: #selector(allowMicrophone))
        button(insertion.button, title: "Enable…", action: #selector(allowInsertion))
        microphone.button.toolTip = "Allow TinySR to record speech"
        insertion.button.toolTip = "Allow TinySR to type into the focused editor"
        row([icon("mic"), title("Microphone"), spacer(), microphone])
        row([icon("accessibility"), title("Accessibility"), spacer(), insertion])
        divide()

        button(shortcut, title: settings.shortcut.display, action: #selector(startRecordingShortcut))
        shortcut.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        shortcut.imagePosition = .imageRight
        shortcut.widthAnchor.constraint(greaterThanOrEqualToConstant: controlWidth).isActive = true
        shortcut.setAccessibilityLabel("Change dictation shortcut")
        shortcut.pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        row([icon("keyboard"), title("Shortcut"), spacer(), shortcut])
        errorLabel.font = .systemFont(ofSize: 13, weight: .medium)
        errorLabel.textColor = .labelColor
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 3
        errorLabel.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        stack.addArrangedSubview(errorLabel)
        mode.action = #selector(choosePressMode)
        mode.setAccessibilityLabel("Recording mode")
        mode.setToolTip("Hold the shortcut to record and release to finish", forSegment: 0)
        mode.setToolTip("Press once to start and again to finish", forSegment: 1)
        row([icon("record.circle"), title("Mode"), spacer(), mode])

        output.segmentDistribution = .fit
        output.controlSize = .regular
        output.font = .systemFont(ofSize: 12)
        output.setToolTip("Keep recording until you stop, even during silence", forSegment: 2)
        output.action = #selector(chooseOutput)
        output.setAccessibilityLabel("Text output")
        output.setToolTip("Type as you speak", forSegment: 0)
        output.setToolTip("Insert the whole transcript when recording stops", forSegment: 1)
        row([icon("text.cursor"), title("Output"), spacer(), output])

        divide()
        let quit = NSButton()
        button(quit, title: "Quit", action: #selector(quitApp))
        button(correction, title: "Remember correction…", action: #selector(remember))
        correction.isEnabled = false
        button(undo, title: "Undo last", action: #selector(undoLast))
        undo.isEnabled = false
        row([correction, spacer(), undo])
        let advanced = NSButton()
        button(advanced, title: "Advanced…", action: #selector(openAdvanced))
        row([advanced, spacer(), quit])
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
        output.selectedSegment = OutputTiming.allCases.firstIndex(of: settings.output) ?? 0
        languages.selectedSegment = Language.allCases.firstIndex(of: settings.language) ?? 0
        let listening = inputMonitor != nil
        shortcut.title = listening ? "Listening…" : settings.shortcut.display
        shortcut.imagePosition = listening ? .noImage : .imageRight
        shortcut.contentTintColor = listening ? .controlAccentColor : nil
        shortcut.toolTip = listening ? nil : "Click to record a new shortcut"
        errorLabel.isHidden = panelError == nil
        errorLabel.stringValue = panelError ?? ""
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
        guard OutputTiming.allCases.indices.contains(output.selectedSegment) else { return }
        settings.output = OutputTiming.allCases[output.selectedSegment]
    }

    @objc private func changeLanguage() {
        guard Language.allCases.indices.contains(languages.indexOfSelectedItem) else { return }
        settings.language = Language.allCases[languages.indexOfSelectedItem]
    }

    @objc private func changeDictationSounds(_ sender: NSSwitch) {
        settings.dictationSounds = sender.state == .on
    }

    @objc func startRecordingShortcut() {
        if inputMonitor != nil {
            cancelShortcut()
            return
        }
        panelError = nil
        onRecordShortcut?()
        let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .pressure, .leftMouseDown, .leftMouseUp]
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown:
                // Capture a press anywhere in the menu before a control
                // can enter its own tracking loop and consume the release.
                guard event.window === self.view.window else { return event }
                self.timeout?.cancel()
                self.pendingClick = .light
            case .pressure:
                guard self.pendingClick != nil else { return event }
                if event.phase == .cancelled { self.pendingClick = .cancelled }
                else if event.stage == 2 { self.recordForceClick() }
            case .leftMouseUp:
                guard let click = self.pendingClick else { return event }
                self.pendingClick = nil
                if click == .forceClick { self.save(.forceClick) }
                else { self.cancelShortcut() }
            case .keyDown, .keyUp, .flagsChanged:
                if event.type != .keyDown || !event.isARepeat { self.capture(event) }
            default:
                return event
            }
            return nil
        }
        refresh()
    }

    // Both AppKit and the built-in trackpad can report the same press.
    // Register only on mouse-up so that press cannot start dictation.
    func recordForceClick() {
        guard pendingClick == .light else { return }
        pendingClick = .forceClick
    }

    private func capture(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == kVK_Escape,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            cancelShortcut()
            return
        }
        guard pendingClick == nil else { return }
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
            }
        }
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
            onRecordShortcut?()
            showError(error.localizedDescription)
        }
    }

    private func stopListening() {
        timeout?.cancel()
        timeout = nil
        recorder = ShortcutRecorder()
        pendingClick = nil
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    func cancelShortcut() {
        guard inputMonitor != nil else { return }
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

    func enableCorrection(_ enabled: Bool) {
        correction.isEnabled = enabled
        undo.isEnabled = enabled
    }
    @objc private func undoLast() { onUndo?() }
    @objc private func remember() { onCorrection?() }

    @objc private func openAdvanced() { onAdvanced?() }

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
        status.textColor = .labelColor
        status.font = .systemFont(ofSize: 13, weight: .medium)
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
