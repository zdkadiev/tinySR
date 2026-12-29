import CTinyASR
import Darwin
import Foundation

enum Language: String, CaseIterable, Sendable {
    case automatic = "auto", english = "en", russian = "ru"

    var title: String {
        switch self {
        case .automatic: "Auto-detect English or Russian"
        case .english: "English"
        case .russian: "Русский"
        }
    }
}

struct Transcript: Equatable, Sendable {
    let text: String
    let language: Language
}

enum SpeechError: LocalizedError, Equatable {
    case noSpeech
    case audioUnavailable
    case audioConversion
    case fileTooLong
    case languageDetection
    case model(String)

    var errorDescription: String? {
        switch self {
        case .noSpeech: "No speech detected"
        case .audioUnavailable: "Check your input microphone"
        case .audioConversion: "Couldn’t convert the input audio"
        case .fileTooLong: "Choose an audio file of five minutes or less"
        case .languageDetection: "Select a language in TinySR"
        case .model(let reason): "TinyASR: \(reason)"
        }
    }
}

struct WordStream {
    struct Word: Decodable, Equatable {
        let text: String
        let join: Bool?
        let start: Double?
        let end: Double?
    }

    private var text = ""

    mutating func append(_ json: Data) throws {
        append(try JSONDecoder().decode([Word].self, from: json))
    }

    mutating func append(_ words: [Word]) {
        for word in words {
            if !text.isEmpty && word.join != true { text.append(" ") }
            text.append(word.text)
        }
    }

    // Dictation is a single editable line, including in terminal prompts.
    var singleLine: String {
        text.components(separatedBy: CharacterSet.controlCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// TinyASR permits concurrent sessions on immutable, preconfigured weights.
final class RecognitionModel: @unchecked Sendable {
    let handle: OpaquePointer

    init(pack: URL, vad: URL, threads: UInt32) throws {
        var error = [CChar](repeating: 0, count: 512)
        guard let model = tinyasr_load_file(pack.path, vad.path, &error, 512) else {
            throw SpeechError.model(Recognizer.message(error))
        }
        handle = model
        tinyasr_set_threads(model, threads)
    }

    deinit { tinyasr_free(handle) }
}

/// One cache per dictation. No mutable decoder, audio or text crosses segments.
final class RecognitionResources: @unchecked Sendable {
    private let lock = NSLock()
    private var models: [UInt32: RecognitionModel] = [:]
    private var detector: OpaquePointer?

    deinit { if let detector { tinylid_free(detector) } }

    func model(threads: UInt32, load: () throws -> RecognitionModel) rethrows -> RecognitionModel {
        try lock.withLock {
            if let cached = models[threads] { return cached }
            let model = try load()
            models[threads] = model
            return model
        }
    }

    func languageDetector(load: () throws -> OpaquePointer) rethrows -> OpaquePointer {
        try lock.withLock {
            if let detector { return detector }
            let loaded = try load()
            detector = loaded
            return loaded
        }
    }
}

struct Recognizer: Sendable {
    static let sampleRate = 16_000
    let models: URL
    let resources = RecognitionResources()
    // Four workers were fastest for file recognition on an M4 Pro.
    private let threads = UInt32(min(4, ProcessInfo.processInfo.activeProcessorCount))
    private var vad: URL { models.appendingPathComponent("silero_vad.onnx") }

    // Frequent full-context passes benefit from six native workers on M4 Pro.
    // Avoid mixing core types on smaller Macs. Fall back to the file settings.
    private static let phraseThreads: UInt32 = {
        var cores: Int32 = 0
        var size = MemoryLayout.size(ofValue: cores)
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) != 0 || cores < 1 {
            cores = 4
        }
        return UInt32(min(6, Int(cores), ProcessInfo.processInfo.activeProcessorCount))
    }()

    func loadModel(appendOnly: Bool = false) throws -> RecognitionModel {
        let count = appendOnly ? Self.phraseThreads : threads
        return try resources.model(threads: count) {
            try RecognitionModel(pack: models.appendingPathComponent("en-ru-uk.tzf"), vad: vad, threads: count)
        }
    }

    func transcribeOnStop(_ audio: AsyncStream<[Float]>, language: Language) async throws -> Transcript {
        try Task.checkCancellation()
        let model = try loadModel()
        for await samples in audio {
            try Task.checkCancellation()
            return try transcribe(samples, language: language, reusing: model)
        }
        throw CancellationError()
    }

    func transcribe(_ samples: [Float], language: Language, reusing loaded: RecognitionModel? = nil) throws -> Transcript {
        guard !samples.isEmpty else { throw SpeechError.noSpeech }
        let selected = try language == .automatic ? detect(in: samples).language : language
        try Task.checkCancellation()
        let model = try loaded ?? loadModel()
        defer { withExtendedLifetime(model) {} }
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(model.handle, selected.rawValue, 0, &error, 512) else {
            throw SpeechError.model(Self.message(error))
        }
        defer { tinyasr_file_free(file) }

        var words = WordStream()
        func drain() throws {
            while let json = tinyasr_file_next(file) {
                try Task.checkCancellation()
                // The native string expires on the next call.
                try words.append(Data(bytes: json, count: strlen(json)))
            }
        }
        try samples.withUnsafeBufferPointer { pcm in
            let chunk = Self.sampleRate
            for offset in stride(from: 0, to: pcm.count, by: chunk) {
                try Task.checkCancellation()
                tinyasr_file_push(file, pcm.baseAddress?.advanced(by: offset), min(chunk, pcm.count - offset))
                try drain()
            }
        }
        tinyasr_file_finish(file)
        try drain()
        let text = words.singleLine
        guard !text.isEmpty else { throw SpeechError.noSpeech }
        return Transcript(text: text, language: selected)
    }

    private func loadDetector() throws -> OpaquePointer {
        let bytes = try Data(contentsOf: models.appendingPathComponent("tinylid.bin"), options: .mappedIfSafe)
        guard let detector = bytes.withUnsafeBytes({ tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) else {
            throw SpeechError.model("Can’t load the language detector")
        }
        let voice: Data
        do { voice = try Data(contentsOf: vad, options: .mappedIfSafe) }
        catch { tinylid_free(detector); throw error }
        let configured = voice.withUnsafeBytes {
            tinylid_set_vad(detector, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard configured == 0 else { tinylid_free(detector); throw SpeechError.model("Can’t load the speech detector") }
        tinylid_set_threads(detector, threads)

        return detector
    }

    func detect(in samples: [Float]) throws -> (language: Language, confidence: Float) {
        let detector = try resources.languageDetector(load: loadDetector)
        defer { withExtendedLifetime(resources) {} }
        var code = [CChar](repeating: 0, count: 32)
        let candidates = Language.allCases.filter { $0 != .automatic }.map(\.rawValue).joined(separator: ",")
        var confidence: Float = 0
        let result = tinylid_detect(detector, samples, samples.count, candidates, &code, 32, &confidence)
        if result == 0 { throw SpeechError.noSpeech }
        guard result == 1, let language = Language(rawValue: Self.message(code)), language != .automatic else {
            throw SpeechError.languageDetection
        }
        return (language, confidence)
    }

    static func message(_ chars: [CChar]) -> String {
        chars.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
