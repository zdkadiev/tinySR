import Foundation

/// A deterministic envelope with syllables, short pauses and independent
/// bass, vowel and sibilant peaks. The preview never produces or reads PCM.
enum SimulatedSpeech {
    static func sample(at time: Double) -> SpeechLevels {
        let phrase = time.truncatingRemainder(dividingBy: 3.7)
        guard phrase < 3.28 else { return .silence }
        let beat = 22 * time + 1.5 * sin(7 * time)
        let vowel = 0.5 + 0.5 * sin(beat)
        let stress = 0.6 + 0.4 * cos(4.5 * time)
        let level = Float(0.002 + 0.21 * stress * vowel * vowel)
        let bass = Float(0.45 + 0.36 * sin(8 * time))
        let air = Float(pow(max(0, cos(beat - 0.6)), 4))
        return SpeechLevels(rms: level, low: level * bass, mid: level * (1 - 0.54 * bass), high: level * air)
    }
}
