import AppKit

/// Use the system's installed dictation tones without bundling any sound files.
@MainActor
enum RecordingCue {
    case start, stop

    private static let begin = load("dt-begin", fallback: "Tink")
    private static let end = load("dt-confirm", fallback: "Pop")

    private static func load(_ name: String, fallback: String) -> NSSound? {
        let directory = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources")
        return NSSound(contentsOf: directory.appendingPathComponent(name + ".caf"), byReference: true)
            ?? NSSound(named: NSSound.Name(fallback))
    }

    func play() {
        Self.begin?.stop()
        Self.end?.stop()
        let tone = self == .start ? Self.begin : Self.end
        tone?.volume = 0.35
        tone?.play()
    }
}
