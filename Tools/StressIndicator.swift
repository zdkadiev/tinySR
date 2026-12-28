import AppKit
import AVFoundation

// Model an unresponsive editor without granting AX or sending events to another app.
@AccessibilityWork private func stallEditor() {
    precondition(!Thread.isMainThread)
    Thread.sleep(forTimeInterval: 0.15)
}

@MainActor
func stress(screen: NSScreen) async throws {
    let indicator = Indicator()
    let probe = FrameProbe(screen: screen)
    let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
    let samples = try SampleBuffer.read(fixture)
    let recognizer = Recognizer(models: URL(fileURLWithPath: ".deps/models"))
    indicator.recording()
    try await Task.sleep(for: .milliseconds(500))

    probe.start(fps: 60)
    indicator.processing()
    for _ in 0..<12 {
        let job = Task.detached(priority: .userInitiated) {
            try recognizer.transcribe(samples, language: .automatic)
        }
        let result = try await job.value
        precondition(result.text.contains("project"))
    }
    probe.stop("recognition")

    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let text = "Local editor test"
    probe.start(fps: 60)
    for _ in 0..<12 {
        let target = await InsertionTarget(pid: getpid())
        await stallEditor()
        let outcome = await target.deliver(text, using: board)
        // Trusted builds deliberately reject the current process as a target.
        if outcome != .copied { Clipboard.copy(text, to: board) }
        guard let value = board.string(forType: .string) else { throw CocoaError(.fileReadUnknown) }
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        precondition(editor.string == text)
    }
    probe.stop("private-editor")
    indicator.success(sound: false)
    try await Task.sleep(for: .seconds(0.75))

    if CommandLine.arguments.contains("--microphone") {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            // Startup only. Stop immediately. No captured samples go to disk or to recognition.
            let capture = AudioCapture()
            var times = [Double]()
            probe.start(fps: 120)
            for _ in 0..<6 {
                indicator.recording()
                let id = UUID()
                let start = CACurrentMediaTime()
                try await capture.start(id)
                times.append(1000 * (CACurrentMediaTime() - start))
                _ = try await capture.stop(id)
                indicator.cancel()
                // Restart before the 190 ms exit finishes. A hidden panel
                // deliberately lets ProMotion idle between display updates.
                try await Task.sleep(for: .milliseconds(120))
                precondition(indicator.panel.isVisible)
            }
            probe.stop("microphone-start-stop")
            print("Hardware startup times (ms)", times)
        } else {
            print("Hardware startup skipped. This process has no existing microphone authorization.")
        }
    }

    var longest = 0.0
    probe.start(fps: 120)
    for index in 0..<80 {
        let start = CACurrentMediaTime()
        indicator.recording()
        indicator.update(SimulatedSpeech.sample(at: Double(index) / 20), seconds: 0)
        longest = max(longest, 1000 * (CACurrentMediaTime() - start))
        try await Task.sleep(for: .milliseconds(35))
        if index.isMultiple(of: 3) {
            indicator.processing()
            indicator.success(sound: false)
        } else {
            indicator.cancel()
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    indicator.recording()
    try await Task.sleep(for: .milliseconds(750))
    precondition(indicator.phase == .listening && indicator.panel.isVisible)
    probe.stop("80-restarts")
    print(String(format: "Longest restart %.3f ms", longest))
    indicator.hide()
}
