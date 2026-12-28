import Foundation

/// Linear RMS amplitudes from the mono 16 kHz stream. No audio leaves the capture buffer.
struct SpeechLevels: Sendable, Equatable {
    let rms: Float
    let low: Float
    let mid: Float
    let high: Float

    static let silence = SpeechLevels(rms: 0, low: 0, mid: 0, high: 0)
}

struct SpeechReaction: Equatable {
    let width: CGFloat
    let height: CGFloat
    let wave: CGFloat
    let flareScale: CGFloat
    let shine: Float

    init(_ levels: SpeechLevels) {
        func intensity(_ amplitude: Float) -> CGFloat {
            guard amplitude.isFinite, amplitude > 0 else { return 0 }
            return CGFloat(min(1, max(0, (20 * log10(amplitude) + 56) / 43)))
        }
        width = 1 + 0.78 * intensity(levels.rms)
        height = 1 + 0.13 * intensity(levels.low)
        wave = 7 * intensity(levels.mid)
        flareScale = 0.95 + 0.25 * intensity(levels.mid)
        shine = 0.53 + 0.47 * Float(intensity(levels.high))
    }

    func isSpeaking(wasSpeaking: Bool) -> Bool {
        // Hysteresis keeps quiet gaps between syllables from toggling the refresh preference.
        width > (wasSpeaking ? 1.09 : 1.2)
    }
}
