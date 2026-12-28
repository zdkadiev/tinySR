import Foundation

private actor Updates {
    private(set) var changes = [Double]()
    func record(_ time: Double) { changes.append(time) }
}

/// Replay PCM without sleeping. Measures inference throughput, excluding the
/// microphone, the target application's paste handling and Core ML startup.
@main
enum Measure {
    static func main() async throws {
        let args = CommandLine.arguments
        let models = URL(fileURLWithPath: args[1])
        let engine = Recognizer(models: models)
        let revise = ProcessInfo.processInfo.environment["REVISE"] == "1"
        let gpu = args[2] == "gpu"
        let start = ProcessInfo.processInfo.systemUptime
        if gpu { GPUEncoder.start(in: models, wait: true) }
        let setup = ProcessInfo.processInfo.systemUptime - start
        for path in args.dropFirst(3) {
            let url = URL(fileURLWithPath: path)
            let samples = try SampleBuffer.read(url)
            let code = url.deletingPathExtension().lastPathComponent
            guard let language = Language(rawValue: code) else { throw SpeechError.languageDetection }
            let updates = Updates()
            let audio = AsyncStream<[Float]> { continuation in
                for index in stride(from: 0, to: samples.count, by: 1600) {
                    continuation.yield(Array(samples[index..<min(index + 1600, samples.count)]))
                }
                continuation.finish()
            }
            let before = GPUEncoder.count
            let cpu = clock()
            let begin = ProcessInfo.processInfo.systemUptime
            let result = try await engine.listen(to: audio, language: language, reviseOnRelease: revise) { _ in
                await updates.record(ProcessInfo.processInfo.systemUptime - begin)
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            let changes = await updates.changes
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let row: [String: Any] = [
                "clip": url.deletingLastPathComponent().lastPathComponent + "/" + code,
                "backend": args[2], "setup": setup, "seconds": elapsed,
                "cpu": Double(clock() - cpu) / Double(CLOCKS_PER_SEC),
                "peakMB": Double(usage.ru_maxrss) / 1e6,
                "gpuCalls": GPUEncoder.count - before, "duration": Double(samples.count) / 16000,
                "updates": changes.count, "transcript": result.text
            ]
            let json = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
            FileHandle.standardOutput.write(json + Data([10]))
        }
        if gpu && GPUEncoder.count == 0 { throw SpeechError.model("No GPU predictions") }
    }
}
