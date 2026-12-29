import Foundation

private func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    precondition(status == KERN_SUCCESS)
    return Double(info.resident_size) / 1e6
}

/// Pull-driven synthetic playback keeps the test producer's memory constant too.
private actor ReplaySource {
    let fixture: [Float]
    let duration: Int
    var offset = 0
    var commits = 0

    init(_ fixture: [Float], minutes: Int) {
        self.fixture = fixture
        duration = minutes * 60 * Recognizer.sampleRate
    }

    func committed() { commits += 1 }

    func next() -> [Float]? {
        if offset % (60 * Recognizer.sampleRate) == 0 {
            print("seconds=\(offset / Recognizer.sampleRate) residentMB=\(residentMB()) commits=\(commits)")
        }
        guard offset < duration else { return nil }
        let start = offset % fixture.count
        let n = min(1600, duration - offset, fixture.count - start)
        offset += n
        return Array(fixture[start..<(start + n)])
    }
}

@main enum ContinuousReplay {
    static func main() async throws {
        let args = CommandLine.arguments
        let models = URL(fileURLWithPath: args[1])
        GPUEncoder.start(in: models, wait: true)
        let silence = args[2] == "silence"
        let samples = silence ? Array(repeating: Float(0), count: 16000)
            : try SampleBuffer.read(URL(fileURLWithPath: args[2]))
        let source = ReplaySource(samples, minutes: Int(args[3])!)
        let input = AsyncStream(unfolding: { await source.next() })
        do {
            _ = try await Recognizer(models: models).continuous(input, language: .automatic,
                onDraft: { _ in }, onCommit: { _ in await source.committed() })
        } catch SpeechError.noSpeech {}
        let commits = await source.commits
        precondition(silence ? commits == 0 : commits > 0)
    }
}
