/// Linear RMS amplitudes from the mono 16 kHz stream. No audio leaves the capture buffer.
struct SpeechLevels: Sendable, Equatable {
    let rms: Float
    let low: Float
    let mid: Float
    let high: Float

    static let silence = SpeechLevels(rms: 0, low: 0, mid: 0, high: 0)
}
