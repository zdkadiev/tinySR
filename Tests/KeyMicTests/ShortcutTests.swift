import AppKit
import Carbon.HIToolbox
import Testing
@testable import KeyMic

@Test func holdRequiresMatchingEdges() {
    var gate = ShortcutGate()
    #expect(gate.handle(down: false, mode: .hold, recording: false) == nil)
    #expect(gate.handle(down: true, mode: .hold, recording: false) == .start)
    #expect(gate.handle(down: true, mode: .hold, recording: true) == nil)
    #expect(gate.handle(down: false, mode: .hold, recording: true) == .finish)
    #expect(gate.handle(down: false, mode: .hold, recording: true) == nil)
}

@Test func toggleOnlyRespondsToNewPresses() {
    var gate = ShortcutGate()
    #expect(gate.handle(down: true, mode: .toggle, recording: false) == .start)
    #expect(gate.handle(down: true, mode: .toggle, recording: true) == nil)
    #expect(gate.handle(down: false, mode: .toggle, recording: true) == nil)
    #expect(gate.handle(down: true, mode: .toggle, recording: true) == .finish)
    #expect(gate.handle(down: false, mode: .toggle, recording: false) == nil)
}

@Test func cancellationDoesNotFinishTwice() {
    var gate = ShortcutGate()
    _ = gate.handle(down: true, mode: .hold, recording: false)
    #expect(gate.handle(down: false, mode: .hold, recording: false) == nil)
    #expect(gate.handle(down: true, mode: .hold, recording: false) == .start)
}

@Test func capturesFunctionKeysAndChords() throws {
    let chord = Shortcut.recorded(code: UInt16(kVK_Space), flags: [.option, .capsLock], characters: " ")
    #expect(chord == .initial)
    #expect(chord?.display == "⌥ Space")
    let alternate = try #require(Shortcut.recorded(code: 0, flags: [.control, .command], characters: "a"))
    #expect(alternate.display == "⌃⌘ A")
    #expect(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(alternate)) == alternate)
    let single = Shortcut.recorded(code: UInt16(kVK_F18), flags: .function, characters: nil)
    #expect(single?.display == "F18")
    #expect(single?.modifiers == 0)
}

@Test func protectsTypingAndPaste() {
    #expect(Shortcut.recorded(code: 0, flags: [], characters: "a") == nil)
    #expect(Shortcut.recorded(code: 0, flags: [.shift], characters: "A") == nil)
    #expect(Shortcut.recorded(code: UInt16(kVK_ANSI_V), flags: .command, characters: "v") == nil)
    #expect(Shortcut.recorded(code: UInt16(kVK_Escape), flags: .option, characters: nil) == nil)
}

@MainActor @Test func registeredShortcutDeliversBothEdgesAndUnregisters() throws {
    _ = NSApplication.shared
    let hotkey = GlobalShortcut()
    defer { hotkey.invalidate() }
    // Reserve an unlikely, short-lived test shortcut. Events stay in this process.
    let key = Shortcut(code: UInt16(kVK_F19), modifiers: UInt32(controlKey | optionKey | shiftKey), key: "F19")
    try hotkey.register(key)
    var edges = [Bool]()
    hotkey.onEvent = { edges.append($0) }
    func send(_ kind: Int, id: UInt32) throws {
        var event: EventRef?
        let status = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(),
                                 EventAttributes(kEventAttributeNone), &event)
        try #require(status == noErr)
        let created = try #require(event)
        defer { ReleaseEvent(created) }
        var identifier = EventHotKeyID(signature: 0x4B4D4943, id: id)
        try #require(SetEventParameter(created, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &identifier) == noErr)
        SendEventToEventTarget(created, GetApplicationEventTarget())
    }
    try send(kEventHotKeyPressed, id: 1)
    try send(kEventHotKeyReleased, id: 1)
    #expect(edges == [true, false])
    hotkey.unregister()
    try send(kEventHotKeyPressed, id: 1)
    #expect(edges.count == 2)
    try hotkey.register(key)
    try send(kEventHotKeyPressed, id: 1)
    try send(kEventHotKeyPressed, id: 2)
    #expect(edges == [true, false, true])
}
