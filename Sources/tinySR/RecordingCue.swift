import AVFoundation
import CoreAudio
import Foundation

@MainActor
enum RecordingCue {
    case start, stop

    private static let player = RecordingCuePlayer(play: playTone)

    private static func playTone(_ cue: RecordingCue, finished: @escaping @MainActor () -> Void) {
        switch cue {
        case .start:
            begin.play(finished)
        case .stop:
            Task {
                await HeadsetOutput.waitForPlayback()
                end.play(finished)
            }
        }
    }
    private static let begin = Tone("dt-begin", fallback: "Bottle")
    private static let end = Tone("dt-confirm", fallback: "Pop")

    func play() {
        Self.player.enqueue(self)
    }
}

/// Keep each native player alive until playback finishes. Leave the file
/// at its original level and let the user's output volume control loudness.
@MainActor
private final class Tone: NSObject, AVAudioPlayerDelegate {
    private let paths: [String]
    private var audio: AVAudioPlayer?
    private var completion: (@MainActor () -> Void)?

    init(_ name: String, fallback: String) {
        paths = [
            "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/\(name).caf",
            "/System/Library/Sounds/\(fallback).aiff"
        ]
        super.init()
    }

    func play(_ finished: @escaping @MainActor () -> Void) {
        completion = finished
        // A player prepared in headset mode can outlive that audio route.
        for path in paths {
            guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { continue }
            player.delegate = self
            audio = player
            if player.play() { return }
        }
        finish()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in finish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in finish() }
    }

    private func finish() {
        let callback = completion
        audio?.delegate = nil
        audio = nil
        completion = nil
        callback?()
    }
}

/// A quick release can arrive while the start tone is still playing.
/// Serialize just the cues, keeping capture and recognition independent.
@MainActor
final class RecordingCuePlayer {
    typealias Play = @MainActor (RecordingCue, @escaping @MainActor () -> Void) -> Void
    private let play: Play
    private var queue: [RecordingCue] = []

    init(play: @escaping Play) {
        self.play = play
    }

    func enqueue(_ cue: RecordingCue) {
        queue.append(cue)
        if queue.count == 1 { playNext() }
    }

    private func playNext() {
        guard let next = queue.first else { return }
        play(next) { [weak self] in
            guard let self else { return }
            self.queue.removeFirst()
            self.playNext()
        }
    }
}

/// Bluetooth headsets can switch from narrowband microphone audio back
/// to stereo after capture stops. Wait only on the cue playback path.
enum HeadsetOutput {
    static func waitForPlayback(
        sampleRate: () -> Double? = bluetoothRate,
        sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async {
        // Another app may keep the headset microphone open indefinitely.
        for _ in 0..<24 {
            guard let rate = sampleRate() else { return }
            if rate >= 44_100 { break }
            await sleep(.milliseconds(25))
        }
        // The Bluetooth output restarts shortly after the format changes.
        await sleep(.milliseconds(175))
    }

    private static func bluetoothRate() -> Double? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let device = property(system, kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        guard device != kAudioObjectUnknown else { return nil }
        switch property(device, kAudioDevicePropertyTransportType, UInt32(0)) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return property(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        default:
            return nil
        }
    }

    private static func property<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer.baseAddress!)
        }
        return status == noErr ? value : initial
    }
}
