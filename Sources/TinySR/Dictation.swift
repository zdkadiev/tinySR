import AppKit

/// One microphone per gesture. Live splits audio by field. On Release keeps one transcript.
@MainActor
final class Dictation {
    let id = UUID()
    private let capture: AudioCapture
    private let recognizer: Recognizer
    private let profiles: Profiles
    private let language: Language
    private let outputTiming: OutputTiming
    private var buffer: SampleBuffer?
    private var current: Segment?
    private var previous: [Segment] = []
    private var monitor: FocusMonitor?
    private var stopped = false
    private var copyGeneration: Int?
    var continuous: Bool { outputTiming == .continuous }
    private var retainedCommit = false
    private var retiring: [UUID: Task<Void, Never>] = [:]
    var ready = false
    private(set) var receipt: InsertedPhrase?

    init(capture: AudioCapture, settings: Preferences,
         recognizer: Recognizer = Recognizer(models: Bundle.main.resourceURL!.appendingPathComponent("Models"))) {
        self.capture = capture
        self.recognizer = recognizer
        profiles = settings.profiles
        language = settings.language
        outputTiming = settings.output
    }

    func start(for target: InsertionTarget) async throws {
        let accepts = await target.acceptsDictation
        try await begin(at: accepts ? target : nil, clipboard: !target.trusted)
        guard target.trusted else { return }
        monitor = FocusMonitor(initial: target) { [weak self] next, changed in
            guard let self else { return }
            if !changed, await current?.writer?.caretMoved() != true { return }
            let accepts = await next.acceptsDictation
            guard !Task.isCancelled else { return }
            move(to: accepts ? next : nil)
        }
        monitor?.refresh()
    }

    func begin(at destination: (any CaretDestination)?, clipboard: Bool = false,
               using board: NSPasteboard = .general) async throws {
        if clipboard { copyGeneration = board.changeCount }
        let segment = Segment(destination: destination, clipboard: clipboard, timing: outputTiming)
        try Task.checkCancellation()
        current = segment
        // A tap can deliver its first block inside start(), before it returns.
        if segment.blocked {
            let discard = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(0))
            discard.continuation.finish()
            buffer = try await capture.start(id, stream: discard.continuation)
            _ = try buffer?.redirect(to: nil, paused: true)
        } else {
            buffer = try await capture.start(id, stream: segment.stream)
        }
        try Task.checkCancellation()
        if continuous { buffer?.allowContinuous() }
        if outputTiming == .onRelease { buffer?.pauseBuffering(segment.blocked) }
        segment.decode(using: recognizer, language: language, profiles: profiles)
    }

    var insertionStopped: Bool { current?.blocked == true }

    func checkFocus() { monitor?.poll() }

    func appActivated() {
        if stopped {
            current?.detach()
        } else {
            monitor?.refresh()
        }
    }

    func move(to destination: (any CaretDestination)?) {
        guard !stopped, let buffer, let old = current else { return }
        if outputTiming == .onRelease {
            old.destination = destination
            buffer.pauseBuffering(old.blocked)
            return
        }
        // Cut the stream before any asynchronous caret reads in the new editor.
        let next = Segment(destination: destination, clipboard: false, timing: outputTiming)
        guard let samples = try? buffer.redirect(to: next.stream, paused: next.blocked) else { return }
        old.detach()
        old.close(samples)
        if let writer = old.writer {
            Task { await writer.settle(); writer.endPasting() }
        }
        if !old.skipped {
            if continuous { retire(old) }
            else { previous.append(old) }
        }
        current = next
        next.decode(using: recognizer, language: language, profiles: profiles)
    }

    /// Do not retain a history of completed fields in a long recording.
    private func retire(_ old: Segment) {
        let key = UUID()
        retainedCommit = retainedCommit || old.writer?.sealed == true || old.writer?.hasWritten == true
        if retiring.count >= 2 {
            old.job?.cancel()
            return
        }
        retiring[key] = Task { [weak self] in
            defer { self?.retiring[key] = nil }
            guard let job = old.job else { return }
            let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
            guard !Task.isCancelled, case .success(let tail) = result, let writer = old.writer else { return }
            if await writer.finishPrevious(tail.text) == nil { self?.retainedCommit = true }
        }
    }

    private func stopMonitoring() {
        stopped = true
        monitor?.stop()
        monitor = nil
        current?.stopPreviews()
    }

    func endCapture(using board: NSPasteboard = .general, onStopped: () -> Void) async throws -> InsertionTarget.Outcome? {
        // A final Tab or app switch can precede its AX notification. Resolve the
        // destination at release, never after the final recognition pass.
        let releasePID = outputTiming == .onRelease && monitor != nil
            ? NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 : nil
        stopMonitoring()
        buffer?.pauseBuffering(true)
        if let releasePID, let current {
            let latest = await InsertionTarget(pid: releasePID)
            current.destination = await latest.acceptsDictation ? latest : nil
            _ = await current.prepareWriter()
        }
        let audio = try await capture.finish(id)
        buffer = nil
        try Task.checkCancellation()
        onStopped()
        guard audio.frames >= Recognizer.sampleRate / 5, let current else {
            await cancel()
            return nil
        }
        if outputTiming == .onRelease {
            guard !current.blocked else {
                current.job?.cancel()
                current.close([])
                return .focusChanged
            }
            if current.writer == nil { _ = await current.prepareWriter() }
        }
        current.close(audio.samples)
        var result: InsertionTarget.Outcome?
        var heardSpeech = false
        var failedEarlier = false
        // Never send a previous field's final pass to the new caret.
        for segment in [current] + previous where !segment.skipped {
            try Task.checkCancellation()
            guard let job = segment.job else { continue }
            let transcript: Transcript
            do {
                transcript = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
            } catch SpeechError.noSpeech {
                await segment.writer?.settle()
                segment.writer?.endPasting()
                if let writer = segment.writer, writer.hasWritten {
                    _ = await writer.cancel()
                }
                if segment.writer?.sealed == true {
                    heardSpeech = true
                    receipt = segment.writer?.lastCommit
                }
                continue
            } catch where segment !== current {
                // A failed segment must not discard text already delivered elsewhere.
                try Task.checkCancellation()
                failedEarlier = true
                continue
            }
            try Task.checkCancellation()
            heardSpeech = true
            if segment === current, let writer = segment.writer {
                result = await writer.finish(transcript.text)
                writer.endPasting()
                receipt = await writer.receipt()
            } else if let writer = segment.writer {
                if await writer.finishPrevious(transcript.text) != nil { failedEarlier = true }
            } else if segment === current, segment.clipboard {
                guard board.changeCount == copyGeneration else { return .unavailable }
                result = Clipboard.copy(transcript.text, to: board) ? .copied : .unavailable
            } else {
                failedEarlier = true
            }
        }
        try Task.checkCancellation()
        for task in retiring.values { await task.value }
        try Task.checkCancellation()
        if failedEarlier { return .unavailable }
        guard heardSpeech || retainedCommit else { throw SpeechError.noSpeech }
        return result ?? .inserted
    }

    @discardableResult
    func cancel() async -> Bool {
        stopMonitoring()
        for task in retiring.values { task.cancel() }
        let segments = previous + [current].compactMap { $0 }
        for segment in segments {
            segment.job?.cancel()
            segment.close([])
        }
        _ = try? await capture.stop(id)
        buffer = nil
        // Let an in-flight AX edit complete before deciding what can be removed.
        for segment in segments { _ = await segment.job?.result }
        let removed = await current?.writer?.cancel() ?? true
        current?.writer?.endPasting()
        return removed && !retainedCommit && current?.writer?.sealed != true && !previous.contains { $0.writer?.hasWritten == true }
    }
}

@MainActor
private final class Segment {
    var destination: (any CaretDestination)?
    let clipboard: Bool
    private(set) var writer: CaretWriter?
    let skipped: Bool
    let continuous: Bool
    var blocked: Bool { (destination == nil && !clipboard) || writer?.insertionStopped == true }
    let stream: AsyncStream<[Float]>.Continuation?
    private let input: AsyncStream<[Float]>
    private let output: AsyncStream<[Float]>.Continuation
    private(set) var job: Task<Transcript, Error>?
    private var detached = false
    private var previewing = true

    init(destination: (any CaretDestination)?, clipboard: Bool, timing: OutputTiming) {
        self.destination = destination
        self.clipboard = clipboard
        continuous = timing == .continuous
        skipped = timing != .onRelease && destination == nil && !clipboard
        let channel = AsyncStream<[Float]>.makeStream(bufferingPolicy: continuous ? .bufferingOldest(128) : .unbounded)
        input = channel.stream
        output = channel.continuation
        stream = continuous || skipped || (timing == .live && destination != nil) ? output : nil
        if skipped { output.finish() }
    }

    func prepareWriter() async -> CaretWriter? {
        guard let destination else { return nil }
        let writer = await CaretWriter(destination)
        self.writer = writer
        if detached { writer.detach() }
        if !previewing { writer.stopPreviews() }
        return writer
    }

    func decode(using base: Recognizer, language: Language, profiles: Profiles) {
        guard !skipped else { return }
        let live = stream != nil
        let initial = profiles.resolved(for: destination?.bundleID)
        job = Task.detached(priority: .userInitiated) { [self, input] in
            try Task.checkCancellation()
            var recognizer = base
            recognizer.profile = initial
            if continuous {
                let writer = await prepareWriter()
                do {
                    let tail = try await recognizer.continuous(input, language: language) { [self] draft in
                        await showDraft(draft)
                    } onCommit: { [self] phrase in
                        try await commit(phrase)
                    }
                    return await spaced(tail)
                } catch SpeechError.noSpeech {
                    if writer == nil, let latest = await clipboardPhrase {
                        return Transcript(text: latest, language: language)
                    }
                    throw SpeechError.noSpeech
                }
            }
            if live, let writer = await prepareWriter() {
                try Task.checkCancellation()
                if await !writer.canStream {
                    var samples = [Float]()
                    for await chunk in input {
                        try Task.checkCancellation()
                        samples.append(contentsOf: chunk)
                    }
                    try Task.checkCancellation()
                    return try await recognizer.finalRecording(samples, language: language)
                }
                let revise = writer.canRevise
                return try await recognizer.listen(to: input, language: language, reviseOnRelease: revise) { text in
                    await writer.enqueue(text)
                }
            }
            _ = try base.loadModel()
            for await samples in input {
                try Task.checkCancellation()
                recognizer.profile = profiles.resolved(for: await destination?.bundleID)
                return try await recognizer.finalRecording(samples, language: language)
            }
            throw CancellationError()
        }
    }

    private var clipboardPhrase: String?

    private func spaced(_ tail: Transcript) -> Transcript {
        Transcript(text: (writer?.sealed == true ? " " : "") + tail.text, language: tail.language)
    }

    private func showDraft(_ draft: String) {
        guard previewing, !detached, let writer, writer.canRevise else { return }
        writer.enqueue(LiveText(committed: "", visible: (writer.sealed ? " " : "") + draft))
    }

    private func commit(_ phrase: String) async throws {
        try Task.checkCancellation()
        if clipboard { clipboardPhrase = phrase; return }
        guard let writer else { return }
        let text = (writer.sealed ? " " : "") + phrase
        if detached {
            _ = await writer.finishPrevious(text)
        } else {
            _ = await writer.seal(text)
        }
    }

    func detach() {
        detached = true
        writer?.detach()
    }

    func stopPreviews() {
        previewing = false
        writer?.stopPreviews()
    }

    func close(_ samples: [Float]) {
        if stream == nil { output.yield(samples) }
        output.finish()
    }
}
