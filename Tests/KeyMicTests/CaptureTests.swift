import AppKit
import AVFoundation
import Testing
@testable import KeyMic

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
    let capture = AudioCapture { try FixtureMicrophone() }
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
    let capture = AudioCapture {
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
    let capture = AudioCapture { try FixtureMicrophone(running: false) }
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
