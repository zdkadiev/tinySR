import os
import AppKit
import AVFoundation
import Testing
@testable import tinySR

/// A hardware-free input with a real converter and the same tap boundary as AVAudioEngine.
private final class FixtureMicrophone: RecordingInput {
    let buffer: SampleBuffer
    let running: Bool
    private let onStop: () -> Void

    init(running: Bool = true, onStop: @escaping () -> Void = {}) throws {
        #expect(!Thread.isMainThread)
        self.running = running
        self.onStop = onStop
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        buffer = try SampleBuffer(format: format)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        input.frameLength = 512
        for index in 0..<512 { input.floatChannelData?[0][index] = 0.1 }
        buffer.receive(input)
    }

    func stop() throws -> [Float] {
        #expect(!Thread.isMainThread)
        onStop()
        return try buffer.finish()
    }
}

@MainActor @Test func lateStopsCannotCloseTheNewMicrophone() async throws {
    let capture = AudioCapture { _ in try FixtureMicrophone() }
    let first = UUID(), next = UUID()
    try await capture.start(first)
    try await capture.start(next)
    #expect(try await capture.stop(first).isEmpty)
    await #expect(throws: CancellationError.self) { try await capture.status(first) }
    let state = try await capture.status(next)
    #expect(state.frames == 512)
    #expect(abs(state.levels.rms - 0.1) < 0.001)
    #expect(try await capture.stop(next).count == 512)
    #expect(try await capture.stop(next).isEmpty)
}

@Test func cancellingDuringHardwareStartupClosesTheInput() async throws {
    let opened = AsyncStream<Void>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let stopped = AsyncStream<Void>.makeStream()
    let capture = AudioCapture { _ in
        let mic = try FixtureMicrophone { stopped.continuation.yield(()) }
        opened.continuation.yield(())
        _ = resume.wait(timeout: .now() + 2)
        return mic
    }
    let id = UUID()
    let start = Task { try await capture.start(id) }
    var events = opened.stream.makeAsyncIterator()
    await events.next()
    start.cancel()
    resume.signal()
    await #expect(throws: CancellationError.self) { try await start.value }
    stopped.continuation.finish()
    var stops = stopped.stream.makeAsyncIterator()
    #expect(await stops.next() != nil)
    #expect(await stops.next() == nil)
    #expect(try await capture.stop(id).isEmpty)
}

@Test func engineFailureSurfacesAndTheNextActivationCanStart() async throws {
    let capture = AudioCapture { _ in try FixtureMicrophone(running: false) }
    for _ in 0..<2 {
        let id = UUID()
        try await capture.start(id)
        await #expect(throws: SpeechError.audioUnavailable) { try await capture.status(id) }
        #expect(try await capture.stop(id).count == 512)
    }
}

@MainActor @Test func cancelledDeliveryNeverOverwritesTheClipboard() async {
    _ = NSApplication.shared
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    Clipboard.copy("original", to: board)
    let target = await InsertionTarget(pid: 0)
    let job = Task { await target.deliver("late", using: board) }
    job.cancel()
    #expect(await job.value == .unavailable)
    #expect(board.string(forType: .string) == "original")
}

@MainActor @Test func toggleWaitsForHardwareAndStopsOnlyOnTheSecondPress() async throws {
    _ = NSApplication.shared
    let suite = "tinySR.Capture.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let opens = OSAllocatedUnfairLock(initialState: 0)
    let stops = OSAllocatedUnfairLock(initialState: 0)
    let permit = DispatchSemaphore(value: 0)
    let capture = AudioCapture { _ in
        let first = opens.withLock { count in
            count += 1
            return count == 1
        }
        if first { _ = permit.wait(timeout: .now() + 2) }
        return try FixtureMicrophone { stops.withLock { $0 += 1 } }
    }
    let indicator = Indicator()
    let shortcut = GlobalShortcut()
    var cues: [RecordingCue] = []
    let app = AppController(settings: Preferences(store: defaults), indicator: indicator,
                            capture: capture, shortcut: shortcut, playCue: { cues.append($0) }, microphoneAccess: { .authorized })
    defer {
        permit.signal()
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }
    func press() {
        shortcut.onEvent?(true)
        shortcut.onEvent?(false)
    }
    func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    press()
    try #require(try await eventually { opens.withLock { $0 } == 1 })
    #expect(indicator.phase == .starting)
    press()
    #expect(indicator.phase == .hidden && indicator.panel.isVisible) // Too early notice.
    #expect(cues.isEmpty)
    press()
    #expect(indicator.phase == .starting)
    permit.signal()
    try #require(try await eventually { indicator.phase.recording })
    #expect(stops.withLock { $0 } == 1)
    #expect(cues == [.start])
    press()
    #expect(indicator.phase == .processing)
    #expect(try await eventually { stops.withLock { $0 } == 2 })
    #expect(try await eventually { indicator.phase == .hidden })
    #expect(cues == [.start, .stop])
}

@MainActor @Test func onReleaseBuffersAudioWithoutOpeningALiveSession() async throws {
    let name = "tinySR.Capture.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let settings = Preferences(store: store)
    settings.output = .onRelease
    let capture = AudioCapture { stream in
        #expect(stream == nil)
        return try FixtureMicrophone()
    }
    for mode in [PressMode.hold, .toggle] {
        settings.mode = mode
        let dictation = Dictation(capture: capture, settings: settings)
        try await dictation.begin(at: nil, clipboard: true)
        let audio = try await capture.finish(dictation.id)
        #expect(audio.frames == 512)
        #expect(audio.samples.count == audio.frames)
        await dictation.cancel()
    }
}

@MainActor @Test func quickReleaseWaitsForTheStartToneToFinish() throws {
    var played: [RecordingCue] = []
    var complete: (@MainActor () -> Void)?
    let player = RecordingCuePlayer { cue, finished in
        played.append(cue)
        complete = finished
    }
    player.enqueue(.start)
    player.enqueue(.stop)
    player.enqueue(.start)
    #expect(played == [.start])
    for count in 2...3 {
        let finish = try #require(complete)
        complete = nil
        finish()
        try #require(played.count == count)
    }
    #expect(played == [.start, .stop, .start])
    complete?()
}

@Test func stopToneWaitsForBluetoothStereoAndOutputRestart() async {
    var elapsed = Duration.zero
    await HeadsetOutput.waitForPlayback(
        sampleRate: { elapsed < .milliseconds(225) ? 16_000 : 44_100 },
        sleep: { elapsed += $0 }
    )
    #expect(elapsed == .milliseconds(400))
}

@Test func stopToneSkipsWiredDelayAndBoundsHeadsetWait() async {
    var elapsed = Duration.zero
    await HeadsetOutput.waitForPlayback(sampleRate: { nil }, sleep: { elapsed += $0 })
    #expect(elapsed == .zero)
    await HeadsetOutput.waitForPlayback(sampleRate: { 16_000 }, sleep: { elapsed += $0 })
    #expect(elapsed == .milliseconds(775))
}

@Test func captureStatusPreservesTheFirstInputFailure() async throws {
    let capture = AudioCapture { _ in try FixtureMicrophone() }
    let id = UUID()
    let buffer = try await capture.start(id)
    buffer.interrupt()
    await #expect(throws: SpeechError.audioUnavailable) { try await capture.status(id) }
    await #expect(throws: SpeechError.audioUnavailable) { try await capture.stop(id) }

    let next = UUID()
    let another = try await capture.start(next)
    let changed = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: changed, frameCapacity: 1024))
    pcm.frameLength = 1024
    another.receive(pcm)
    another.interrupt()
    await #expect(throws: SpeechError.audioConversion) { try await capture.status(next) }
    await #expect(throws: SpeechError.audioConversion) { try await capture.stop(next) }
}
