import Foundation

/// Measure the same in-process path used after key release, including fresh model loading.
@main
enum Measure {
    static func main() throws {
        let arguments = CommandLine.arguments
        let models = URL(fileURLWithPath: arguments[1])
        for path in arguments.dropFirst(2) {
            let url = URL(fileURLWithPath: path)
            let samples = try SampleBuffer.read(url)
            let seconds = Double(samples.count) / Double(Recognizer.sampleRate)
            var times = [Double]()
            for _ in 0..<7 {
                let start = ProcessInfo.processInfo.systemUptime
                let result = try Recognizer(models: models).transcribe(samples, language: .automatic)
                times.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
                guard result.language.rawValue == url.deletingPathExtension().lastPathComponent else {
                    throw SpeechError.languageDetection
                }
            }
            times.sort()
            print(String(format: "%@ • %.2f s audio • median %.0f ms • %.0f–%.0f ms across 7 runs",
                         url.lastPathComponent, seconds, times[3], times[0], times[6]))
        }
    }
}
