import AppKit
import Carbon.HIToolbox
import Testing
@testable import TinySR

// AppKit has no public pressure-event factory. Exercise the local event
// monitor without requiring a Force Touch trackpad on the test machine.
private final class ShortcutPressureEvent: NSEvent {
    var level = 2
    var cancelled = false
    override var type: NSEvent.EventType { .pressure }
    override var stage: Int { level }
    override var phase: NSEvent.Phase { cancelled ? .cancelled : .changed }
}

@MainActor
private func temporaryPreferences() -> (String, UserDefaults) {
    let name = "TinySR.Tests.\(UUID().uuidString)"
    return (name, UserDefaults(suiteName: name)!)
}

@MainActor @Test func preferencesSurviveRelaunch() {
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    #expect(settings.mode == .toggle)
    #expect(settings.output == .live)
    #expect(settings.shortcut == .initial)
    #expect(settings.language == .automatic)
    settings.mode = .hold
    settings.output = .onRelease
    settings.language = .russian
    settings.shortcut = Shortcut.hotkey(code: UInt16(kVK_F17), modifiers: 0, key: "F17")
    let next = Preferences(store: store)
    #expect(next.mode == .hold)
    #expect(next.output == .onRelease)
    store.set("invalid", forKey: "outputTiming")
    #expect(Preferences(store: store).output == .live)
    #expect(next.language == .russian)
    #expect(next.shortcut == settings.shortcut)
    store.set(Data([0]), forKey: "shortcut")
    #expect(Preferences(store: store).shortcut == .initial)
}

@MainActor @Test func renamingPreservesDictationSettingsOnce() {
    let (oldName, old) = temporaryPreferences()
    let (name, store) = temporaryPreferences()
    defer {
        old.removePersistentDomain(forName: oldName)
        store.removePersistentDomain(forName: name)
    }
    let previous = Preferences(store: old)
    previous.shortcut = .forceClick
    previous.language = .russian
    previous.mode = .hold
    previous.output = .onRelease
    previous.dictationSounds = false
    old.set("unused", forKey: "unrelated")
    store.set("en", forKey: "language")

    Preferences.migrateSettings(in: store, from: oldName)
    let migrated = Preferences(store: store)
    #expect(migrated.shortcut == .forceClick)
    #expect(migrated.language == .english)
    #expect(migrated.mode == .hold)
    #expect(migrated.output == .onRelease)
    #expect(!migrated.dictationSounds)
    #expect(store.object(forKey: "unrelated") == nil)

    store.removeObject(forKey: "shortcut")
    Preferences.migrateSettings(in: store, from: oldName)
    #expect(Preferences(store: store).shortcut == .initial)
    #expect(Preferences(store: old).shortcut == .forceClick)
}

@MainActor @Test func automaticLanguageReplacesTheRetiredLanguage() {
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    store.set("uk", forKey: "language")
    #expect(Preferences(store: store).language == .automatic)
    #expect(store.string(forKey: "language") == "auto")
    #expect(Language.allCases == [.automatic, .english, .russian])
    #expect(Language(rawValue: "uk") == nil)
}

@MainActor @Test func glassMenuResizesBelowItsAnchorAndCancelsShortcutCapture() throws {
    _ = NSApplication.shared
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    let panel = SettingsPanel(settings: settings)
    let window = SettingsWindow()
    window.contentViewController = panel
    defer { window.dismiss() }
    #expect(!window.isOpaque && window.backgroundColor == .clear)
    #expect(window.hasShadow && window.canBecomeKey)
    #if compiler(>=6.2)
    if #available(macOS 26, *) {
        let glass = try #require(window.contentView as? NSGlassEffectView)
        #expect(glass.style == .regular)
        #expect(glass.tintColor == nil)
        let content = try #require(glass.contentView)
        #expect(content.isMember(of: NSView.self))
    }
    #endif

    window.fitMenu()
    let initial = window.frame
    #expect(initial.size == panel.preferredContentSize)
    panel.showError("This shortcut is already taken. Choose a different shortcut and try again.")
    #expect(window.frame.maxY == initial.maxY)
    #expect(window.frame.height > initial.height)
    panel.showError(nil)
    #expect(window.frame == initial)

    var restored: [Shortcut] = []
    panel.onRegister = { restored.append($0) }
    panel.startRecordingShortcut()
    window.cancelOperation(nil)
    #expect(restored == [settings.shortcut])
}

@MainActor @Test func settingsFitAndCaptureALocalKey() async throws {
    _ = NSApplication.shared
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    let panel = SettingsPanel(settings: settings)
    _ = panel.view
    let size = panel.preferredContentSize
    #expect(size.width >= 300 && size.width < 380)
    #expect(size.height >= 220 && size.height < 500)
    let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentViewController = panel
    panel.view.frame = NSRect(origin: .zero, size: size)
    window.contentView?.layoutSubtreeIfNeeded()
    var registered: [Shortcut] = []
    panel.onRegister = { registered.append($0) }
    defer { panel.cancelShortcut() }

    // Only the test application's local recorder sees these events.
    func key(_ code: Int, modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) throws {
        NSApp.sendEvent(try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
            isARepeat: false, keyCode: UInt16(code))))
    }

    func preview(_ prefix: String = "") throws {
        guard let folder = ProcessInfo.processInfo.environment["TINYSR_PREVIEW"] else { return }
        window.setContentSize(panel.preferredContentSize)
        window.contentView?.layoutSubtreeIfNeeded()
        let path = URL(fileURLWithPath: folder, isDirectory: true)
        for (appearance, title) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = NSColor.windowBackgroundColor
            // The compositor draws glass separately. Cache the controls inside it.
            let view = try #require(descendants(panel.view).first { $0 is NSStackView })
            view.wantsLayer = true
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            view.displayIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let data = try #require(image.representation(using: .png, properties: [:]))
            try data.write(to: path.appendingPathComponent("settings-\(prefix)\(title).png"))
        }
    }

    func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
    let views = descendants(panel.view)
    let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
    let rows = ["Language", "Dictation sounds", "Microphone", "Accessibility", "Shortcut", "Mode", "Output"]
    for label in views.compactMap({ $0 as? NSTextField }) where rows.contains(label.stringValue) {
        #expect(label.textColor == .labelColor)
        #expect(label.frame.width >= label.intrinsicContentSize.width)
    }
    #expect(labels.filter(rows.contains) == rows)
    let buttonTitles = views.compactMap { ($0 as? NSButton)?.title }
    #expect(buttonTitles.contains("Quit"))
    #expect(!buttonTitles.contains("Copy last text"))
    let segments = views.compactMap { $0 as? NSSegmentedControl }
    let mode = try #require(segments.first { $0.accessibilityLabel() == "Recording mode" })
    #expect(mode.segmentCount == 2)
    #expect((0..<2).map { mode.label(forSegment: $0) } == ["Hold to talk", "Toggle"])
    #expect(mode.selectedSegment == 1)
    let output = try #require(segments.first { $0.accessibilityLabel() == "Text output" })
    #expect((0..<2).map { output.label(forSegment: $0) } == ["Live", "On Release"])
    #expect(output.selectedSegment == 0)
    #expect(output.frame.width == mode.frame.width)
    let choices = try #require(segments.first { $0.accessibilityLabel() == "Speech language" })
    #expect(choices.segmentCount == 3)
    #expect((0..<choices.segmentCount).map { choices.label(forSegment: $0) } == ["Auto", "🇺🇸", "🇷🇺"])
    #expect(choices.toolTip(forSegment: 0) == "Auto-detect English or Russian")
    #expect(choices.toolTip(forSegment: 1) == "English")
    try preview()
    let sound = try #require(views.compactMap { $0 as? NSSwitch }.first {
        $0.accessibilityLabel() == "Dictation sounds"
    })
    #expect(sound.state == .on)
    sound.state = .off
    sound.sendAction(sound.action, to: sound.target)
    #expect(!Preferences(store: store).dictationSounds)
    output.selectedSegment = 1
    output.sendAction(output.action, to: output.target)
    #expect(Preferences(store: store).output == .onRelease)
    #expect(settings.mode == .toggle)
    mode.selectedSegment = 0
    mode.sendAction(mode.action, to: mode.target)
    #expect(Preferences(store: store).mode == .hold)
    #expect(!settings.dictationSounds)
    #expect(settings.output == .onRelease)
    output.selectedSegment = 0
    output.sendAction(output.action, to: output.target)
    #expect(Preferences(store: store).output == .live)
    #expect(settings.mode == .hold)
    mode.selectedSegment = 1
    mode.sendAction(mode.action, to: mode.target)
    #expect(Preferences(store: store).mode == .toggle)
    for (index, language) in Language.allCases.enumerated() {
        choices.selectedSegment = index
        choices.sendAction(choices.action, to: choices.target)
        #expect(Preferences(store: store).language == language)
    }

    let shortcut = try #require(views.compactMap { $0 as? NSButton }.first {
        $0.accessibilityLabel() == "Change dictation shortcut"
    })
    func click(_ type: NSEvent.EventType) throws {
        let point = NSPoint(x: shortcut.bounds.midX, y: shortcut.bounds.midY)
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: shortcut.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }

    panel.startRecordingShortcut()
    #expect(shortcut.title == "Listening…")
    #expect(!buttonTitles.contains("Use Force Click"))
    #expect(panel.preferredContentSize == size)
    #expect(!views.contains { ($0 as? NSTextField)?.stringValue.contains("Press two keys") == true })
    try preview("capture-")
    try key(kVK_ANSI_X)
    try key(kVK_ANSI_X, type: .keyUp)
    try await Task.sleep(for: .seconds(GestureMatcher.interval + 0.1))
    #expect(registered.isEmpty)
    #expect(panel.preferredContentSize == size)
    #expect(shortcut.title == "Listening…")
    try key(kVK_F17, modifiers: .function)
    try key(kVK_F17, modifiers: .function, type: .keyUp)
    // Speech integration tests can occupy the main actor during shortcut capture.
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while registered.isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(registered.last?.display == "F17")
    panel.startRecordingShortcut()
    try key(kVK_Escape)
    #expect(registered.last?.display == "F17")
    #expect(registered.count == 2)
    panel.startRecordingShortcut()
    try key(kVK_ANSI_X, modifiers: [.control, .option])
    #expect(settings.shortcut.display == "⌃⌥ X")
    #expect(registered.count == 3)
    panel.startRecordingShortcut()
    try key(kVK_ANSI_X)
    try key(kVK_Space)
    try key(kVK_Space, type: .keyUp)
    #expect(settings.shortcut.display == "X + Space")
    panel.startRecordingShortcut()
    try key(kVK_Space)
    try key(kVK_Space, type: .keyUp)
    try key(kVK_Space)
    #expect(settings.shortcut.display == "Space ×2")
    panel.startRecordingShortcut()
    try key(kVK_RightOption, modifiers: .option, type: .flagsChanged)
    try key(kVK_RightOption, type: .flagsChanged)
    try key(kVK_RightOption, modifiers: .option, type: .flagsChanged)
    #expect(settings.shortcut.display == "R⌥ ×2")
    panel.startRecordingShortcut()
    try key(kVK_Shift, modifiers: .shift, type: .flagsChanged)
    try key(kVK_Command, modifiers: [.shift, .command], type: .flagsChanged)
    try key(kVK_Command, modifiers: .shift, type: .flagsChanged)
    #expect(settings.shortcut.display == "L⇧ + L⌘")
    let previous = settings.shortcut
    panel.startRecordingShortcut()
    try click(.leftMouseDown)
    let light = ShortcutPressureEvent()
    light.level = 1
    NSApp.sendEvent(light)
    try click(.leftMouseUp)
    #expect(settings.shortcut == previous)
    #expect(shortcut.title == previous.display)
    panel.startRecordingShortcut()
    try click(.leftMouseDown)
    NSApp.sendEvent(ShortcutPressureEvent())
    let cancelled = ShortcutPressureEvent()
    cancelled.cancelled = true
    NSApp.sendEvent(cancelled)
    try click(.leftMouseUp)
    #expect(settings.shortcut == previous)
    panel.startRecordingShortcut()
    try click(.leftMouseDown)
    panel.recordForceClick()
    try key(kVK_Escape)
    try click(.leftMouseUp)
    #expect(settings.shortcut == previous)
    panel.startRecordingShortcut()
    let beforePress = registered.count
    try key(kVK_F17, modifiers: .function)
    try key(kVK_F17, modifiers: .function, type: .keyUp)
    try click(.leftMouseDown)
    try await Task.sleep(for: .seconds(GestureMatcher.interval + 0.1))
    NSApp.sendEvent(ShortcutPressureEvent())
    panel.recordForceClick()
    #expect(registered.count == beforePress)
    try click(.leftMouseUp)
    #expect(registered.count == beforePress + 1)
    #expect(settings.shortcut == .forceClick)
    #expect(registered.last == .forceClick)
    #expect(Preferences(store: store).shortcut == .forceClick)
    #expect(shortcut.title == "Force Click")
    #expect(panel.preferredContentSize == size)
    try preview("force-")

    // Both input paths must also work in isolation.
    for physical in [false, true] {
        panel.startRecordingShortcut()
        try key(kVK_ANSI_X, modifiers: [.control, .option])
        #expect(settings.shortcut != .forceClick)
        panel.startRecordingShortcut()
        try click(.leftMouseDown)
        if physical { panel.recordForceClick() }
        else { NSApp.sendEvent(ShortcutPressureEvent()) }
        try click(.leftMouseUp)
        #expect(settings.shortcut == .forceClick)
    }
}

@MainActor @Test func dictationSoundsDefaultOnAndRespectPreviousMute() {
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    #expect(settings.dictationSounds)
    store.set(false, forKey: "completionSound")
    #expect(!Preferences(store: store).dictationSounds)
    settings.dictationSounds = true
    let restored = Preferences(store: store)
    #expect(restored.dictationSounds)
    restored.dictationSounds = false
    #expect(!Preferences(store: store).dictationSounds)
}
