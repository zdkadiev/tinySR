import AVFoundation
import Accelerate
import Foundation

/// A tap can outlive stop(). The lock protects the converter and captured audio, and
/// a closed buffer drops any late callback from the previous recording.
final class SampleBuffer: @unchecked Sendable {
    static let limitSeconds = 300
    private static let limit = Recognizer.sampleRate * limitSeconds
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let stream: AsyncStream<[Float]>.Continuation?
    private var framesCaptured = 0
    private var samples = [Float]()
    private var pendingInput: AVAudioPCMBuffer?
    private var closed = false
    private var failure: SpeechError?
    private var amplitude: Float = 0

    init(format: AVAudioFormat, stream: AsyncStream<[Float]>.Continuation? = nil) throws {
        self.stream = stream
        guard format.channelCount > 0, format.sampleRate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: Double(Recognizer.sampleRate), channels: 1),
              let converter = AVAudioConverter(from: format, to: mono) else {
            throw SpeechError.audioUnavailable
        }
        converter.primeMethod = .none
        self.converter = converter
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !closed, failure == nil, framesCaptured < Self.limit, buffer.frameLength > 0 else { return }
            let format = converter.outputFormat
            let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
            guard buffer.format == converter.inputFormat,
                  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 32)
            else {
                failure = .audioConversion
                return
            }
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
            let count = min(Int(output.frameLength), Self.limit - framesCaptured)
            guard count > 0 else { return }
            vDSP_rmsqv(data, 1, &amplitude, vDSP_Length(count))
            let converted = UnsafeBufferPointer(start: data, count: count)
            if let stream {
                stream.yield(Array(converted))
            } else {
                samples.append(contentsOf: converted)
            }
            framesCaptured += count
        }
    }

    var meter: (rms: Float, frames: Int, failed: Bool) {
        lock.withLock { (amplitude, framesCaptured, failure != nil) }
    }

    func finish() throws -> [Float] {
        try lock.withLock {
            closed = true
            stream?.finish()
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
        let accumulator = try SampleBuffer(format: file.processingFormat)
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

@MainActor
final class Microphone {
    private let engine = AVAudioEngine()
    let buffer: SampleBuffer
    private var active = false

    init(stream: AsyncStream<[Float]>.Continuation? = nil) throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw SpeechError.audioUnavailable }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard input.inputFormat(forBus: 0).sampleRate > 0 else { throw SpeechError.audioUnavailable }
        buffer = try SampleBuffer(format: format, stream: stream)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(buffer))
        do {
            try engine.start()
            active = true
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    // Build the block outside MainActor. Core Audio invokes it on an audio thread.
    private nonisolated static func tap(_ buffer: SampleBuffer) -> AVAudioNodeTapBlock {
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
