import Foundation

/// One shortcut gesture owns one microphone, one focus anchor and at most one decoder.
@MainActor
final class Dictation {
    let microphone: Microphone
    let start: TimeInterval
    private let target: InsertionTarget
    private let writer: CaretWriter?
    private let recognizer: Recognizer
    private let language: Language
    private var job: Task<Transcript, Error>?

    init(target: InsertionTarget, settings: Preferences) throws {
        self.target = target
        let recognizer = Recognizer(models: Bundle.main.resourceURL!.appendingPathComponent("Models"))
        self.recognizer = recognizer
        let language = settings.language
        self.language = language
        let writer = target.trusted ? CaretWriter(target) : nil
        self.writer = writer
        if let writer, writer.canStream, settings.liveTyping {
            let (input, output) = AsyncStream<[Float]>.makeStream()
            microphone = try Microphone(stream: output)
            let revise = writer.canRevise
            job = Task.detached(priority: .userInitiated) {
                try await recognizer.listen(to: input, language: language, reviseOnRelease: revise) { text in
                    await writer.preview(text)
                }
            }
        } else {
            microphone = try Microphone()
        }
        start = ProcessInfo.processInfo.systemUptime
    }

    func appActivated() {
        if !target.isFrontmost { writer?.detach() }
    }

    func endCapture() throws -> Task<Transcript, Error>? {
        writer?.stopPreviews()
        let audio = try microphone.stop()
        guard microphone.buffer.meter.frames >= Recognizer.sampleRate / 5 else {
            cancel()
            return nil
        }
        if let job { return job }
        let task = Task.detached(priority: .userInitiated) { [recognizer, language] in
            try recognizer.transcribe(audio, language: language)
        }
        job = task
        return task
    }

    func deliver(_ text: String) async -> InsertionTarget.Outcome {
        guard let writer else { return Clipboard.copy(text) ? .copied : .unavailable }
        let result = await writer.finish(text)
        target.endPasting(transcript: text)
        return result
    }

    @discardableResult
    func cancel() -> Bool {
        job?.cancel()
        writer?.stopPreviews()
        _ = try? microphone.stop()
        let removed = writer?.cancel() ?? true
        target.endPasting(transcript: nil)
        return removed
    }
}
