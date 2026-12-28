import AVFoundation
import Foundation

/// A tap can outlive stop(). The lock protects the converter and captured audio, and
/// a closed buffer drops any late callback from the previous recording.
final class SampleBuffer: @unchecked Sendable {
    static let limitSeconds = 300
    private static let limit = Recognizer.sampleRate * limitSeconds
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private var samples = [Float]()
    private var pendingInput: AVAudioPCMBuffer?
    private var closed = false
    private var failure: SpeechError?
    private let analyzer: SpeechAnalyzer?
    private var output: AVAudioPCMBuffer
    private var levels = SpeechLevels.silence

    init(format: AVAudioFormat, analyze: Bool = true) throws {
        guard format.channelCount > 0, format.sampleRate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: Double(Recognizer.sampleRate), channels: 1),
              let converter = AVAudioConverter(from: format, to: mono),
              let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 1056) else {
            throw SpeechError.audioUnavailable
        }
        converter.primeMethod = .none
        self.converter = converter
        self.output = output
        analyzer = analyze ? SpeechAnalyzer() : nil
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !closed, failure == nil, samples.count < Self.limit, buffer.frameLength > 0 else { return }
            guard buffer.format == converter.inputFormat else {
                failure = .audioConversion
                return
            }
            let format = converter.outputFormat
            let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
            let capacity = AVAudioFrameCount(frames) + 32
            if output.frameCapacity < capacity {
                guard let larger = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                    failure = .audioConversion
                    return
                }
                output = larger
            }
            output.frameLength = 0
            // convert() synchronously requests an input buffer, possibly more than once.
            pendingInput = buffer
            defer { pendingInput = nil }
            let status = converter.convert(to: output, error: nil) { [self] _, flag in
                flag.pointee = pendingInput == nil ? .noDataNow : .haveData
                defer { pendingInput = nil }
                return pendingInput
            }
            guard status != .error, let data = output.floatChannelData?[0] else {
                failure = .audioConversion
                return
            }
            let count = min(Int(output.frameLength), Self.limit - samples.count)
            guard count > 0 else { return }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
            if let analyzer { levels = analyzer.measure(samples, newCount: count) }
        }
    }

    var meter: (levels: SpeechLevels, frames: Int, failed: Bool) {
        lock.withLock { (levels, samples.count, failure != nil) }
    }

    func finish() throws -> [Float] {
        try lock.withLock {
            closed = true
            defer { samples = [] }
            if let failure { throw failure }
            return samples
        }
    }

    static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard Double(file.length) <= file.processingFormat.sampleRate * Double(limitSeconds) else {
            throw SpeechError.fileTooLong
        }
        let accumulator = try SampleBuffer(format: file.processingFormat, analyze: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw SpeechError.audioConversion
        }
        while file.framePosition < file.length && accumulator.meter.frames < limit {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            accumulator.receive(buffer)
        }
        return try accumulator.finish()
    }
}

protocol RecordingInput: AnyObject {
    var buffer: SampleBuffer { get }
    var running: Bool { get }
    func stop() throws -> [Float]
}

/// Serialize device lifetime off the UI thread. A delayed cleanup from a
/// cancelled activation must never tear down the next activation's tap.
actor AudioCapture {
    private let open: @Sendable () throws -> any RecordingInput
    private var active: (id: UUID, input: any RecordingInput)?

    init(open: @escaping @Sendable () throws -> any RecordingInput = { try Microphone() }) {
        self.open = open
    }

    func start(_ id: UUID) throws {
        try Task.checkCancellation()
        if let active { _ = try? stop(active.id) }
        try Task.checkCancellation()
        active = (id, try open())
        if Task.isCancelled {
            _ = try? stop(id)
            throw CancellationError()
        }
    }

    func status(_ id: UUID) throws -> (levels: SpeechLevels, frames: Int) {
        guard let active, active.id == id else { throw CancellationError() }
        let meter = active.input.buffer.meter
        guard !meter.failed else { throw SpeechError.audioConversion }
        guard active.input.running else { throw SpeechError.audioUnavailable }
        return (meter.levels, meter.frames)
    }

    func stop(_ id: UUID) throws -> [Float] {
        guard let current = active, current.id == id else { return [] }
        active = nil
        return try current.input.stop()
    }
}

private final class Microphone: RecordingInput {
    private let engine = AVAudioEngine()
    let buffer: SampleBuffer
    private var active = false

    init() throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw SpeechError.audioUnavailable }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard input.inputFormat(forBus: 0).sampleRate > 0 else { throw SpeechError.audioUnavailable }
        buffer = try SampleBuffer(format: format)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(buffer))
        do {
            try engine.start()
            active = true
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    // Core Audio invokes this closure on an audio thread.
    private static func tap(_ buffer: SampleBuffer) -> AVAudioNodeTapBlock {
        { pcm, _ in buffer.receive(pcm) }
    }

    func stop() throws -> [Float] {
        if active {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            active = false
        }
        return try buffer.finish()
    }

    var running: Bool { engine.isRunning }
}
