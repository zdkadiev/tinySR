import AppKit
import Carbon.HIToolbox
import Testing
@testable import KeyMic

@MainActor
private func temporaryPreferences() -> (String, UserDefaults) {
    let name = "KeyMic.Tests.\(UUID().uuidString)"
    return (name, UserDefaults(suiteName: name)!)
}

@MainActor @Test func preferencesSurviveRelaunch() {
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    #expect(settings.mode == .toggle)
    #expect(settings.liveTyping)
    settings.liveTyping = false
    #expect(settings.shortcut == .initial)
    #expect(settings.language == .automatic)
    settings.mode = .hold
    settings.language = .russian
    settings.shortcut = Shortcut(code: UInt16(kVK_F17), modifiers: 0, key: "F17")
    let next = Preferences(store: store)
    #expect(next.mode == .hold)
    #expect(!next.liveTyping)
    #expect(next.language == .russian)
    #expect(next.shortcut == settings.shortcut)
    store.set(Data([0]), forKey: "shortcut")
    #expect(Preferences(store: store).shortcut == .initial)
}

@MainActor @Test func settingsFitAndCaptureALocalKey() throws {
    _ = NSApplication.shared
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    let panel = SettingsPanel(settings: settings)
    _ = panel.view
    let size = panel.preferredContentSize
    #expect(size.width >= 300 && size.width < 380)
    #expect(size.height >= 270 && size.height < 500)
    let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentViewController = panel
    panel.view.frame = NSRect(origin: .zero, size: size)
    window.contentView?.layoutSubtreeIfNeeded()
    var registered: [Shortcut] = []
    panel.onRegister = { registered.append($0) }
    defer { panel.cancelShortcut() }

    // Only the test application's local recorder sees these events.
    func key(_ code: Int, modifiers: NSEvent.ModifierFlags = []) throws {
        NSApp.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
            isARepeat: false, keyCode: UInt16(code))))
    }

    if let folder = ProcessInfo.processInfo.environment["KEYMIC_PREVIEW"] {
        let path = URL(fileURLWithPath: folder, isDirectory: true)
        let icon = path.appendingPathComponent("KeyMic.icns")
        if let appIcon = NSImage(contentsOf: icon) {
            func applyIcon(_ node: NSView) {
                if let image = node as? NSImageView, image.bounds.height == 43 { image.image = appIcon }
                node.subviews.forEach(applyIcon)
            }
            applyIcon(panel.view)
        }
        for (appearance, title) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = NSColor.windowBackgroundColor
            let view = panel.view
            view.wantsLayer = true
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            view.displayIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let data = try #require(image.representation(using: .png, properties: [:]))
            try data.write(to: path.appendingPathComponent("settings-\(title).png"))
        }
    }

    panel.startRecordingShortcut()
    try key(kVK_ANSI_X)
    #expect(registered.isEmpty)
    try key(kVK_F17, modifiers: .function)
    #expect(registered.last?.display == "F17")
    panel.startRecordingShortcut()
    try key(kVK_Escape)
    #expect(registered.last?.display == "F17")
    #expect(registered.count == 2)
    panel.startRecordingShortcut()
    try key(kVK_ANSI_X, modifiers: [.control, .option])
    #expect(settings.shortcut.display == "⌃⌥ X")
    #expect(registered.count == 3)
}

@MainActor @Test func completionSoundRequiresAnOptInAndPersists() {
    let (name, store) = temporaryPreferences()
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    #expect(!settings.completionSound)
    settings.completionSound = true
    let restored = Preferences(store: store)
    #expect(restored.completionSound)
    restored.completionSound = false
    #expect(!Preferences(store: store).completionSound)
}
