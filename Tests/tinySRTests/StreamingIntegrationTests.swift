import AppKit
import AVFoundation
import Foundation
import Testing
@testable import tinySR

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
        ("Milena", "Привет, как дела? Проверь, пожалуйста, последние изменения в проекте и запусти все тесты.", .russian, "проект")
    ]
    let realtime = ProcessInfo.processInfo.environment["TINYSR_REALTIME"] == "1"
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

/// A long second sentence used to leave append-only fields at the first
/// eight words until the next pause. Exercise the real decoder and text view.
@MainActor @Test func longSentenceKeepsAdvancingWithoutACaret() async throws {
    let phrase = """
        Please open the project and run the tests. I want to make sure that when we start speaking \
        for a longer period of time every word still appears in the editor even when the sentence \
        has a lot of additional details and there are no pauses until the end of the thought.
        """
    let url = try speechFile(voice: "Samantha", phrase: phrase)
    defer { try? FileManager.default.removeItem(at: url) }
    let audio = try SampleBuffer.read(url)
    let (stream, continuation) = AsyncStream<[Float]>.makeStream()
    let editor = LocalEditor("$ ", at: 2)
    editor.reportsRange = false
    editor.canSelect = false
    let writer = await CaretWriter(editor)
    let engine = Recognizer(models: testModels)
    let task = Task.detached(priority: .userInitiated) {
        try await engine.listen(to: stream, language: .automatic, reviseOnRelease: false) { update in
            await writer.preview(update)
        }
    }
    defer {
        continuation.finish()
        task.cancel()
    }
    let realtime = ProcessInfo.processInfo.environment["TINYSR_REALTIME"] == "1"
    let start = ContinuousClock.now
    let chunk = Recognizer.sampleRate / 10
    for offset in stride(from: 0, to: audio.count, by: chunk) {
        let end = min(offset + chunk, audio.count)
        if realtime {
            let time = Double(end) / Double(Recognizer.sampleRate)
            try await Task.sleep(until: start.advanced(by: .seconds(time)), clock: .continuous)
        }
        continuation.yield(Array(audio[offset..<end]))
    }

    // Leave the stream open. No result from finish() can satisfy these checks.
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while editor.changes.joined().split(separator: " ").count < 24 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let liveWords = editor.changes.joined().split(separator: " ").count
    #expect(liveWords >= 24)
    #expect(editor.changes.count >= 4)
    if realtime { print("Append-only before release: \(liveWords) words, \(editor.changes.count) writes") }
    writer.stopPreviews()
    continuation.finish()
    let result = try await task.value
    #expect(await writer.finish(result.text) == .inserted)
    #expect(editor.view.string == "$ " + result.text)
    #expect(editor.changes.joined() == result.text)
    #expect(editor.selections.isEmpty)
    #expect(result.text.lowercased().contains("editor"))
    #expect(result.text.lowercased().contains("thought"))
    #expect(result.text.components(separatedBy: "Please open").count == 2)
}

@Test func preparedReleaseTranscribesOnlyTheFinishedRecording() async throws {
    let url = try speechFile(voice: "Samantha", phrase: "Please open the project before lunch.")
    defer { try? FileManager.default.removeItem(at: url) }
    let audio = try SampleBuffer.read(url)
    let engine = Recognizer(models: testModels)
    let (input, output) = AsyncStream<[Float]>.makeStream()
    let job = Task { try await engine.transcribeOnStop(input, language: .automatic) }
    output.yield(audio)
    output.finish()
    let result = try await job.value
    #expect(result.text.contains("project"))
    #expect(try result == engine.transcribe(audio, language: .automatic))
}

@Test func discardedReleaseCannotReturnATranscript() async {
    let engine = Recognizer(models: testModels)
    let (input, output) = AsyncStream<[Float]>.makeStream()
    let job = Task { try await engine.transcribeOnStop(input, language: .english) }
    output.finish()
    await #expect(throws: CancellationError.self) { try await job.value }
}

private final class RoutedInput: RecordingInput {
    let buffer: SampleBuffer
    let running = true
    init(_ buffer: SampleBuffer) { self.buffer = buffer }
    func stop() throws -> [Float] { try buffer.finish() }
}

@MainActor @Test func oneRecordingRoutesSpeechToSeparateEditorsAcrossAFocusChange() async throws {
    let first = try speechFile(voice: "Samantha", phrase: "Please open the project and run all the tests before the next release.")
    defer { try? FileManager.default.removeItem(at: first) }
    let second = try speechFile(voice: "Samantha", phrase: "The weather will be sunny and warm tomorrow morning.")
    defer { try? FileManager.default.removeItem(at: second) }
    let a = try SampleBuffer.read(first)
    let b = try SampleBuffer.read(second)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
    let channel = try #require(pcm.floatChannelData?[0])
    let name = "tinySR.Routing.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let settings = Preferences(store: defaults)
    settings.language = .english
    for (timing, canAppend) in [(OutputTiming.live, true), (.onRelease, true), (.live, false)] {
        settings.output = timing
        let (opened, handle) = AsyncStream<SampleBuffer>.makeStream()
        let capture = AudioCapture { stream in
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let buffer = try SampleBuffer(format: format, stream: stream)
            handle.yield(buffer)
            return RoutedInput(buffer)
        }
        let session = Dictation(capture: capture, settings: settings, recognizer: Recognizer(models: testModels))
        let left = LocalEditor("A: ", at: 3), right = LocalEditor("B: ", at: 3)
        let middle = LocalEditor("C: ", at: 3)
        left.allowsInactiveAppend = canAppend
        try await session.begin(at: left)
        var iterator = opened.makeAsyncIterator()
        let tap = try #require(await iterator.next())
        func feed(_ samples: [Float]) {
            for i in stride(from: 0, to: samples.count, by: 1600) {
                let chunk = samples[i..<min(i + 1600, samples.count)]
                pcm.frameLength = AVAudioFrameCount(chunk.count)
                chunk.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
                tap.receive(pcm)
            }
        }
        // Move before the decoder publishes anything. All of the first phrase
        // belongs to the old field even if inference finishes much later.
        feed(a)
        left.focused = false
        session.move(to: nil)
        #expect(session.insertionStopped)
        feed(a)
        session.move(to: middle)
        middle.focused = false
        session.move(to: right)
        #expect(!session.insertionStopped)
        feed(b)
        #expect(tap.meter.frames == a.count * 2 + b.count)
        if timing == .live {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while right.changes.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!right.changes.isEmpty)
        } else {
            #expect(left.changes.isEmpty && right.changes.isEmpty)
        }
        Clipboard.copy("manual copy", to: board)
        var stops = 0
        let outcome = try await session.endCapture(using: board) { stops += 1 }
        #expect(stops == 1)
        #expect(middle.view.string == "C: ")
        #expect(right.view.string.contains("weather"))
        #expect(right.view.string.contains("project") == (timing == .onRelease))
        if timing == .onRelease {
            #expect(outcome == .inserted)
            #expect(left.changes.isEmpty)
            #expect(right.changes.count == 1)
            #expect(right.view.string.components(separatedBy: "project").count == 2)
        } else if canAppend {
            #expect(outcome == .inserted)
            #expect(left.view.string.contains("project") && !left.view.string.contains("weather"))
            #expect(left.changes.count == 1)
        } else {
            #expect(outcome == .unavailable)
            #expect(board.string(forType: .string) == "manual copy")
            #expect(left.view.string == "A: ")
        }
        handle.finish()
        #expect(await iterator.next() == nil)
    }
}

@Test func weightsAndDetectionAreScopedToOneRecording() throws {
    let first = Recognizer(models: testModels)
    let next = Recognizer(models: testModels)
    let model = try first.loadModel()
    #expect(try first.loadModel() === model)
    #expect(try next.loadModel() !== model)
    let silence = [Float](repeating: 0, count: 16000)
    for _ in 0..<3 {
        #expect(throws: SpeechError.noSpeech) { try first.detect(in: silence) }
    }
}

@Test func autoSwitchesOnlyAcrossUtterancesInBothDirections() async throws {
    let ru = try speechFile(voice: "Milena", phrase: "Привет, как дела? Проверь последние изменения в проекте и запусти все тесты.")
    defer { try? FileManager.default.removeItem(at: ru) }
    let en = try speechFile(voice: "Samantha", phrase: "The weather will be sunny and warm tomorrow morning.")
    defer { try? FileManager.default.removeItem(at: en) }
    let a = try SampleBuffer.read(ru)
    let b = try SampleBuffer.read(en)
    let engine = Recognizer(models: testModels)
    for (first, last) in [(a, b), (b, a)] {
        let samples = first + Array(repeating: Float(0), count: 24000) + last
        let result = try await engine.finalRecording(samples, language: .automatic)
        #expect(result.text.lowercased().components(separatedBy: "weather").count == 2)
        #expect(result.text.lowercased().components(separatedBy: "проект").count == 2)
    }
}

@MainActor @Test func blockedDuringStartupNeverBuffersTheFirstTap() async throws {
    let suite = "tinySR.Start.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Preferences(store: defaults)
    for timing in OutputTiming.allCases {
        settings.output = timing
        let capture = AudioCapture { stream in
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let buffer = try SampleBuffer(format: format, stream: stream)
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            pcm.frameLength = 1024
            buffer.receive(pcm)
            return RoutedInput(buffer)
        }
        let session = Dictation(capture: capture, settings: settings, recognizer: Recognizer(models: testModels))
        try await session.begin(at: nil)
        #expect(session.insertionStopped)
        let result = try await capture.finish(session.id)
        #expect(result.frames == 1024 && result.samples.isEmpty)
        await session.cancel()
    }
}

private actor DeliveredPhrases {
    var values: [String] = []
    func add(_ text: String) { values.append(text) }
}

@Test func continuousFreezesBothUtterancesAcrossSilence() async throws {
    let a = try speechFile(voice: "Samantha", phrase: "Please open the project before lunch.")
    defer { try? FileManager.default.removeItem(at: a) }
    let b = try speechFile(voice: "Milena", phrase: "Проверь последние изменения и запусти все тесты.")
    defer { try? FileManager.default.removeItem(at: b) }
    let silence = [Float](repeating: 0, count: 4 * Recognizer.sampleRate)
    let samples = try SampleBuffer.read(a) + silence + SampleBuffer.read(b) + silence
    let input = AsyncStream<[Float]> { output in
        for offset in stride(from: 0, to: samples.count, by: 1024) {
            output.yield(Array(samples[offset..<min(offset + 1024, samples.count)]))
        }
        output.finish()
    }
    let phrases = DeliveredPhrases()
    do {
        let tail = try await Recognizer(models: testModels).continuous(input, language: .automatic,
            onDraft: { _ in }, onCommit: { await phrases.add($0) })
        await phrases.add(tail.text)
    } catch SpeechError.noSpeech {}
    let result = await phrases.values.joined(separator: " ").lowercased()
    #expect(result.components(separatedBy: "project").count == 2)
    #expect(result.components(separatedBy: "тест").count == 2)
}

@Test func finishedTerminalPhrasesApplyCorrectionBeforeFirstWrite() async throws {
    let url = try speechFile(voice: "Samantha", phrase: "Please open the project before lunch.")
    defer { try? FileManager.default.removeItem(at: url) }
    let samples = try SampleBuffer.read(url) + [Float](repeating: 0, count: 24000)
    let input = AsyncStream<[Float]> { output in
        for offset in stride(from: 0, to: samples.count, by: 1024) {
            output.yield(Array(samples[offset..<min(offset + 1024, samples.count)]))
        }
        output.finish()
    }
    let phrases = DeliveredPhrases()
    var engine = Recognizer(models: testModels)
    engine.profile = AppProfile(terms: [.init(term: "ProjectX", spoken: "project")], finishedPhrases: true)
    let result = try await engine.listen(to: input, language: .english, reviseOnRelease: false) {
        await phrases.add($0.committed)
    }
    #expect(result.text.contains("ProjectX"))
    #expect(await phrases.values.allSatisfy { $0.contains("ProjectX") })
}

@MainActor @Test func copyOnlyModeRespectsCopiesMadeDuringRecognition() async throws {
    let url = try speechFile(voice: "Samantha", phrase: "Please open the project before lunch.")
    defer { try? FileManager.default.removeItem(at: url) }
    let samples = try SampleBuffer.read(url)
    let suite = "tinySR.Copy.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Preferences(store: defaults)
    settings.language = .english
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let capture = AudioCapture { stream in
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = try SampleBuffer(format: format, stream: stream)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        pcm.frameLength = pcm.frameCapacity
        samples.withUnsafeBufferPointer {
            pcm.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
        }
        buffer.receive(pcm)
        return RoutedInput(buffer)
    }
    for manual in [false, true] {
        let session = Dictation(capture: capture, settings: settings, recognizer: Recognizer(models: testModels))
        try await session.begin(at: nil, clipboard: true, using: board)
        if manual { Clipboard.copy("my copy", to: board) }
        let outcome = try await session.endCapture(using: board) {}
        #expect(outcome == (manual ? .unavailable : .copied))
        if manual { #expect(board.string(forType: .string) == "my copy") }
        else { #expect(board.string(forType: .string)?.contains("project") == true) }
    }
}
