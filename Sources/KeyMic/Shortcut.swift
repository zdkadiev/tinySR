import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable, Sendable {
    let code: UInt16
    let modifiers: UInt32
    let key: String

    static let initial = Shortcut(code: UInt16(kVK_Space), modifiers: UInt32(optionKey), key: "Space")

    var display: String {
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

    static func recorded(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Shortcut? {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        let number = Int(code)
        if let index = functionKeys.firstIndex(of: number) {
            return Shortcut(code: code, modifiers: mask, key: "F\(index + 1)")
        }
        // Unmodified typing and the paste shortcut must always reach the focused app.
        guard mask & UInt32(optionKey | controlKey | cmdKey) != 0,
              number != kVK_Escape,
              !(mask == UInt32(cmdKey) && [kVK_ANSI_V, kVK_ANSI_C, kVK_ANSI_X, kVK_ANSI_Q].contains(number))
        else { return nil }

        let names = [
            kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
            kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_DownArrow: "↓", kVK_UpArrow: "↑", kVK_Home: "Home", kVK_End: "End",
            kVK_PageUp: "Page Up", kVK_PageDown: "Page Down"
        ]
        guard let label = names[number] ?? characters?.uppercased(), !label.isEmpty else { return nil }
        return Shortcut(code: code, modifiers: mask, key: label)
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

@MainActor
final class GlobalShortcut {
    enum Failure: LocalizedError {
        case occupied
        case registration(OSStatus)

        var errorDescription: String? {
            switch self {
            case .occupied: "That shortcut is in use. Try another."
            case .registration(let status): "Shortcut unavailable (\(status)). Choose another."
            }
        }
    }

    private static let signature: OSType = 0x4B4D4943 // KMIC
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var generation: UInt32 = 0
    var onEvent: ((Bool) -> Void)?

    func register(_ shortcut: Shortcut) throws {
        if handler == nil { try installHandler() }
        unregister()
        generation &+= 1
        let identifier = EventHotKeyID(signature: Self.signature, id: generation)
        let result = RegisterEventHotKey(
            UInt32(shortcut.code), shortcut.modifiers, identifier, GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &registration
        )
        if result == eventHotKeyExistsErr { throw Failure.occupied }
        if result != noErr { throw Failure.registration(result) }
    }

    func unregister() {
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
                guard key.signature == GlobalShortcut.signature, key.id == owner.generation,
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
