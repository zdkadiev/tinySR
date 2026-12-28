import AVFoundation
import Foundation
import Testing
@testable import KeyMic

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
    let recognizer = Recognizer(models: URL(fileURLWithPath: "/nonexistent/KeyMic"))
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
