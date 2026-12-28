import CTinyASR
import Foundation

/// A snapshot replaces the previous hypothesis. Only commits are append-only.
struct LiveText: Equatable, Sendable {
    let committed: String
    let visible: String
}

struct LiveWords {
    private struct Event: Decodable {
        enum Kind: String, Decodable { case commit, partial, replace, eou }
        let type: Kind
        let words: [WordStream.Word]?
        let open: [WordStream.Word]?
        let tail: [WordStream.Word]?
    }

    private var confirmed = WordStream()
    private var current = LiveText(committed: "", visible: "")

    mutating func consume(_ data: Data) throws -> LiveText? {
        let events = try JSONDecoder().decode([Event].self, from: data)
        var next = current
        for event in events {
            switch event.type {
            case .commit, .replace:
                if event.type == .replace { confirmed = WordStream() }
                confirmed.append(event.words ?? [])
                let text = confirmed.singleLine
                next = LiveText(committed: text, visible: text)
            case .partial:
                var draft = confirmed
                draft.append(event.open ?? [])
                draft.append(event.tail ?? [])
                next = LiveText(committed: next.committed, visible: draft.singleLine)
            case .eou:
                continue
            }
        }
        guard next != current else { return nil }
        current = next
        return next
    }

    var final: String { current.committed }
}

/// TinyASR session pointers are never shared between tasks.
private final class LiveDecoder {
    let model: RecognitionModel
    let language: Language
    private let session: OpaquePointer
    private var words = LiveWords()

    init(model: RecognitionModel, language: Language) throws {
        self.model = model
        self.language = language
        var error = [CChar](repeating: 0, count: 512)
        // Keep live previews inexpensive. TinyASR still uses its full beam for sentence endings.
        let lowCPU: Int32 = 1
        guard let session = tinyasr_session_new(model.handle, language.rawValue, nil, 0, lowCPU, &error, 512) else {
            throw SpeechError.model(Recognizer.message(error))
        }
        self.session = session
        // Warm the voice detector with four silent frames, so speech in the first
        // microphone buffer isn't clipped. This adds no real-time recording delay.
        let leadingSilence = [Float](repeating: 0, count: Recognizer.sampleRate * 160 / 1000)
        _ = try push(leadingSilence[...])
    }

    deinit { tinyasr_session_free(session) }

    func push(_ samples: ArraySlice<Float>) throws -> LiveText? {
        try samples.withUnsafeBufferPointer { pcm in
            try consume(tinyasr_session_push(session, pcm.baseAddress, pcm.count))
        }
    }

    var hasCommittedText: Bool { !words.final.isEmpty }

    func finish() throws -> Transcript {
        _ = try consume(tinyasr_session_finish(session))
        guard !words.final.isEmpty else { throw SpeechError.noSpeech }
        return Transcript(text: words.final, language: language)
    }

    private func consume(_ pointer: UnsafePointer<CChar>?) throws -> LiveText? {
        guard let pointer else { throw SpeechError.model("Streaming stopped") }
        return try words.consume(Data(bytes: pointer, count: strlen(pointer)))
    }
}

extension Recognizer {
    /// One serial consumer owns the audio and decoder. Capture never waits for inference or the editor.
    func listen(
        to input: AsyncStream<[Float]>,
        language: Language,
        reviseOnRelease: Bool,
        onUpdate: @Sendable (LiveText) async -> Void
    ) async throws -> Transcript {
        var samples = [Float]()
        var decoder: LiveDecoder?
        var sent = 0
        let detectionInterval = Self.sampleRate * 2 / 5
        var nextDetection = 2 * detectionInterval
        var firstVoiceAt: Int?
        for await chunk in input {
            try Task.checkCancellation()
            samples.append(contentsOf: chunk)
            if decoder == nil {
                var selected = language
                if selected == .automatic {
                    guard samples.count >= nextDetection else { continue }
                    // Bound the detector's work even when the user waits in silence.
                    nextDetection = samples.count + detectionInterval
                    let guess: (language: Language, confidence: Float)
                    do {
                        guess = try detect(in: Array(samples.suffix(3 * Self.sampleRate)))
                    } catch SpeechError.noSpeech {
                        // Do not replay minutes of leading silence when speech begins.
                        if firstVoiceAt == nil { sent = max(0, samples.count - Self.sampleRate) }
                        continue
                    }
                    let onset = firstVoiceAt ?? samples.count
                    firstVoiceAt = onset
                    guard guess.confidence >= 0.6 || samples.count - onset >= 2 * detectionInterval else {
                        continue
                    }
                    selected = guess.language
                }
                decoder = try LiveDecoder(model: loadModel(), language: selected)
            }
            guard let decoder else { continue }
            let update = try decoder.push(samples[sent...])
            sent = samples.count
            if let update {
                try Task.checkCancellation()
                await onUpdate(update)
            }
        }
        try Task.checkCancellation()
        guard samples.count >= Self.sampleRate / 5 else { throw SpeechError.noSpeech }
        if let decoder, !reviseOnRelease, decoder.hasCommittedText {
            // A terminal can't revise a committed sentence. Keep that exact prefix.
            return try decoder.finish()
        }
        // A short clip can end before language detection. Recheck the full recording
        // in revisable editors using the same weights, including in Auto mode.
        let model = decoder?.model
        decoder = nil
        return try transcribe(samples, language: language, reusing: model)
    }
}
