import AppKit
import ApplicationServices

let focusChange = Notification.Name("tinySR.focusChanged")

// AX delivers callbacks on its run loop, outside the actor that registered them.
// The C entry point must not inherit AccessibilityWork's executor check.
nonisolated func receiveFocusChange(_ observer: AXObserver, _ element: AXUIElement,
                                    _ notification: CFString, _ context: UnsafeMutableRawPointer?) {
    Task { @MainActor in
        NotificationCenter.default.post(name: focusChange, object: nil)
    }
}

/// AX registration can wait on the destination app. Keep that work off the UI thread.
@AccessibilityWork
private final class FieldObserver {
    // Releasing AXObserver also removes its run loop source.
    private let observer: AXObserver

    init?(_ pid: pid_t) {
        var token: AXObserver?
        let status = AXObserverCreate(pid, receiveFocusChange, &token)
        guard status == .success, let token else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard AXObserverAddNotification(token, app, kAXFocusedUIElementChangedNotification as CFString,
                                        nil) == .success else { return nil }
        _ = AXObserverAddNotification(token, app, kAXFocusedWindowChangedNotification as CFString, nil)
        observer = token
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
    }
}

/// AX and workspace notifications take the fast path. Poll as a fallback for
/// editors that silently switch controls, without queuing overlapping AX reads.
@MainActor
final class FocusMonitor {
    private var observer: FieldObserver?
    private var watchedPID: pid_t?
    private var check: Task<Void, Never>?
    private var pending = false
    private var nextPoll = ContinuousClock.now
    private let checkTarget: (InsertionTarget, Bool) async -> Void
    private var current: InsertionTarget

    init(initial: InsertionTarget, checkTarget: @escaping (InsertionTarget, Bool) async -> Void) {
        current = initial
        self.checkTarget = checkTarget
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: focusChange, object: nil)
    }

    func poll() {
        if check == nil && ContinuousClock.now >= nextPoll { refresh() }
    }

    @objc func refresh() {
        guard check == nil else {
            pending = true
            return
        }
        check = Task { [weak self] in
            guard let self else { return }
            defer { check = nil }
            repeat {
                pending = false
                guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
                let candidate = await InsertionTarget(pid: pid)
                let changed = await !candidate.matches(current)
                guard !Task.isCancelled else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    pending = true
                    continue
                }
                current = candidate
                await checkTarget(candidate, changed)
                guard !Task.isCancelled else { return }
                if watchedPID != pid {
                    watchedPID = pid
                    observer = await FieldObserver(pid)
                    // Catch any change that happened during AX registration.
                    pending = true
                }
                nextPoll = .now.advanced(by: .milliseconds(observer == nil ? 60 : 180))
            } while pending && !Task.isCancelled
        }
    }

    func stop() {
        check?.cancel()
        NotificationCenter.default.removeObserver(self, name: focusChange, object: nil)
        observer = nil
    }
}
