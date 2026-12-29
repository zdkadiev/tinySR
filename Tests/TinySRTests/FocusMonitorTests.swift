import AppKit
import Testing
@testable import TinySR

// Exercise the actual C callback without requesting access to another process.
// AX registers on AccessibilityWork but invokes this function on the main run loop.
@MainActor @Test func focusCallbackAcceptsRepeatedMainRunLoopNotifications() async throws {
    _ = NSApplication.shared
    let callback: AXObserverCallback = receiveFocusChange
    var observer: AXObserver?
    try #require(AXObserverCreate(getpid(), callback, &observer) == .success)
    let token = try #require(observer)
    let app = AXUIElementCreateApplication(getpid())
    let (events, continuation) = AsyncStream<Void>.makeStream()
    let handle = NotificationCenter.default.addObserver(forName: focusChange,
                                                         object: nil, queue: nil) { _ in
        MainActor.preconditionIsolated()
        continuation.yield()
    }
    defer { NotificationCenter.default.removeObserver(handle) }
    for _ in 0..<32 {
        callback(token, app, kAXFocusedUIElementChangedNotification as CFString, nil)
        callback(token, app, kAXFocusedWindowChangedNotification as CFString, nil)
    }
    let timer = Task {
        try await Task.sleep(for: .seconds(3))
        continuation.finish()
    }
    defer { timer.cancel() }
    var received = 0
    for await _ in events {
        received += 1
        if received == 64 { break }
    }
    #expect(received == 64)
}
