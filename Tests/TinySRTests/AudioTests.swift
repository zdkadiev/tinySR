import AVFoundation
import Foundation
import Testing
@testable import TinySR

@Test(arguments: [16_000.0, 22_050.0, 44_100.0, 48_000.0])
func streamingConversionAndLateFrames(rate: Double) throws {
    let source = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1024))
    let audio = try #require(input.floatChannelData)
    let recording = try SampleBuffer(format: source)
    for offset in stride(from: 0, to: Int(rate), by: 1024) {
        let count = min(1024, Int(rate) - offset)
        input.frameLength = AVAudioFrameCount(count)
        for i in 0..<count {
            let value = 0.5 * sin(2 * .pi * 440 * Float(offset + i) / Float(rate))
            audio[0][i] = value
            audio[1][i] = value
        }
        recording.receive(input)
    }
    #expect(!recording.meter.failed)
    let samples = try recording.finish()
    #expect(abs(samples.count - 16_000) <= 64)
    let rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
    #expect(abs(rms - 0.354) < 0.01)
    recording.receive(input)
    #expect(try recording.finish().isEmpty)
}

@Test func microphoneFormatChangeFailsClosed() throws {
    let before = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let after = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let recording = try SampleBuffer(format: before)
    let input = try #require(AVAudioPCMBuffer(pcmFormat: after, frameCapacity: 1024))
    input.frameLength = 1024
    recording.receive(input)
    #expect(recording.meter.failed)
    #expect(throws: SpeechError.audioConversion) { try recording.finish() }
}

@Test func missingPackageReturnsAnError() {
    let recognizer = Recognizer(models: URL(fileURLWithPath: "/nonexistent/TinySR"))
    #expect(throws: SpeechError.self) {
        try recognizer.transcribe([0], language: .english)
    }
}

@Test func audioTapStreamsOnceAndClosesOnStop() async throws {
    let (stream, continuation) = AsyncStream<[Float]>.makeStream()
    let source = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let speech = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1024))
    speech.frameLength = 1024
    let channel = try #require(speech.floatChannelData?[0])
    let recording = try SampleBuffer(format: source, stream: continuation)
    for value in [Float(0.25), 0.5, 0.75] {
        for i in 0..<1024 { channel[i] = value }
        recording.receive(speech)
    }
    #expect(recording.meter.frames == 3072)
    #expect(try recording.finish().isEmpty)
    recording.receive(speech)
    var chunks: [[Float]] = []
    for await chunk in stream { chunks.append(chunk) }
    #expect(chunks.map(\.count) == [1024, 1024, 1024])
    #expect(chunks.map { $0[0] } == [0.25, 0.5, 0.75])
}

@Test(arguments: [187.5, 1_000.0, 4_000.0])
func meterSeparatesSpeechBandsAfterResampling(frequency: Double) throws {
    let source = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1024))
    let channel = try #require(input.floatChannelData?[0])
    let capture = try SampleBuffer(format: source)
    input.frameLength = 1024
    for block in 0..<6 {
        for i in 0..<1024 {
            channel[i] = 0.5 * Float(sin(2 * .pi * frequency * Double(block * 1024 + i) / 48_000))
        }
        capture.receive(input)
    }
    let level = capture.meter.levels
    #expect(abs(level.rms - 0.354) < 0.02)
    for (tone, magnitude) in [(187.5, level.low), (1_000.0, level.mid), (4_000.0, level.high)] {
        #expect(abs(magnitude - (frequency == tone ? 0.354 : 0)) < 0.015)
    }
    for i in 0..<1024 { channel[i] = 0 }
    for _ in 0..<4 { capture.receive(input) }
    #expect(capture.meter.levels == .silence)
}

@Test func analysisPreservesShortAndOversizedChunks() throws {
    let source = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096))
    let channel = try #require(input.floatChannelData?[0])
    let capture = try SampleBuffer(format: source)
    var original = [Float]()
    for size in [1, 23, 400, 4096, 9] {
        input.frameLength = AVAudioFrameCount(size)
        for i in 0..<size {
            channel[i] = Float(i % 17) / 17
            original.append(channel[i])
        }
        capture.receive(input)
        let level = capture.meter.levels
        #expect([level.rms, level.low, level.mid, level.high].allSatisfy { $0.isFinite && $0 >= 0 })
    }
    #expect(try capture.finish() == original)
}

@Test func liveMeterKeepsItsSpectralWindowAcrossSmallChunks() async throws {
    let (stream, continuation) = AsyncStream<[Float]>.makeStream()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
    let channel = try #require(pcm.floatChannelData?[0])
    pcm.frameLength = 128
    let capture = try SampleBuffer(format: format, stream: continuation)
    for block in 0..<4 {
        for i in 0..<128 {
            channel[i] = 0.5 * Float(sin(2 * .pi * 187.5 * Double(128 * block + i) / 16_000))
        }
        capture.receive(pcm)
    }
    let level = capture.meter.levels
    #expect(abs(level.low - 0.354) < 0.015)
    #expect(level.mid < 0.01 && level.high < 0.01)
    #expect(try capture.finish().isEmpty)
    var delivered = 0
    for await chunk in stream { delivered += chunk.count }
    #expect(delivered == 512 && capture.meter.frames == delivered)
}

@Test func switchingFieldsSplitsAudioWithoutRestartingOrResettingTheLimit() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    input.frameLength = 512
    let channel = try #require(input.floatChannelData?[0])
    let (a, first) = AsyncStream<[Float]>.makeStream()
    let (b, last) = AsyncStream<[Float]>.makeStream()
    let buffer = try SampleBuffer(format: format, stream: first)
    func feed(_ level: Float) {
        for i in 0..<512 { channel[i] = level }
        buffer.receive(input)
    }
    feed(0.25)
    #expect(try buffer.redirect(to: nil).isEmpty)
    feed(0.5)
    let middle = try buffer.redirect(to: last)
    feed(0.75)
    #expect(try buffer.finish().isEmpty)
    #expect(buffer.meter.frames == 1536)
    var head: [Float] = [], tail: [Float] = []
    for await chunk in a { head += chunk }
    for await chunk in b { tail += chunk }
    #expect(head == Array(repeating: 0.25, count: 512))
    #expect(middle == Array(repeating: 0.5, count: 512))
    #expect(tail == Array(repeating: 0.75, count: 512))
    #expect(throws: CancellationError.self) { try buffer.redirect(to: nil) }
}

@Test func interruptedInputKeepsOnlyBlocksReceivedBeforeDeviceChange() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
    source.frameLength = 1024
    let recording = try SampleBuffer(format: format)
    recording.receive(source)
    recording.interrupt()
    recording.receive(source)
    #expect(recording.meter.failed)
    #expect(try recording.finish(keepingValidAudio: true).count == 1024)
}

@Test func continuousExceedsFiveMinutesWhileOrdinaryCaptureStops() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
    source.frameLength = 16000
    let ordinary = try SampleBuffer(format: format, analyze: false)
    let continuous = try SampleBuffer(format: format, analyze: false)
    continuous.allowContinuous()
    for buffer in [ordinary, continuous] {
        buffer.pauseBuffering(true)
        for _ in 0..<301 { buffer.receive(source) }
        #expect(try buffer.finish().isEmpty)
    }
    #expect(ordinary.meter.frames == 300 * 16000)
    #expect(continuous.meter.frames == 301 * 16000)
}

@Test func stalledContinuousConsumerFailsClosedWithoutDroppingEarlierSamples() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    source.frameLength = 512
    let (stream, output) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let buffer = try SampleBuffer(format: format, stream: output)
    buffer.allowContinuous()
    buffer.receive(source)
    buffer.receive(source)
    #expect(buffer.meter.failed)
    var iterator = stream.makeAsyncIterator()
    #expect(await iterator.next()?.count == 512)
    #expect(await iterator.next() == nil)
}
