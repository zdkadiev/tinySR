import Foundation

/// One shortcut gesture owns one microphone, one focus anchor and at most one decoder.
@MainActor
final class Dictation {
    let id = UUID()
    private let capture: AudioCapture
    private let recognizer: Recognizer
    private let language: Language
    private let outputTiming: OutputTiming
    private var target: InsertionTarget?
    private var writer: CaretWriter?
    private var finalAudio: AsyncStream<[Float]>.Continuation?
    private var job: Task<Transcript, Error>?
    var ready = false

    init(capture: AudioCapture, settings: Preferences) {
        self.capture = capture
        recognizer = Recognizer(models: Bundle.main.resourceURL!.appendingPathComponent("Models"))
        language = settings.language
        outputTiming = settings.output
    }

    func start(for target: InsertionTarget) async throws {
        self.target = target
        if target.trusted { writer = await CaretWriter(target) }
        try Task.checkCancellation()
        if outputTiming == .live, let writer, writer.canStream {
            let (input, output) = AsyncStream<[Float]>.makeStream()
            try await capture.start(id, stream: output)
            try Task.checkCancellation()
            let revise = writer.canRevise
            job = Task.detached(priority: .userInitiated) { [recognizer, language] in
                try await recognizer.listen(to: input, language: language, reviseOnRelease: revise) { text in
                    await writer.preview(text)
                }
            }
        } else {
            try await capture.start(id)
            try Task.checkCancellation()
            // Only the finished buffer crosses this channel. Load the model
            // on its owning task while the microphone records.
            let (input, output) = AsyncStream<[Float]>.makeStream()
            finalAudio = output
            job = Task.detached(priority: .userInitiated) { [recognizer, language] in
                try await recognizer.transcribeOnStop(input, language: language)
            }
        }
    }

    var insertionStopped: Bool { writer?.insertionStopped == true }

    func appActivated() {
        if let target, !target.isFrontmost { writer?.detach() }
    }

    func endCapture(onStopped: () -> Void) async throws -> Transcript? {
        writer?.stopPreviews()
        let audio = try await capture.finish(id)
        try Task.checkCancellation()
        onStopped()
        guard audio.frames >= Recognizer.sampleRate / 5 else {
            await cancel()
            return nil
        }
        guard let decoder = job else { throw CancellationError() }
        finalAudio?.yield(audio.samples)
        finalAudio?.finish()
        finalAudio = nil
        return try await withTaskCancellationHandler {
            try await decoder.value
        } onCancel: { decoder.cancel() }
    }

    func deliver(_ text: String) async -> InsertionTarget.Outcome {
        guard let target else { return .unavailable }
        return await target.deliver(text, through: writer)
    }

    @discardableResult
    func cancel() async -> Bool {
        job?.cancel()
        finalAudio?.finish()
        finalAudio = nil
        writer?.stopPreviews()
        _ = try? await capture.stop(id)
        // Let an in-flight AX edit complete before deciding what can be removed.
        _ = await job?.result
        let removed = await writer?.cancel() ?? true
        target?.endPasting(transcript: nil)
        return removed
    }
}
