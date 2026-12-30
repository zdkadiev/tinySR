import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

/// A tap can outlive stop(). The lock protects the converter and captured audio, and
/// a closed buffer drops any late callback from the previous recording.
final class SampleBuffer: @unchecked Sendable {
    static let limitSeconds = 300
    private static let limit = Recognizer.sampleRate * limitSeconds
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private var stream: AsyncStream<[Float]>.Continuation?
    private var framesCaptured = 0
    private var frameLimit = SampleBuffer.limit
    private var samples = [Float]()
    private var bufferingPaused = false
    private var pendingInput: AVAudioPCMBuffer?
    private var closed = false
    private var failure: SpeechError?
    private let analyzer: SpeechAnalyzer?
    private var output: AVAudioPCMBuffer
    private var levels = SpeechLevels.silence

    init(format: AVAudioFormat, stream: AsyncStream<[Float]>.Continuation? = nil, analyze: Bool = true) throws {
        self.stream = stream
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

    func allowContinuous() { lock.withLock { frameLimit = .max } }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !closed, failure == nil, framesCaptured < frameLimit, buffer.frameLength > 0 else { return }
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
            acceptMono(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
        }
    }

    /// The input-only audio queue already provides 16 kHz mono Float32.
    /// Its memory is borrowed until the callback re-enqueues the block.
    func receiveMono(_ data: UnsafeBufferPointer<Float>) {
        lock.withLock {
            guard !closed, failure == nil else { return }
            acceptMono(data)
        }
    }

    private func acceptMono(_ data: UnsafeBufferPointer<Float>) {
        let count = min(data.count, frameLimit - framesCaptured)
        guard count > 0 else { return }
        let converted = UnsafeBufferPointer(rebasing: data.prefix(count))
        if let analyzer { levels = analyzer.measure(converted) }
        // Keep metering and counting time without retaining protected input.
        if !bufferingPaused {
            if let stream {
                if case .dropped = stream.yield(Array(converted)) {
                    failure = .audioConversion
                    stream.finish()
                    return
                }
            } else {
                samples.append(contentsOf: converted)
            }
        }
        framesCaptured += count
    }

    var meter: (levels: SpeechLevels, frames: Int, failure: SpeechError?) {
        lock.withLock { (levels, framesCaptured, failure) }
    }

    /// On Release keeps one buffer but excludes audio while input is paused.
    func pauseBuffering(_ paused: Bool) {
        lock.withLock { bufferingPaused = paused }
    }

    /// Cut at a tap boundary. The converter, meter and recording limit span all fields.
    func redirect(to next: AsyncStream<[Float]>.Continuation?, paused: Bool = false) throws -> [Float] {
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            if let failure { throw failure }
            stream?.finish()
            stream = next
            bufferingPaused = paused
            defer { samples = [] }
            return samples
        }
    }

    func interrupt() {
        lock.withLock {
            guard !closed, failure == nil else { return }
            failure = .audioUnavailable
            stream?.finish()
        }
    }

    func finish(keepingValidAudio: Bool = false) throws -> [Float] {
        try lock.withLock {
            closed = true
            stream?.finish()
            defer { samples = [] }
            if let failure, !keepingValidAudio || framesCaptured == 0 { throw failure }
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

enum CaptureBackend {
    case engine, bluetoothQueue

    init(transport: UInt32) {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetoothQueue
        default:
            self = .engine
        }
    }

    fileprivate static func open(_ stream: AsyncStream<[Float]>.Continuation?) throws -> any RecordingInput {
        guard let device = InputRoute.defaultDevice() else { throw SpeechError.audioUnavailable }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: transport))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else {
            throw SpeechError.audioUnavailable
        }
        switch CaptureBackend(transport: transport) {
        case .bluetoothQueue: return try BluetoothMicrophone(device: device, stream: stream)
        case .engine: return try Microphone(device: device, stream: stream)
        }
    }
}

/// Serialize device lifetime off the UI thread. A delayed cleanup from a
/// cancelled activation must never tear down the next activation's tap.
actor AudioCapture {
    typealias Open = @Sendable (AsyncStream<[Float]>.Continuation?) throws -> any RecordingInput
    private let open: Open
    private var active: (id: UUID, input: any RecordingInput)?

    init(open: @escaping Open = CaptureBackend.open) {
        self.open = open
    }

    @discardableResult
    func start(_ id: UUID, stream: AsyncStream<[Float]>.Continuation? = nil) throws -> SampleBuffer {
        try Task.checkCancellation()
        if let active { _ = try? stop(active.id) }
        try Task.checkCancellation()
        let input = try open(stream)
        active = (id, input)
        if Task.isCancelled {
            _ = try? stop(id)
            throw CancellationError()
        }
        return input.buffer
    }

    func status(_ id: UUID) throws -> (levels: SpeechLevels, frames: Int) {
        guard let active, active.id == id else { throw CancellationError() }
        let meter = active.input.buffer.meter
        if let failure = meter.failure { throw failure }
        guard active.input.running else { throw SpeechError.audioUnavailable }
        return (meter.levels, meter.frames)
    }

    func stop(_ id: UUID) throws -> [Float] {
        try finish(id).samples
    }

    func finish(_ id: UUID) throws -> (samples: [Float], frames: Int) {
        guard let current = active, current.id == id else { return ([], 0) }
        active = nil
        let samples = try current.input.stop()
        return (samples, current.input.buffer.meter.frames)
    }
}

struct InputRoute: Equatable {
    let device: AudioDeviceID
    let hardwareFormat: AVAudioFormat
    let tapFormat: AVAudioFormat

    // After binding a headset, the output bus can still describe the previous
    // playback route (e.g. 44.1 kHz for a 16 kHz microphone). The input node
    // cannot resample. Use one format for the tap, converter and initial check.
    func preparedForCapture() throws -> InputRoute {
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw SpeechError.audioUnavailable
        }
        if tapFormat.sampleRate == hardwareFormat.sampleRate,
           tapFormat.channelCount == hardwareFormat.channelCount { return self }
        return InputRoute(device: device, hardwareFormat: hardwareFormat, tapFormat: hardwareFormat)
    }

    fileprivate static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    fileprivate static func defaultDevice() -> AudioDeviceID? {
        var address = defaultInputAddress
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func current(_ input: AVAudioInputNode) -> InputRoute? {
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard let unit = input.audioUnit,
              AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &device, &size) == noErr,
              device == defaultDevice() else { return nil }
        return InputRoute(device: device, hardwareFormat: input.inputFormat(forBus: 0),
                          tapFormat: input.outputFormat(forBus: 0))
    }
}

/// AVAudioEngine can announce our own device binding after start() succeeds.
/// Read the graph on AudioCapture's executor, never on AVFAudio's notification queue.
final class InputRouteMonitor {
    private let needsCheck = OSAllocatedUnfairLock(initialState: true)
    private let observer: NSObjectProtocol
    private let original: InputRoute
    private let buffer: SampleBuffer

    init(engine: AVAudioEngine, original: InputRoute, buffer: SampleBuffer) {
        self.original = original
        self.buffer = buffer
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil) { [needsCheck] _ in
                needsCheck.withLock { $0 = true }
            }
    }

    deinit { NotificationCenter.default.removeObserver(observer) }

    func validate(running: Bool, current: () -> InputRoute?) -> Bool {
        let changed = needsCheck.withLock { pending in
            defer { pending = false }
            return pending
        }
        guard running, !changed || current() == original else {
            buffer.interrupt()
            return false
        }
        return true
    }
}

/// Both capture paths stop on a real input change, even when the new device
/// uses exactly the same sample rate and channel count.
private final class DefaultInputMonitor {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let listener: AudioObjectPropertyListenerBlock

    init(device: AudioDeviceID, buffer: SampleBuffer) throws {
        let changed: AudioObjectPropertyListenerBlock = { _, _ in
            if InputRoute.defaultDevice() != device { buffer.interrupt() }
        }
        var address = InputRoute.defaultInputAddress
        guard AudioObjectAddPropertyListenerBlock(system, &address, nil, changed) == noErr else {
            throw SpeechError.audioUnavailable
        }
        listener = changed
        guard InputRoute.defaultDevice() == device else { throw SpeechError.audioUnavailable }
    }

    deinit {
        var address = InputRoute.defaultInputAddress
        AudioObjectRemovePropertyListenerBlock(system, &address, nil, listener)
    }
}

private final class Microphone: RecordingInput {
    private let engine = AVAudioEngine()
    let buffer: SampleBuffer
    private var active = false
    private var monitor: InputRouteMonitor?
    private let deviceMonitor: DefaultInputMonitor

    init(device: AudioDeviceID, stream: AsyncStream<[Float]>.Continuation?) throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw SpeechError.audioUnavailable }
        let input = engine.inputNode
        // Pin this session to one device even if macOS selects a fallback.
        var selected = device
        guard let unit = input.audioUnit,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &selected, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr,
              let bound = InputRoute.current(input), bound.device == device else { throw SpeechError.audioUnavailable }
        let original = try bound.preparedForCapture()
        buffer = try SampleBuffer(format: original.tapFormat, stream: stream)
        deviceMonitor = try DefaultInputMonitor(device: device, buffer: buffer)
        monitor = InputRouteMonitor(engine: engine, original: original, buffer: buffer)
        input.installTap(onBus: 0, bufferSize: 1024, format: original.tapFormat, block: Self.tap(buffer))
        do {
            try engine.start()
            active = true
        } catch {
            monitor = nil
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
            monitor = nil
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            active = false
        }
        return try buffer.finish(keepingValidAudio: true)
    }

    var running: Bool {
        guard let monitor else { return false }
        return monitor.validate(running: engine.isRunning) { InputRoute.current(engine.inputNode) }
    }
}

/// Bluetooth playback can switch between stereo and headset profiles during
/// startup. Binding the shared AVAudioEngine I/O unit races that switch and
/// can block its teardown. An input queue owns only the selected microphone.
private final class BluetoothMicrophone: RecordingInput {
    private var queue: AudioQueueRef?
    private let deviceMonitor: DefaultInputMonitor
    let buffer: SampleBuffer

    init(device: AudioDeviceID, stream: AsyncStream<[Float]>.Continuation?) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(Recognizer.sampleRate), channels: 1) else {
            throw SpeechError.audioUnavailable
        }
        buffer = try SampleBuffer(format: format, stream: stream)
        deviceMonitor = try DefaultInputMonitor(device: device, buffer: buffer)
        // AudioQueue accepts interleaved PCM. The layout is identical for mono.
        var description = format.streamDescription.pointee
        description.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        let callbacks = DispatchQueue(label: "tinySR.headset.input", qos: .userInitiated)
        var created: AudioQueueRef?
        let status = AudioQueueNewInputWithDispatchQueue(&created, &description, 0, callbacks) { [buffer] q, block, _, _, _ in
            let count = Int(block.pointee.mAudioDataByteSize) / MemoryLayout<Float>.stride
            let samples = block.pointee.mAudioData.assumingMemoryBound(to: Float.self)
            buffer.receiveMono(UnsafeBufferPointer(start: samples, count: count))
            if AudioQueueEnqueueBuffer(q, block, 0, nil) != noErr { buffer.interrupt() }
        }
        guard status == noErr, let created else { throw SpeechError.audioUnavailable }
        do {
            try Self.bind(created, to: device)
            for _ in 0..<3 {
                var block: AudioQueueBufferRef?
                let bytes = UInt32(1024 * MemoryLayout<Float>.stride)
                guard AudioQueueAllocateBuffer(created, bytes, &block) == noErr, let block,
                      AudioQueueEnqueueBuffer(created, block, 0, nil) == noErr else {
                    throw SpeechError.audioUnavailable
                }
            }
            guard InputRoute.defaultDevice() == device, AudioQueueStart(created, nil) == noErr else {
                throw SpeechError.audioUnavailable
            }
            queue = created
        } catch {
            AudioQueueDispose(created, true)
            throw error
        }
    }

    private static func bind(_ queue: AudioQueueRef, to device: AudioDeviceID) throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: uid))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
              uid != nil else { throw SpeechError.audioUnavailable }
        defer { uid?.release() }
        guard AudioQueueSetProperty(queue, kAudioQueueProperty_CurrentDevice, &uid, size) == noErr else {
            throw SpeechError.audioUnavailable
        }
    }

    var running: Bool {
        guard let queue else { return false }
        // IsRunning can turn true asynchronously. Before the first frame the
        // normal startup deadline applies. Once audio arrives a stop is final.
        if buffer.meter.frames == 0 { return true }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        return AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &value, &size) == noErr && value != 0
    }

    private func dispose() {
        if let queue { AudioQueueDispose(queue, true) }
        queue = nil
    }

    deinit { dispose() }

    func stop() throws -> [Float] {
        defer { dispose() }
        return try buffer.finish(keepingValidAudio: true)
    }
}
