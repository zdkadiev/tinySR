import AVFoundation
import Foundation

@MainActor
enum RecordingCue {
    case start, stop, completed

    private static let player = RecordingCuePlayer { cue, finished in
        switch cue {
        case .start: begin.play(finished)
        case .stop: end.play(finished)
        case .completed: delivered.play(finished)
        }
    }
    private static let begin = Tone(dictation: "dt-begin", system: "Bottle")
    private static let end = Tone(dictation: "dt-confirm", system: "Pop")
    private static let delivered = Tone(system: "Tink")

    func play() {
        Self.player.enqueue(self)
    }
}

/// Keep each native player alive until playback finishes. Leave the file
/// at its original level and let the user's output volume control loudness.
@MainActor
private final class Tone: NSObject, AVAudioPlayerDelegate {
    private let audio: AVAudioPlayer?
    private var completion: (@MainActor () -> Void)?

    init(dictation: String? = nil, system: String) {
        var paths = ["/System/Library/Sounds/\(system).aiff"]
        if let dictation {
            paths.insert("/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/\(dictation).caf", at: 0)
        }
        audio = paths.lazy.compactMap { try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: $0)) }.first
        super.init()
        audio?.delegate = self
    }

    func play(_ finished: @escaping @MainActor () -> Void) {
        completion = finished
        guard let audio else { finish(); return }
        audio.currentTime = 0
        if !audio.play() { finish() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in finish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in finish() }
    }

    private func finish() {
        let callback = completion
        completion = nil
        callback?()
    }
}

/// A quick release can arrive while the start tone is still playing.
/// Serialize just the cues, keeping capture and recognition independent.
@MainActor
final class RecordingCuePlayer {
    typealias Play = (RecordingCue, @escaping @MainActor () -> Void) -> Void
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
