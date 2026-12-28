import AVFoundation
import Foundation
import Testing
@testable import KeyMic

private let testModels = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".deps/models")

/// Produce the same 100 ms tap buffers as a typical input device, without mic access.
private func speechFile(voice: String, phrase: String) throws -> URL {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).aiff")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = ["-v", voice, "-r", "165", "-o", file.path, phrase]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "Missing macOS speech voice \(voice)")
    return file
}

@MainActor @Test func speechReachesARealTextViewBeforeRelease() async throws {
    let fixtures: [(String, String, Language, String)] = [
        ("Samantha", "Please open the project and run all the tests before the next release.", .english, "project"),
        ("Milena", "Привет, как дела? Проверь, пожалуйста, последние изменения в проекте и запусти все тесты.", .russian, "проект"),
        ("Lesya", "Добрий ранок, як справи? Будь ласка, перевір останні зміни в проєкті та запусти всі тести.", .ukrainian, "ранок")
    ]
    let realtime = ProcessInfo.processInfo.environment["KEYMIC_REALTIME"] == "1"
    for (voice, phrase, language, keyword) in fixtures {
        let url = try speechFile(voice: voice, phrase: phrase)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try AVAudioFile(forReading: url)
        let size = AVAudioFrameCount(source.processingFormat.sampleRate / 10)
        let audio = try #require(AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: size))
        let (input, output) = AsyncStream<[Float]>.makeStream()
        let buffer = try SampleBuffer(format: source.processingFormat, stream: output)
        let editor = LocalEditor("🗒️ [ ] end", at: "🗒️ [".utf16.count)
        let writer = await CaretWriter(editor)
        let engine = Recognizer(models: testModels)
        let job = Task.detached(priority: .userInitiated) {
            try await engine.listen(to: input, language: .automatic, reviseOnRelease: true) { update in
                await writer.preview(update)
            }
        }
        defer {
            job.cancel()
            output.finish()
        }

        let start = ContinuousClock.now
        var first: Duration?
        while source.framePosition < source.length {
            try source.read(into: audio)
            if realtime { try await Task.sleep(for: .milliseconds(100)) }
            buffer.receive(audio)
            if first == nil, !editor.changes.isEmpty { first = start.duration(to: .now) }
        }
        // Keep the stream open and require more than one visible edit before end-of-audio.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while editor.changes.count < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let count = editor.changes.count
        #expect(count >= 2, "\(voice) should show revisions before release")
        #expect(editor.view.string.hasPrefix("🗒️ [") && editor.view.string.hasSuffix(" ] end"))
        if realtime {
            print("\(language.rawValue) • first text by \(String(describing: first)) • \(count) live changes")
            #expect(first != nil)
        }
        writer.stopPreviews()
        _ = try buffer.finish()
        let result = try await job.value
        #expect(result.language == language)
        #expect(result.text.contains(keyword))
        #expect(await writer.finish(result.text) == .inserted)
        #expect(editor.view.string == "🗒️ [\(result.text) ] end")
        let reference = try engine.transcribe(SampleBuffer.read(url), language: .automatic)
        #expect(result == reference)
    }
}

@Test func canceledAudioCannotPublishText() async {
    let (input, output) = AsyncStream<[Float]>.makeStream()
    let job = Task.detached {
        try await Recognizer(models: testModels).listen(to: input, language: .english, reviseOnRelease: true) { _ in
            Issue.record("Canceled stream wrote text")
        }
    }
    job.cancel()
    output.finish()
    await #expect(throws: CancellationError.self) { try await job.value }
}

@Test func silenceProducesNoLiveEdits() async {
    let (input, output) = AsyncStream<[Float]>.makeStream()
    for _ in 0..<18 { output.yield([Float](repeating: 0, count: 1600)) }
    output.finish()
    await #expect(throws: SpeechError.noSpeech) {
        try await Recognizer(models: testModels).listen(to: input, language: .automatic, reviseOnRelease: true) { _ in
            Issue.record("Silence produced text")
        }
    }
}

@MainActor @Test func nativeTerminalStreamKeepsTheGreetingAndNeverReplaysThePrefix() async throws {
    let url = try speechFile(voice: "Milena", phrase: "Привет, как дела? Проверь, пожалуйста, последние изменения в проекте и запусти все тесты.")
    defer { try? FileManager.default.removeItem(at: url) }
    let audio = try SampleBuffer.read(url)
    let (stream, continuation) = AsyncStream<[Float]>.makeStream()
    let editor = LocalEditor("$ ", at: 2)
    editor.reportsRange = false
    editor.canSelect = false
    let writer = await CaretWriter(editor)
    let task = Task.detached {
        try await Recognizer(models: testModels).listen(to: stream, language: .russian, reviseOnRelease: false) { update in
            await writer.preview(update)
        }
    }
    for offset in stride(from: 0, to: audio.count, by: 1600) {
        continuation.yield(Array(audio[offset..<min(audio.count, offset + 1600)]))
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while editor.changes.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(editor.view.string.hasPrefix("$ Привет"))
    writer.stopPreviews()
    continuation.finish()
    let result = try await task.value
    #expect(result.text.contains("проект"))
    #expect(await writer.finish(result.text) == .inserted)
    #expect(editor.view.string == "$ " + result.text)
    #expect(editor.changes.joined() == result.text)
    #expect(editor.selections.isEmpty)
}
