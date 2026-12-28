import AppKit
import Carbon.HIToolbox

/// Match only the configured physical keys. The first release ends a chord.
/// A double tap needs a real release before the second press.
struct GestureMatcher {
    static let interval: TimeInterval = 0.35
    enum Decision { case pass, wait, start, finish, consume }

    let first: UInt16
    let second: UInt16
    private var pending: UInt16?
    private var released = false
    private var consumed = Set<UInt16>()
    private var active = false
    private let excludedModifiers: NSEvent.ModifierFlags

    init(first: UInt16, second: UInt16) {
        self.first = first
        self.second = second
        var excluded: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        for code in [first, second] {
            switch Int(code) {
            case kVK_Command, kVK_RightCommand: excluded.remove(.command)
            case kVK_Option, kVK_RightOption: excluded.remove(.option)
            case kVK_Control, kVK_RightControl: excluded.remove(.control)
            case kVK_Shift, kVK_RightShift: excluded.remove(.shift)
            default: break
            }
        }
        excludedModifiers = excluded
    }

    mutating func expire() {
        pending = nil
        released = false
    }

    mutating func handle(code: UInt16, down: Bool, repeating: Bool = false,
                         flags: NSEvent.ModifierFlags = []) -> Decision {
        if consumed.contains(code) {
            if down { return .consume }
            consumed.remove(code)
            guard active else { return .consume }
            active = false
            return .finish
        }
        guard code == first || code == second, !repeating, consumed.isEmpty,
              flags.intersection(excludedModifiers).isEmpty else {
            expire()
            return .pass
        }
        if let pending {
            if !down, first == second, !released {
                released = true
                return .wait
            }
            if down, first == second ? released : pending != code {
                consumed = [first, second]
                active = true
                expire()
                return .start
            }
            expire()
            return .pass
        }
        guard down else { return .pass }
        pending = code
        return .wait
    }
}

/// Use event time too, since the main run loop can deliver a timer late.
struct GestureWindow {
    let pid: pid_t
    let began: CGEventTimestamp

    func accepts(_ timestamp: CGEventTimestamp, in process: pid_t?) -> Bool {
        guard pid == process, timestamp >= began else { return false }
        return Double(timestamp - began) <= GestureMatcher.interval * 1_000_000_000
    }
}

/// Carbon cannot register two ordinary keys, modifier-only chords or taps.
/// Hold back only a possible shortcut key, forwarding it on a miss. Modifier
/// transitions always pass through so other apps keep the correct flag state.
@MainActor
final class GestureTap {
    private var matcher: GestureMatcher
    private let onEdge: (Bool) -> Void
    private var port: CFMachPort?
    private var timeout: Task<Void, Never>?
    private var buffered: [CGEvent] = []
    private var window: GestureWindow?

    init(first: UInt16, second: UInt16, onEdge: @escaping (Bool) -> Void) {
        matcher = GestureMatcher(first: first, second: second)
        self.onEdge = onEdge
    }

    func install() throws {
        guard AXIsProcessTrusted() else { throw GlobalShortcut.Failure.accessibility }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<GestureTap>.fromOpaque(context).takeUnretainedValue()
            let forward = MainActor.assumeIsolated {
                tap.receive(proxy, type: type, event: event)
            }
            return forward ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { throw GlobalShortcut.Failure.accessibility }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func reset() {
        clear()
        matcher = GestureMatcher(first: matcher.first, second: matcher.second)
    }

    func invalidate() {
        if let port { CFMachPortInvalidate(port) }
        port = nil
        reset()
    }

    private func receive(_ proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            emit(false)
            return true
        }
        if type == .leftMouseDown || type == .rightMouseDown {
            matcher.expire()
            forwardBuffered(proxy)
            return true
        }
        if let window, !window.accepts(event.timestamp, in: NSWorkspace.shared.frontmostApplication?.processIdentifier) {
            matcher.expire()
            forwardBuffered(proxy)
        }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let modifier = type == .flagsChanged
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        let down = modifier ? modifierDown(code, flags: flags) : type == .keyDown
        let repeating = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch matcher.handle(code: code, down: down, repeating: repeating, flags: flags) {
        case .pass:
            forwardBuffered(proxy)
            return true
        case .wait:
            if window == nil {
                guard !IsSecureEventInputEnabled(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                    matcher.expire()
                    return true
                }
                window = GestureWindow(pid: pid, began: event.timestamp)
                let deadline = ContinuousClock.now.advanced(by: .seconds(GestureMatcher.interval))
                timeout = Task { [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.matcher.expire()
                    self?.forwardBuffered(nil)
                }
            }
            if !modifier {
                guard let copy = event.copy() else {
                    matcher.expire()
                    forwardBuffered(proxy)
                    return true
                }
                buffered.append(copy)
            }
        case .start:
            clear()
            emit(true)
        case .finish:
            emit(false)
        case .consume:
            break
        }
        return modifier
    }

    private func emit(_ down: Bool) {
        // Never start the microphone or wait on another app's AX tree inside the event tap.
        DispatchQueue.main.async { [weak self] in self?.onEdge(down) }
    }

    private func forwardBuffered(_ proxy: CGEventTapProxy?) {
        defer { clear() }
        guard !buffered.isEmpty, let target = window?.pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
              !IsSecureEventInputEnabled() else { return }
        for event in buffered {
            if let proxy { event.tapPostEvent(proxy) }
            else { event.postToPid(target) }
        }
    }

    private func clear() {
        timeout?.cancel()
        timeout = nil
        buffered.removeAll()
        window = nil
    }
}
