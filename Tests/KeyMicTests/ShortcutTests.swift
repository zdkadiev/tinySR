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
    #expect(single == .hotkey(code: UInt16(kVK_F18), modifiers: 0, key: "F18"))
}

@Test func singleLettersRequireAnotherKeyOrADoubleTap() {
    #expect(Shortcut.recorded(code: 0, flags: [], characters: "a") == nil)
    #expect(Shortcut.recorded(code: 0, flags: [.shift], characters: "A")?.display == "⇧ A")
    #expect(Shortcut.recorded(code: UInt16(kVK_ANSI_V), flags: .command, characters: "v")?.display == "⌘ V")
    #expect(Shortcut.recorded(code: UInt16(kVK_Escape), flags: .option, characters: nil)?.display == "⌥ Esc")
}

@MainActor @Test func registeredShortcutDeliversBothEdgesAndUnregisters() throws {
    _ = NSApplication.shared
    let hotkey = GlobalShortcut()
    defer { hotkey.invalidate() }
    // Reserve an unlikely, short-lived test shortcut. Events stay in this process.
    let key = Shortcut.hotkey(code: UInt16(kVK_F19), modifiers: UInt32(controlKey | optionKey | shiftKey), key: "F19")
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

@Test func oldPreferencesAndNewGesturesRoundTrip() throws {
    let legacy = Data(#"{"key":"Space","code":49,"modifiers":2048}"#.utf8)
    #expect(Shortcut.restore(legacy) == .initial)
    let right = Shortcut.Key(code: UInt16(kVK_RightCommand), label: "R⌘")
    let shift = Shortcut.Key(code: UInt16(kVK_Shift), label: "L⇧")
    for shortcut in [Shortcut.gesture(right, right), .gesture(shift, right), .forceClick, .initial] {
        let saved = try JSONEncoder().encode(shortcut)
        #expect(Shortcut.restore(saved) == shortcut)
    }
    #expect(Shortcut.gesture(right, right).display == "R⌘ ×2")
    #expect(Shortcut.gesture(shift, right).display == "L⇧ + R⌘")
}

@Test func chordAcceptsEitherOrderAndFinishesOnFirstRelease() {
    for order: [UInt16] in [[1, 2], [2, 1]] {
        for release: [UInt16] in [[1, 2], [2, 1]] {
            var matcher = GestureMatcher(first: 1, second: 2)
            #expect(matcher.handle(code: order[0], down: true) == .wait)
            #expect(matcher.handle(code: order[1], down: true) == .start)
            #expect(matcher.handle(code: order[0], down: true, repeating: true) == .consume)
            #expect(matcher.handle(code: 3, down: true) == .pass)
            #expect(matcher.handle(code: release[0], down: false) == .finish)
            #expect(matcher.handle(code: release[1], down: false) == .consume)
            #expect(matcher.handle(code: order[0], down: true) == .wait)
            #expect(matcher.handle(code: order[0], down: false) == .pass)
        }
    }
}

@Test func doubleTapRequiresReleaseAndRejectsLateOrInterruptedTaps() {
    var matcher = GestureMatcher(first: 1, second: 1)
    #expect(matcher.handle(code: 1, down: true) == .wait)
    #expect(matcher.handle(code: 1, down: true, repeating: true) == .pass)
    #expect(matcher.handle(code: 1, down: false) == .pass)
    #expect(matcher.handle(code: 1, down: true) == .wait)
    #expect(matcher.handle(code: 1, down: false) == .wait)
    matcher.expire()
    #expect(matcher.handle(code: 1, down: true) == .wait)
    #expect(matcher.handle(code: 1, down: false) == .wait)
    #expect(matcher.handle(code: 7, down: true) == .pass)
    #expect(matcher.handle(code: 1, down: true) == .wait)
    #expect(matcher.handle(code: 1, down: false) == .wait)
    #expect(matcher.handle(code: 1, down: true) == .start)
    #expect(matcher.handle(code: 1, down: true, repeating: true) == .consume)
    #expect(matcher.handle(code: 1, down: false) == .finish)
}

@Test func forceClickIgnoresLightClicksAndPressureJitter() {
    var force = ForceClickTracker()
    let edges = [1, 1, 0, 1, 2, 2, 1, 2, 0, 0, 1, 2, 0].compactMap { force.update(stage: $0) }
    #expect(edges == [true, false, true, false])
    for mode in [PressMode.hold, .toggle] {
        var gate = ShortcutGate()
        var recording = false
        let actions = edges.compactMap { down in
            let action = gate.handle(down: down, mode: mode, recording: recording)
            if let action { recording = action == .start }
            return action
        }
        #expect(actions == (mode == .hold ? [.start, .finish, .start, .finish] : [.start, .finish]))
    }
}

@Test func modifierSidesKeepTheirOwnReleaseEdges() {
    let both = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK))
    let right = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCMDKEYMASK))
    #expect(modifierDown(UInt16(kVK_Command), flags: both.union(.command)))
    #expect(!modifierDown(UInt16(kVK_Command), flags: right.union(.command)))
    #expect(modifierDown(UInt16(kVK_RightCommand), flags: right.union(.command)))
    #expect(modifierDown(UInt16(kVK_Function), flags: .function))
    #expect(!modifierDown(UInt16(kVK_Function), flags: []))
}

@Test func unrelatedModifiedTypingDoesNotStartAGesture() {
    var plain = GestureMatcher(first: 0, second: 1)
    #expect(plain.handle(code: 0, down: true, flags: .command) == .pass)
    #expect(plain.handle(code: 1, down: true, flags: .command) == .pass)

    var mixed = GestureMatcher(first: 0, second: UInt16(kVK_RightOption))
    #expect(mixed.handle(code: UInt16(kVK_RightOption), down: true, flags: .option) == .wait)
    #expect(mixed.handle(code: 0, down: true, flags: .option) == .start)
    #expect(mixed.handle(code: 0, down: false, flags: [.option, .shift]) == .finish)
}

@Test func pendingGestureStaysInTheOriginalAppAndTimeWindow() {
    let window = GestureWindow(pid: 42, began: 1_000_000_000)
    #expect(window.accepts(1_350_000_000, in: 42))
    #expect(!window.accepts(1_350_000_001, in: 42))
    #expect(!window.accepts(999_999_999, in: 42))
    #expect(!window.accepts(1_010_000_000, in: 90))
    #expect(!window.accepts(1_010_000_000, in: nil))
}

@Test func physicalPressureRequiresClickAndRejectsBriefSpikes() {
    var press = TrackpadPress()
    #expect(press.update(force: 1300, clicked: false, time: 0) == nil)
    #expect(press.update(force: 200, clicked: true, time: 0.1) == nil)
    #expect(press.update(force: 950, clicked: true, time: 0.12) == nil)
    #expect(press.update(force: 160, clicked: true, time: 0.16) == nil)
    #expect(press.update(force: 0, clicked: false, time: 0.2) == nil)
    #expect(press.update(force: .infinity, clicked: true, time: 0.3) == nil)
}

@Test func sustainedPressureAndDeepClicksDeliverOnePairOfEdges() {
    var press = TrackpadPress()
    #expect(press.update(force: 430, clicked: true, time: 1) == nil)
    #expect(press.update(force: 717, clicked: true, time: 1.08) == true)
    #expect(press.update(force: 360, clicked: true, time: 1.1) == nil)
    #expect(press.update(force: 160, clicked: true, time: 1.2) == false)
    #expect(press.update(force: 1300, clicked: true, time: 1.3) == nil)
    #expect(press.update(force: 0, clicked: false, time: 1.4) == nil)
    #expect(press.update(force: 1232, clicked: true, time: 1.5) == true)
    #expect(press.update(force: 0, clicked: false, time: 1.6) == false)
}

@Test func nativeAndPhysicalForceClickEventsShareOneTrigger() {
    var tracker = ForceClickTracker()
    let edges = [1, 2, 2, 2, 1, 0, 0].compactMap { tracker.update(stage: $0) }
    #expect(edges == [true, false])
}
