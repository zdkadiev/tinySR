import AppKit
import AVFoundation
import Carbon.HIToolbox

@MainActor
final class Preferences {
    private let store: UserDefaults
    var shortcut: Shortcut {
        didSet { store.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") }
    }
    var liveTyping: Bool { didSet { store.set(liveTyping, forKey: "liveTyping") } }
    var mode: PressMode { didSet { store.set(mode.rawValue, forKey: "mode") } }
    var language: Language { didSet { store.set(language.rawValue, forKey: "language") } }
    var completionSound: Bool { didSet { store.set(completionSound, forKey: "completionSound") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        liveTyping = store.object(forKey: "liveTyping") as? Bool ?? true
        shortcut = store.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            ?? .initial
        mode = store.string(forKey: "mode").flatMap(PressMode.init(rawValue:)) ?? .toggle
        language = store.string(forKey: "language").flatMap(Language.init(rawValue:)) ?? .automatic
        completionSound = store.bool(forKey: "completionSound")
    }
}

@MainActor
final class SettingsPanel: NSViewController {
    private let settings: Preferences
    private let subtitle = NSTextField(labelWithString: "TinyASR · On device")
    private let shortcut = NSButton()
    private let help = NSTextField(labelWithString: "")
    private let modes = NSSegmentedControl(labels: ["Hold to talk", "Toggle"], trackingMode: .selectOne, target: nil, action: nil)
    private let languages = NSPopUpButton()
    private let microphone = NSButton()
    private let insertion = NSButton()
    private let delivery = NSSegmentedControl(labels: ["Live", "On release"], trackingMode: .selectOne, target: nil, action: nil)
    private let permissionHint = NSTextField(labelWithString: "")
    private let copy = NSButton()
    private var keyMonitor: Any?
    private var panelError: String?
    var onRecordShortcut: (() -> Void)?
    var onRegister: ((Shortcut) throws -> Void)?
    var onCopy: (() -> Void)?
    var canCopy = false { didSet { copy.isEnabled = canCopy } }

    init(settings: Preferences) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 14, right: 18)
        view = stack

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

        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.widthAnchor.constraint(equalToConstant: 43).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 43).isActive = true
        let title = NSTextField(labelWithString: "KeyMic")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [title, subtitle])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 1
        _ = row([logo, heading, spacer()])
        divide()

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
        modes.target = self
        modes.action = #selector(choosePressMode)
        modes.segmentDistribution = .fillEqually
        modes.widthAnchor.constraint(equalToConstant: 300).isActive = true
        modes.selectedSegment = settings.mode == .hold ? 0 : 1
        stack.addArrangedSubview(modes)

        languages.addItems(withTitles: Language.allCases.map {
            $0 == .automatic ? "Auto · EN, RU, UK" : $0.title
        })
        languages.selectItem(at: Language.allCases.firstIndex(of: settings.language) ?? 0)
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
        _ = row([icon("text.cursor"), NSTextField(labelWithString: "Auto-insert"), spacer(), insertion])
        delivery.target = self
        delivery.action = #selector(chooseDelivery)
        delivery.segmentDistribution = .fillEqually
        delivery.widthAnchor.constraint(equalToConstant: 300).isActive = true
        delivery.setAccessibilityLabel("When to insert dictated text")
        stack.addArrangedSubview(delivery)
        stack.setCustomSpacing(6, after: delivery)
        permissionHint.font = .systemFont(ofSize: 11)
        permissionHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(permissionHint)
        divide()
        button(copy, title: "Copy last text", action: #selector(copyText))
        copy.isEnabled = canCopy
        copy.controlSize = .small
        let quit = NSButton()
        button(quit, title: "Quit KeyMic", action: #selector(quitApp))
        quit.controlSize = .small
        _ = row([copy, spacer(), quit])
        refresh()
        preferredContentSize = stack.fittingSize
    }

    func refresh() {
        guard isViewLoaded else { return }
        let audio = AVCaptureDevice.authorizationStatus(for: .audio)
        let trusted = AXIsProcessTrusted()
        microphone.isEnabled = audio != .authorized
        microphone.title = audio == .authorized ? "Allowed" : audio == .notDetermined ? "Allow" : "Settings…"
        insertion.isEnabled = !trusted
        insertion.title = trusted ? "Enabled" : "Enable…"
        delivery.selectedSegment = settings.liveTyping ? 0 : 1
        delivery.isEnabled = trusted
        if !trusted {
            permissionHint.stringValue = "Enable Accessibility to type at the caret."
        } else if settings.liveTyping {
            permissionHint.stringValue = "Words appear at the caret as you speak."
        } else {
            permissionHint.stringValue = "Text appears when you finish speaking."
        }
        shortcut.title = keyMonitor == nil ? settings.shortcut.display : "Press keys…"
        shortcut.contentTintColor = keyMonitor == nil ? nil : .controlAccentColor
        if let panelError {
            help.stringValue = panelError
            help.textColor = .systemRed
        } else {
            help.textColor = .secondaryLabelColor
            if keyMonitor != nil {
                help.stringValue = "Use a function key or a combination. Esc cancels."
            } else if settings.mode == .hold {
                help.stringValue = "Hold to speak, then release to finish."
            } else {
                help.stringValue = "Press once to start and again to finish."
            }
        }
        preferredContentSize = view.fittingSize
    }

    func showError(_ message: String?) {
        panelError = message
        refresh()
    }

    @objc private func choosePressMode() {
        settings.mode = modes.selectedSegment == 0 ? .hold : .toggle
        refresh()
    }

    @objc private func chooseDelivery() {
        settings.liveTyping = delivery.selectedSegment == 0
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
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if !event.isARepeat { self.capture(event) }
            return nil
        }
        refresh()
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == kVK_Escape {
            cancelShortcut()
            return
        }
        guard let next = Shortcut.recorded(
            code: event.keyCode, flags: event.modifierFlags, characters: event.charactersIgnoringModifiers
        ) else {
            showError("Try a function key or add ⌃, ⌥ or ⌘. Esc cancels.")
            return
        }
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

    @objc private func allowInsertion() {
        // Swift 6 imports kAXTrustedCheckOptionPrompt as mutable global storage.
        let prompt = "AXTrustedCheckOptionPrompt"
        if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) {
            openPrivacy("Accessibility")
        }
        refresh()
    }

    private func openPrivacy(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(page)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyText() { onCopy?() }
    @objc private func quitApp() { NSApp.terminate(nil) }
}
