import AppKit
import Carbon.HIToolbox

enum Shortcut: Codable, Equatable, Sendable {
    struct Key: Codable, Equatable, Sendable {
        let code: UInt16
        let label: String
    }

    case hotkey(code: UInt16, modifiers: UInt32, key: String)
    case gesture(Key, Key)
    case forceClick

    static let initial = Shortcut.hotkey(code: UInt16(kVK_Space), modifiers: UInt32(optionKey), key: "Space")

    static func restore(_ data: Data) -> Shortcut? {
        struct Legacy: Decodable {
            let code: UInt16
            let modifiers: UInt32
            let key: String
        }
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(Shortcut.self, from: data) { return saved }
        guard let old = try? decoder.decode(Legacy.self, from: data) else { return nil }
        return .hotkey(code: old.code, modifiers: old.modifiers, key: old.key)
    }

    var display: String {
        switch self {
        case .forceClick: return "Force Click"
        case .gesture(let a, let b):
            return a.code == b.code ? "\(a.label) ×2" : "\(a.label) + \(b.label)"
        case .hotkey(_, let modifiers, let key):
            return Self.hotkeyLabel(modifiers, key: key)
        }
    }

    private static func hotkeyLabel(_ modifiers: UInt32, key: String) -> String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix.isEmpty ? key : prefix + " " + key
    }

    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    private static let names = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_DownArrow: "↓", kVK_UpArrow: "↑", kVK_Home: "Home", kVK_End: "End",
        kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_Escape: "Esc",
        kVK_Command: "L⌘", kVK_RightCommand: "R⌘", kVK_Option: "L⌥", kVK_RightOption: "R⌥",
        kVK_Control: "L⌃", kVK_RightControl: "R⌃", kVK_Shift: "L⇧", kVK_RightShift: "R⇧",
        kVK_Function: "Fn", kVK_CapsLock: "Caps Lock", kVK_ANSI_KeypadEnter: "Enter"
    ]

    static func label(code: UInt16, characters: String?) -> String {
        if let index = functionKeys.firstIndex(of: Int(code)) { return "F\(index + 1)" }
        if let name = names[Int(code)] { return name }
        if let characters, !characters.isEmpty { return characters.uppercased() }
        return "Key \(code)"
    }

    static func recorded(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Shortcut? {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        guard mask != 0 || functionKeys.contains(Int(code)) else { return nil }
        return .hotkey(code: code, modifiers: mask, key: label(code: code, characters: characters))
    }
}

enum PressMode: String, Sendable {
    case hold, toggle
}

struct ShortcutGate {
    enum Action { case start, finish }
    private var isDown = false

    mutating func handle(down: Bool, mode: PressMode, recording: Bool) -> Action? {
        guard down != isDown else { return nil }
        isDown = down
        if down {
            if !recording { return .start }
            return mode == .toggle ? .finish : nil
        }
        return mode == .hold && recording ? .finish : nil
    }
}

/// Only one trigger per physical click, even when pressure oscillates around stage 2.
struct ForceClickTracker {
    private var armed = true
    private var pressed = false

    mutating func update(stage: Int) -> Bool? {
        if stage == 0 { armed = true }
        if stage == 2, armed {
            armed = false
            pressed = true
            return true
        }
        if stage < 2, pressed {
            pressed = false
            return false
        }
        return nil
    }
}

@MainActor
final class GlobalShortcut {
    enum Failure: LocalizedError {
        case accessibility
        case occupied
        case registration(OSStatus)

        var errorDescription: String? {
            switch self {
            case .accessibility: "Enable Accessibility to use this shortcut."
            case .occupied: "That shortcut is in use. Try another."
            case .registration(let status): "Shortcut unavailable (\(status)). Choose another."
            }
        }
    }

    private let signature: OSType
    init(undo: Bool = false) {
        signature = undo ? 0x5459554E : 0x54595352
    }
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var gestureTap: GestureTap?
    private var pressureMonitor: Any?
    private var trackpad: TrackpadPressure?
    private var pressure = ForceClickTracker()
    private var generation: UInt32 = 0
    var onEvent: ((Bool) -> Void)?

    func beginCapture(onForceClick: @escaping @MainActor @Sendable () -> Void) {
        unregister()
        generation &+= 1
        observeTrackpad { down in
            if down { onForceClick() }
        }
    }

    private func observeTrackpad(_ onEdge: @escaping @MainActor @Sendable (Bool) -> Void) {
        let current = generation
        trackpad = TrackpadPressure { [weak self] down in
            guard let self, self.generation == current, self.trackpad != nil else { return }
            onEdge(down)
        }
    }

    func register(_ shortcut: Shortcut) throws {
        unregister()
        generation &+= 1
        let current = generation
        switch shortcut {
        case .forceClick:
            // Combine physical pressure with AppKit events in the same
            // tracker so a click seen by both paths toggles only once.
            observeTrackpad { [weak self] down in
                self?.handlePressure(stage: down ? 2 : 0)
            }
            pressureMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.pressure, .leftMouseUp]) { [weak self] event in
                guard let self, self.generation == current, self.pressureMonitor != nil else { return }
                if event.type == .leftMouseUp {
                    self.trackpad?.reset()
                    self.handlePressure(stage: 0)
                } else if event.phase == .cancelled || event.phase == .ended {
                    self.handlePressure(stage: 0)
                } else {
                    self.handlePressure(stage: event.stage)
                }
            }
            guard pressureMonitor != nil || trackpad != nil else {
                throw Failure.registration(OSStatus(eventNotHandledErr))
            }
        case .gesture(let first, let second):
            let tap = GestureTap(first: first.code, second: second.code) { [weak self] down in
                guard let self, self.generation == current, self.gestureTap != nil else { return }
                self.onEvent?(down)
            }
            try tap.install()
            gestureTap = tap
        case .hotkey(let code, let modifiers, _):
            try registerHotkey(code, modifiers: modifiers)
        }
    }

    private func handlePressure(stage: Int) {
        if let down = pressure.update(stage: stage) { onEvent?(down) }
    }

    private func registerHotkey(_ code: UInt16, modifiers: UInt32) throws {
        if handler == nil { try installHandler() }
        let identifier = EventHotKeyID(signature: signature, id: generation)
        let result = RegisterEventHotKey(
            UInt32(code), modifiers, identifier, GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &registration
        )
        if result == eventHotKeyExistsErr { throw Failure.occupied }
        if result != noErr { throw Failure.registration(result) }
    }

    func resetGesture() {
        trackpad?.reset()
        pressure = ForceClickTracker()
        gestureTap?.reset()
    }

    func unregister() {
        trackpad?.invalidate()
        trackpad = nil
        if let pressureMonitor { NSEvent.removeMonitor(pressureMonitor) }
        pressureMonitor = nil
        pressure = ForceClickTracker()
        gestureTap?.invalidate()
        gestureTap = nil
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }

    func invalidate() {
        unregister()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func installHandler() throws {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key
            )
            guard status == noErr else { return status }
            let owner = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            let down = GetEventKind(event) == kEventHotKeyPressed
            return MainActor.assumeIsolated {
                guard key.signature == owner.signature, key.id == owner.generation,
                      owner.registration != nil else { return OSStatus(eventNotHandledErr) }
                owner.onEvent?(down)
                return noErr
            }
        }
        let result = InstallEventHandler(
            GetApplicationEventTarget(), callback, events.count, &events,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        if result != noErr { throw Failure.registration(result) }
    }
}
