import Foundation

private actor Log {
    private(set) var changes: [[String: String]] = []
    func add(_ text: String, at time: Double) {
        guard !text.isEmpty else { return }
        changes.append(["time": String(time), "text": text])
    }
}

private func now() -> Double { ProcessInfo.processInfo.systemUptime }

@main enum Replay {
    static func main() async throws {
        let args = CommandLine.arguments
        let models = URL(fileURLWithPath: args[1])
        let start = now()
        if args[2] == "gpu" { GPUEncoder.start(in: models, wait: true) }
        let setup = now() - start
        let mode = args[3]
        let realtime = args[4] != "fast"
        let environment = ProcessInfo.processInfo.environment
        func prepared() -> Recognizer {
            #if CURRENT
            var engine = Recognizer(models: models)
            if let terms = environment["REPLAY_TERMS"] {
                engine.profile.terms = terms.split(separator: " ").map { VocabularyEntry(term: String($0)) }
            }
            return engine
            #else
            return Recognizer(models: models)
            #endif
        }
        let warm = prepared()
        for path in args.dropFirst(5) {
            let engine = environment["REPLAY_COLD"] == "1" ? prepared() : warm
            let audio = try SampleBuffer.read(URL(fileURLWithPath: path))
            let samples = args[4] == "start" ? Array(audio.prefix(44800)) : audio
            let log = Log()
            let (input, output) = AsyncStream<[Float]>.makeStream()
            let calls = GPUEncoder.count
            let cpu = clock()
            let begin = now()
            let task = Task.detached(priority: .userInitiated) {
                if mode == "release" {
                    return try await engine.transcribeOnStop(input, language: .automatic)
                }
                return try await engine.listen(to: input, language: .automatic, reviseOnRelease: mode == "editor") {
                    await log.add(mode == "editor" ? $0.visible : $0.committed, at: now() - begin)
                }
            }
            for i in stride(from: 0, to: samples.count, by: 1024) {
                let end = min(i + 1024, samples.count)
                let delay = begin + Double(end) / 16000 - now()
                if realtime, delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                if mode != "release" { output.yield(Array(samples[i..<end])) }
            }
            let stop = now()
            if mode == "release" { output.yield(samples) }
            output.finish()
            let result = try await task.value
            let end = now()
            await log.add(result.text, at: end - begin)
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let row: [String: Any] = [
                "changes": await log.changes, "setup": setup, "elapsed": end - begin,
                "stop": end - stop, "duration": Double(samples.count) / 16000,
                "cpu": Double(clock() - cpu) / Double(CLOCKS_PER_SEC),
                "peakMB": Double(usage.ru_maxrss) / 1e6, "gpuCalls": GPUEncoder.count - calls
            ]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: row) + Data([10]))
        }
        if args[2] == "gpu", GPUEncoder.count == 0 { throw SpeechError.model("No GPU predictions") }
    }
}
