import AppKit
import os

/// Hysteresis keeps a firm press active through small changes in force.
/// A new trigger requires the physical button to come back up.
struct TrackpadPress {
    private var active = false
    private var armed = true
    private var firmSince: TimeInterval?

    mutating func update(force: Float, clicked: Bool, time: TimeInterval) -> Bool? {
        guard clicked, force.isFinite, force > 0 else {
            let wasActive = active
            self = TrackpadPress()
            return wasActive ? false : nil
        }
        if active && force < 200 {
            active = false
            return false
        }
        guard armed else { return nil }
        // A brief pressure spike is common on ordinary clicks. Require
        // sustained pressure unless the user presses very firmly.
        guard force >= 400 else {
            firmSince = nil
            return nil
        }
        if firmSince == nil { firmSince = time }
        guard force >= 1100 || time - (firmSince ?? time) >= 0.07 else { return nil }
        armed = false
        active = true
        return true
    }
}

/// Some foreground views never send AppKit stage 2 events. Observe the
/// built-in trackpad only during shortcut capture or while Force Click is
/// selected. The optional framework calls back outside the main actor.
@MainActor
final class TrackpadPressure {
    private typealias Device = UnsafeMutableRawPointer
    private typealias Frame = @convention(c) (Device, UnsafeRawPointer?, Int32, Double, Int32) -> Void
    private typealias Register = @convention(c) (Device, Frame) -> Void
    private typealias Stop = @convention(c) (Device) -> Int32
    private typealias Release = @convention(c) (Device) -> Void

    private struct Listener: Sendable {
        let device: UInt
        let emit: @MainActor @Sendable (Bool) -> Void
        var press = TrackpadPress()
    }

    nonisolated private static let listener = OSAllocatedUnfairLock<Listener?>(initialState: nil)
    private let device: Device
    private let unregister: Register
    private let stop: Stop
    private let release: Release
    private var installed = false

    // Keep the framework loaded for the lifetime of the process. A callback
    // may still be returning while the user changes shortcuts.
    private static let library = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY
    )

    init?(onEdge: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let library = Self.library else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let pointer = dlsym(library, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard let create = symbol("MTDeviceCreateDefault", (@convention(c) () -> Device?).self),
              let builtIn = symbol("MTDeviceIsBuiltIn", (@convention(c) (Device) -> Bool).self),
              let register = symbol("MTRegisterContactFrameCallback", Register.self),
              let unregister = symbol("MTUnregisterContactFrameCallback", Register.self),
              let start = symbol("MTDeviceStart", (@convention(c) (Device, Int32) -> Int32).self),
              let stop = symbol("MTDeviceStop", Stop.self),
              let release = symbol("MTDeviceRelease", Release.self),
              let device = create() else { return nil }
        self.device = device
        self.unregister = unregister
        self.stop = stop
        self.release = release
        let address = UInt(bitPattern: device)
        guard builtIn(device), Self.listener.withLock({ current in
            guard current == nil else { return false }
            current = Listener(device: address, emit: onEdge)
            return true
        }) else {
            release(device)
            return nil
        }
        register(device, Self.frame)
        guard start(device, 0) == 0 else {
            unregister(device, Self.frame)
            Self.listener.withLock { $0 = nil }
            release(device)
            return nil
        }
        installed = true
    }

    func reset() {
        Self.listener.withLock { $0?.press = TrackpadPress() }
    }

    func invalidate() {
        guard installed else { return }
        installed = false
        Self.listener.withLock { $0 = nil }
        unregister(device, Self.frame)
        _ = stop(device)
        release(device)
    }

    nonisolated private static let frame: Frame = { device, contacts, count, time, _ in
        // macOS 64-bit MTContact layout. Read only the first contact's
        // state and force. Never keep a pointer beyond the callback.
        let force: Float
        if count == 1, let contacts, contacts.loadUnaligned(fromByteOffset: 20, as: Int32.self) == 4 {
            force = contacts.loadUnaligned(fromByteOffset: 52, as: Float.self)
        } else {
            force = 0
        }
        let address = UInt(bitPattern: device)
        let clicked = CGEventSource.buttonState(.combinedSessionState, button: .left)
        listener.withLock { current in
            guard current?.device == address,
                  let down = current?.press.update(force: force, clicked: clicked, time: time),
                  let emit = current?.emit else { return }
            DispatchQueue.main.async { emit(down) }
        }
    }
}
