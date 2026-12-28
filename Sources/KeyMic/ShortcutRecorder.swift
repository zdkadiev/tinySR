import AppKit
import Carbon.HIToolbox

// flagsChanged has no up/down bit. Use the side-specific mask when both
// modifiers of one family are held, and the aggregate for synthetic events.
func modifierDown(_ code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
    func pressed(_ family: NSEvent.ModifierFlags, _ left: Int32, _ right: Int32, _ isLeft: Bool) -> Bool {
        let sides = flags.rawValue & UInt(left | right)
        return sides == 0 ? flags.contains(family) : sides & UInt(isLeft ? left : right) != 0
    }

    switch Int(code) {
    case kVK_Command, kVK_RightCommand:
        return pressed(.command, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK, code == kVK_Command)
    case kVK_Option, kVK_RightOption:
        return pressed(.option, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK, code == kVK_Option)
    case kVK_Control, kVK_RightControl:
        return pressed(.control, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK, code == kVK_Control)
    case kVK_Shift, kVK_RightShift:
        return pressed(.shift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK, code == kVK_Shift)
    case kVK_Function: return flags.contains(.function)
    case kVK_CapsLock: return flags.contains(.capsLock)
    default: return false
    }
}

struct ShortcutRecorder {
    private var held: [Shortcut.Key] = []
    private var firstTap: Shortcut.Key?
    private var candidate: Shortcut?
    private var started: TimeInterval = 0
    var waiting: Bool { firstTap != nil }

    mutating func record(_ event: NSEvent) -> Shortcut? {
        let flags = event.type == .flagsChanged
        let down = flags ? modifierDown(event.keyCode, flags: event.modifierFlags) : event.type == .keyDown
        if !down {
            guard let index = held.firstIndex(where: { $0.code == event.keyCode }) else { return nil }
            let released = held.remove(at: index)
            if case .gesture = candidate { return candidate }
            guard event.timestamp - started <= GestureMatcher.interval else { return candidate }
            firstTap = released
            return nil
        }

        guard !held.contains(where: { $0.code == event.keyCode }) else { return nil }
        let characters = flags ? nil : event.charactersIgnoringModifiers
        let key = Shortcut.Key(code: event.keyCode, label: Shortcut.label(code: event.keyCode, characters: characters))
        if let firstTap {
            self.firstTap = nil
            if firstTap.code == key.code && event.timestamp - started <= GestureMatcher.interval {
                return .gesture(key, key)
            }
            candidate = nil
        }
        if held.isEmpty { started = event.timestamp }
        if !flags, !event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty,
           let simple = Shortcut.recorded(code: key.code, flags: event.modifierFlags, characters: characters) {
            return simple
        }
        if let first = held.first {
            candidate = .gesture(first, key)
        } else if !flags {
            candidate = Shortcut.recorded(code: key.code, flags: [], characters: characters)
        }
        held.append(key)
        return nil
    }

    mutating func timeout() -> Shortcut? {
        defer { self = ShortcutRecorder() }
        return candidate
    }
}
