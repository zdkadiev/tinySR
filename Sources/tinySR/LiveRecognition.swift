import CTinyASR
import Foundation

/// A snapshot replaces the previous hypothesis. Only commits are append-only.
struct LiveText: Equatable, Sendable {
    let committed: String
    let visible: String
}

/// In an append-only editor a sent phrase cannot be taken back. Match the last
/// sent word by audio time, since a re-decode can split, merge or drop words
/// before it and a delayed sentence commit can cover less than we already sent.
private struct LivePhrases {
    let earlyWord: Bool
    typealias Word = WordStream.Word
    init(earlyWord: Bool) { self.earlyWord = earlyWord }
    private var previous: [Word] = []
    private var lastSent: Word?
    private var previousScores: [Float] = []

    mutating func preview(_ open: [Word], scores: [Float]) -> [Word] {
        // Changes to the speculative stream tail alone are not new evidence.
        guard open != previous else { return [] }
        defer {
            previous = open
            previousScores = scores
        }
        let current = remaining(open)
        let prior = remaining(previous)
        // A terminal cannot revise text. Keep one word of context while
        // timing or token scores are stable. Otherwise keep three.
        let scored = scores.count == open.count && previousScores.count == previous.count
        var count = 0
        var stable = true
        var canContinue = false
        for (word, earlier) in zip(current, prior) {
            guard word.text == earlier.text, word.join == earlier.join,
                  let end = word.end, let oldEnd = earlier.end,
                  abs(end - oldEnd) <= 0.32 else { break }
            // Repeated words and short restarts make the alignment ambiguous.
            let recent = current.prefix(count).suffix(2)
            if let start = word.start, let oldStart = earlier.start,
               !recent.contains(where: { normalized($0) == normalized(word) }) {
                // TinyASR timestamps advance in 40 ms frames. Allow two
                // frames of jitter in either edge and in the duration.
                let aligned = count + 1 < prior.count
                    && abs(start - oldStart) < 0.1 && abs(end - oldEnd) < 0.1
                    && abs((end - start) - (oldEnd - oldStart)) < 0.1
                // Each score is the weakest token in a word. Slice indices
                // still refer to the full pass, including already sent words.
                let confident = scored
                    && (0.95...1).contains(scores[current.startIndex + count])
                    && (0.95...1).contains(previousScores[prior.startIndex + count])
                stable = stable && (aligned || confident)
                if count == 0 { canContinue = (earlyWord || lastSent != nil) && stable }
            } else {
                stable = false
            }
            guard current.count - count > (stable ? 1 : 3) else { break }
            count += 1
        }
        guard count >= 2 || (count == 1 && canContinue) else { return [] }
        let phrase = Array(current.prefix(count))
        lastSent = phrase.last
        return phrase
    }

    mutating func commit(_ words: [Word]) -> [Word] {
        let rest = remaining(words)
        previous = []
        previousScores = []
        if let end = lastSent?.end, let committedEnd = words.last?.end, committedEnd >= end - 0.12 {
            lastSent = nil
        }
        return Array(rest)
    }

    private func normalized(_ word: Word) -> String {
        word.text.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private func remaining(_ words: [Word]) -> ArraySlice<Word> {
        guard let lastSent, let end = lastSent.end else { return words[...] }
        if let start = words.first?.start, start > end + 0.12 { return words[...] }
        if let start = lastSent.start, let final = words.last?.end, final < start - 0.12 { return [] }

        // Prefer a nearby occurrence of the same word, even if its punctuation
        // changed. A repeated word elsewhere in the sentence must not match.
        let anchor = normalized(lastSent)
        var closest: Int?
        var distance = 0.48
        for (index, word) in words.enumerated() {
            guard let time = word.end, abs(time - end) <= distance, normalized(word) == anchor else { continue }
            closest = index
            distance = abs(time - end)
        }
        if let closest { return words.dropFirst(closest + 1) }
        // If the word itself changed, use its audio boundary, never a character
        // count or a guessed deletion in the destination.
        return words.drop { word in
            guard let start = word.start, let stop = word.end else { return false }
            return (start + stop) * 0.5 <= end
        }
    }
}

struct LiveWords {
    private struct Event: Decodable {
        enum Kind: String, Decodable { case commit, partial, replace, eou }
        let type: Kind
        let words: [WordStream.Word]?
        let open: [WordStream.Word]?
        let tail: [WordStream.Word]?
        let scores: [Float]?
        let at: Double?
        let p: Double?
    }

    private(set) var frozenWords: [WordStream.Word] = []
    private var tentativeEnd: Double?
    private(set) var confirmedEnd: Double?

    mutating func takeBoundary() -> Double? {
        defer { confirmedEnd = nil }
        return confirmedEnd
    }

    private var phrases: LivePhrases?
    private var confirmed = WordStream()
    private var current = LiveText(committed: "", visible: "")

    init(appendOnly: Bool = false, earlyWord: Bool = false) {
        if appendOnly { phrases = LivePhrases(earlyWord: earlyWord) }
    }

    mutating func consume(_ data: Data) throws -> LiveText? {
        let events = try JSONDecoder().decode([Event].self, from: data)
        frozenWords.removeAll(keepingCapacity: true)
        var next = current
        for event in events {
            switch event.type {
            case .commit, .replace:
                if event.type == .replace {
                    guard phrases == nil else { continue }
                    confirmed = WordStream()
                }
                let words = event.words ?? []
                if !words.isEmpty, let end = tentativeEnd,
                   (words.last?.end ?? end) <= end + 0.12 {
                    confirmedEnd = end
                    tentativeEnd = nil
                }
                frozenWords.append(contentsOf: words)
                confirmed.append(phrases?.commit(words) ?? words)
                let text = confirmed.singleLine
                next = LiveText(committed: text, visible: text)
            case .partial:
                let open = event.open ?? []
                if let phrase = phrases?.preview(open, scores: event.scores ?? []) {
                    if !phrase.isEmpty {
                        confirmed.append(phrase)
                        let text = confirmed.singleLine
                        next = LiveText(committed: text, visible: text)
                    }
                    continue
                }
                var draft = confirmed
                draft.append(open)
                draft.append(event.tail ?? [])
                next = LiveText(committed: next.committed, visible: draft.singleLine)
            case .eou:
                tentativeEnd = (event.p ?? 0) > 0.5 ? event.at : nil
            }
        }
        guard next != current else { return nil }
        current = next
        return next
    }

    /// Release committed text after a Continuous writer takes ownership.
    mutating func takeCommit() -> String {
        let text = current.committed
        frozenWords.removeAll(keepingCapacity: true)
        confirmed = WordStream()
        current = LiveText(committed: "", visible: "")
        return text
    }

    var final: String { current.committed }
}

/// TinyASR session pointers are never shared between tasks.
private final class LiveDecoder {
    let model: RecognitionModel
    let language: Language
    private let session: OpaquePointer
    private var words: LiveWords

    init(model: RecognitionModel, language: Language, appendOnly: Bool) throws {
        self.model = model
        self.language = language
        var error = [CChar](repeating: 0, count: 512)
        words = LiveWords(appendOnly: appendOnly, earlyWord: true)
        // Irreversible phrases need consecutive full-context beam results.
        // Revisable fields get cheaper previews and a full pass at release.
        let lowCPU: Int32 = appendOnly ? 0 : 1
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

    // TinyASR timestamps include the four warm-up frames.
    func takeBoundary() -> Int? {
        guard let end = words.takeBoundary(), end.isFinite, end > 0.16, end < 1000000 else { return nil }
        return Int(((end - 0.16) * Double(Recognizer.sampleRate)).rounded())
    }

    func takeCommit() -> String { words.takeCommit() }

    /// Finish an uninterrupted window with right context. Keep the final
    /// words as audio for the next window, cutting between timed words.
    func splitWindow(count: Int) throws -> (text: String, cut: Int) {
        _ = try consume(tinyasr_session_finish(session))
        let frozen = words.frozenWords
        let rate = Double(Recognizer.sampleRate)
        let deadline = Double(count) / rate - 1.5
        for index in frozen.indices.dropFirst().reversed() {
            guard let end = frozen[index - 1].end, let start = frozen[index].start,
                  frozen[index].join != true else { continue }
            let midpoint = (end + start) / 2 - 0.16
            guard midpoint > deadline - 3, midpoint <= deadline else { continue }
            var prefix = WordStream()
            prefix.append(Array(frozen[..<index]))
            return (prefix.singleLine, Int((midpoint * rate).rounded()))
        }
        return (words.final, count)
    }

    func configureContinuous(_ profile: AppProfile) {
        let context = profile.context
        if !context.isEmpty { tinyasr_session_set_context(session, context, nil, nil, profile.weight(language)) }
    }

    var committed: String { words.final }
    var hasCommittedText: Bool { !words.final.isEmpty }

    func finish() throws -> Transcript {
        _ = try consume(tinyasr_session_finish(session))
        guard !words.final.isEmpty else { throw SpeechError.noSpeech }
        return Transcript(text: words.final, language: language)
    }

    private func consume(_ pointer: UnsafePointer<CChar>?) throws -> LiveText? {
        guard let pointer else { throw SpeechError.model("Streaming stopped") }
        if strcmp(pointer, "[]") == 0 { return nil }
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
        // The microphone is already capturing. Prepare the Rust weights
        // while Auto collects enough audio for language detection.
        try Task.checkCancellation()
        let model = try loadModel(appendOnly: !reviseOnRelease)
        let readyPhrases = !reviseOnRelease && profile.finishedPhrases == true
        var completed = ""
        var priorLanguage: Language?
        var boundary: Int?
        var checkAt = 0
        var retries = 0
        var samples = [Float]()
        var decoder: LiveDecoder?
        var background: FileDecoder?
        var replayStart = 0
        var received = 0
        let detectionInterval = Self.sampleRate * 2 / 5
        var nextDetection = reviseOnRelease ? detectionInterval : 2 * detectionInterval
        var firstVoiceAt: Int?
        for await chunk in input {
            try Task.checkCancellation()
            received += chunk.count
            let starting = decoder == nil
            if reviseOnRelease || language == .automatic || readyPhrases || decoder?.hasCommittedText != true {
                samples.append(contentsOf: chunk)
            }
            if starting {
                var selected = language
                if selected == .automatic {
                    guard samples.count >= nextDetection else { continue }
                    // Bound the detector's work even when the user waits in silence.
                    let early = samples.count < 2 * detectionInterval
                    nextDetection = early ? 2 * detectionInterval : samples.count + detectionInterval
                    let guess: (language: Language, confidence: Float)
                    do {
                        guess = try detect(in: Array(samples.suffix(3 * Self.sampleRate)))
                    } catch SpeechError.noSpeech {
                        // Do not replay minutes of leading silence when speech begins.
                        if firstVoiceAt == nil { replayStart = max(0, samples.count - Self.sampleRate) }
                        continue
                    }
                    if early && guess.confidence < 0.8 { continue }
                    let onset = firstVoiceAt ?? samples.count
                    firstVoiceAt = onset
                    guard guess.confidence >= 0.6 || samples.count - onset >= 2 * detectionInterval else {
                        continue
                    }
                    if priorLanguage != nil, guess.confidence < 0.8, samples.count - onset < 2 * detectionInterval {
                        continue
                    }
                    selected = guess.confidence < 0.8 ? priorLanguage ?? guess.language : guess.language
                }
                if reviseOnRelease { background = try? FileDecoder(model: model, language: selected, profile: profile) }
                decoder = try LiveDecoder(model: model, language: selected, appendOnly: !reviseOnRelease && !readyPhrases)
            }
            // Hold the next utterance until it can be routed. An EOU prediction
            // alone is speculative until TinyASR freezes the preceding words.
            var replay = starting ? replayStart : nil
            if let cut = boundary, let active = decoder {
                guard samples.count >= checkAt else { continue }
                let span = Array(samples[max(cut, samples.count - 3 * Self.sampleRate)...])
                let guess: (language: Language, confidence: Float)
                do { guess = try detect(in: span) }
                catch SpeechError.noSpeech {
                    checkAt = samples.count + detectionInterval
                    continue
                }
                if guess.confidence < 0.8 && retries < 2 {
                    retries += 1
                    checkAt = samples.count + detectionInterval
                    continue
                }
                if guess.confidence >= 0.8, guess.language != active.language {
                    let prefix = reviseOnRelease
                        ? try transcribe(Array(samples[..<cut]), language: active.language, reusing: model).text
                        : active.committed
                    completed = joined(completed, prefix)
                    samples = Array(samples[cut...])
                    decoder = try LiveDecoder(model: model, language: guess.language, appendOnly: !reviseOnRelease)
                    background = reviseOnRelease ? try? FileDecoder(model: model, language: guess.language, profile: profile) : nil
                    replayStart = 0
                    replay = 0
                } else {
                    replay = cut
                }
                boundary = nil
            }
            guard let active = decoder else { continue }
            let update = try active.push(replay.map { samples[$0...] } ?? chunk[...])
            if let end = active.takeBoundary() {
                let cut = min(samples.count, replayStart + end)
                if readyPhrases, cut > 0 {
                    let phrase = try transcribe(Array(samples[..<cut]), language: active.language, reusing: model)
                    completed = joined(completed, phrase.text)
                    await onUpdate(LiveText(committed: completed, visible: completed))
                    priorLanguage = active.language
                    samples = Array(samples[cut...])
                    decoder = nil
                    firstVoiceAt = nil
                    replayStart = 0
                    nextDetection = 2 * detectionInterval
                    continue
                }
                if language == .automatic, cut > 0 {
                    // The current push already consumed the small tail after the time stamp.
                    retries = 0
                    boundary = samples.count
                    checkAt = samples.count + 2 * detectionInterval
                }
            }
            // Once an append-only phrase is published, finish must use the same
            // session. Retaining a second copy of the recording no longer helps.
            if language != .automatic, !readyPhrases, !reviseOnRelease, active.hasCommittedText, !samples.isEmpty { samples = [] }
            if let update, !readyPhrases {
                try Task.checkCancellation()
                await onUpdate(LiveText(committed: joined(completed, update.committed),
                                        visible: joined(completed, update.visible)))
            }
            background?.offer(samples, slot: resources.backgroundSlot)
        }
        try Task.checkCancellation()
        guard received >= Self.sampleRate / 5 else { throw SpeechError.noSpeech }
        if let decoder, !reviseOnRelease, !readyPhrases, decoder.hasCommittedText {
            if let cut = boundary, cut < samples.count { _ = try decoder.push(samples[cut...]) }
            let tail = try decoder.finish()
            return Transcript(text: joined(completed, tail.text), language: tail.language)
        }
        decoder = nil
        do {
            let selected = try language == .automatic ? detect(in: samples).language : language
            let tail: Transcript
            if let background, selected == background.language,
               let result = try? await background.complete(samples) {
                tail = result
            } else {
                try Task.checkCancellation()
                tail = try transcribe(samples, language: selected, reusing: model)
            }
            return Transcript(text: joined(completed, tail.text), language: selected)
        } catch SpeechError.noSpeech where !completed.isEmpty {
            return Transcript(text: completed, language: priorLanguage ?? language)
        }
    }

    /// The release path stays file-only for monolingual audio. Use the same
    /// confirmed-turn routing as Live if separate spans suggest a switch.
    func finalRecording(_ samples: [Float], language: Language) async throws -> Transcript {
        if language == .automatic, samples.count >= Self.sampleRate * 2 {
            var first: Language?
            let step = Self.sampleRate * 2
            for start in stride(from: 0, to: samples.count, by: step) {
                try Task.checkCancellation()
                let end = min(start + step, samples.count)
                guard end - start >= Self.sampleRate,
                      let guess = try? detect(in: Array(samples[start..<end])), guess.confidence >= 0.8 else { continue }
                if let first, first != guess.language {
                    let input = AsyncStream<[Float]> { output in
                        for i in stride(from: 0, to: samples.count, by: 1024) {
                            output.yield(Array(samples[i..<min(i + 1024, samples.count)]))
                        }
                        output.finish()
                    }
                    return try await listen(to: input, language: language, reviseOnRelease: true) { _ in }
                }
                first = guess.language
            }
        }
        return try transcribe(samples, language: language)
    }
}

private func joined(_ prefix: String, _ suffix: String) -> String {
    if prefix.isEmpty { return suffix }
    return suffix.isEmpty ? prefix : prefix + " " + suffix
}

extension Recognizer {
    /// Continuous uses native frozen words, including TinyASR's context-preserving
    /// window cuts during uninterrupted speech. Never retain a recording-length
    /// array or a cumulative transcript. Only a final, open draft is returned.
    func continuous(
        _ input: AsyncStream<[Float]>, language: Language,
        onDraft: @Sendable (String) async -> Void,
        onCommit: @Sendable (String) async throws -> Void
    ) async throws -> Transcript {
        let model = try loadModel()
        var decoder: LiveDecoder?
        var selected = language
        var onset = [Float]()
        var nextProbe = Self.sampleRate * 4 / 5
        var window = [Float]()
        var hasDraft = false
        for await chunk in input {
            try Task.checkCancellation()
            var audio = chunk
            if decoder == nil {
                if language == .automatic && window.isEmpty {
                    onset.append(contentsOf: chunk)
                    guard onset.count >= nextProbe else { continue }
                    do {
                        let guess = try detect(in: onset)
                        // The first detection after silence can include only a
                        // fraction of the new word. Allow two more probes before
                        // carrying the old language into the next utterance.
                        let threshold: Float = selected == .automatic ? 0.6 : 0.8
                        if guess.confidence < threshold && onset.count < Self.sampleRate * 12 / 5 {
                            nextProbe = onset.count + Self.sampleRate * 2 / 5
                            continue
                        }
                        if selected == .automatic || guess.confidence >= threshold { selected = guess.language }
                    } catch SpeechError.noSpeech {
                        onset = Array(onset.suffix(Self.sampleRate))
                        nextProbe = onset.count + Self.sampleRate * 2 / 5
                        continue
                    }
                    audio = onset
                    onset = []
                    nextProbe = Self.sampleRate * 4 / 5
                }
                decoder = try LiveDecoder(model: model, language: selected, appendOnly: false)
                decoder?.configureContinuous(profile)
                if !window.isEmpty { audio = window + chunk }
                window = []
            }
            window.append(contentsOf: audio)
            guard let active = decoder else { continue }
            let update = try autoreleasepool { try active.push(audio[...]) }
            let ended = active.takeBoundary() != nil
            if let update {
                var draft = update.visible
                if !update.committed.isEmpty {
                    let frozen = active.takeCommit()
                    try Task.checkCancellation()
                    try await onCommit(profile.formatted(frozen))
                    draft = String(draft.dropFirst(frozen.count)).trimmingCharacters(in: .whitespaces)
                }
                hasDraft = !draft.isEmpty
                if hasDraft { await onDraft(draft) }
            }
            if ended && !hasDraft {
                decoder = nil
                window = []
            } else if window.count >= 14 * Self.sampleRate {
                // A native pass can exceed the encoder's bounded window when
                // repeated speech never supplies an unambiguous end point.
                let split = try active.splitWindow(count: window.count)
                if !split.text.isEmpty { try await onCommit(profile.formatted(split.text)) }
                window = Array(window[split.cut...])
                decoder = nil
                hasDraft = false
            }
        }
        try Task.checkCancellation()
        if let decoder {
            let tail = try decoder.finish()
            return Transcript(text: profile.formatted(tail.text), language: selected)
        }
        if !window.isEmpty { return try transcribe(window, language: selected, reusing: model) }
        guard !onset.isEmpty else { throw SpeechError.noSpeech }
        return try transcribe(onset, language: language, reusing: model)
    }
}
