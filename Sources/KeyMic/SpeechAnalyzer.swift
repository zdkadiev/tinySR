import Accelerate

/// Keep only a 32 ms sliding window, including when live decoding owns
/// the audio chunks. SampleBuffer serializes calls under its capture lock.
final class SpeechAnalyzer {
    private static let log2Size: vDSP_Length = 9
    private static let size = 1 << log2Size
    private let setup: FFTSetup
    private let window: [Float]
    private let normalization: Float
    private var history = [Float](repeating: 0, count: size)
    private var input = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imaginary = [Float](repeating: 0, count: size / 2)
    private var power = [Float](repeating: 0, count: size / 2)

    init?() {
        guard let setup = vDSP_create_fftsetup(Self.log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                             count: Self.size, isHalfWindow: false)
        // vDSP's real transform doubles the complex coefficients. Account for
        // the missing negative frequencies and the energy of the Hann window.
        normalization = 1 / (2 * Float(Self.size) * vDSP.sumOfSquares(window))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func measure(_ pcm: UnsafeBufferPointer<Float>) -> SpeechLevels {
        guard let base = pcm.baseAddress, !pcm.isEmpty else { return .silence }
        var rms: Float = 0
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(pcm.count))
        let count = min(pcm.count, Self.size)
        let retained = Self.size - count
        history.withUnsafeMutableBufferPointer { values in
            let start = values.baseAddress!
            if retained > 0 { memmove(start, start + count, retained * MemoryLayout<Float>.stride) }
            start.advanced(by: retained).update(from: base + (pcm.count - count), count: count)
        }
        vDSP_vmul(history, 1, window, 1, &input, 1, vDSP_Length(Self.size))
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                let bins = vDSP_Length(Self.size / 2)
                input.withUnsafeBytes { bytes in
                    vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, bins)
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2Size, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, bins)
            }
        }
        // 31.25 Hz per bin at 16 kHz. Skip DC, Nyquist (packed into DC) and rumble.
        func band(_ range: Range<Int>) -> Float {
            (vDSP.sum(power[range]) * normalization).squareRoot()
        }
        return SpeechLevels(rms: rms, low: band(2..<11), mid: band(11..<80), high: band(80..<256))
    }
}
