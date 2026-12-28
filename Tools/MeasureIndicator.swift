import AppKit
import Darwin
import IOKit
import QuartzCore

private struct Usage {
    let cpu: Double
    let footprint: Double
    let peak: Double
    let energy: Double
    let gpu: UInt64

    init() {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(status == 0)
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        cpu = Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        footprint = Double(info.ri_phys_footprint) / 1048576
        peak = Double(info.ri_lifetime_max_phys_footprint) / 1048576
        energy = Double(info.ri_energy_nj) / 1e6

        var power = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: power) / 4)
        let result = withUnsafeMutablePointer(to: &power) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        gpu = power.gpu_energy.task_gpu_utilisation
    }
}

/// Sample the screen only for the pacing run. A display link during the
/// energy comparison would itself affect the refresh rate and wakeups.
@MainActor
final class FrameProbe: NSObject {
    private let panel: NSPanel
    private let screen: NSScreen
    private var link: CADisplayLink?
    private var sampler: Timer?
    private var arrivals = [Double]()
    private var timestamps = [Double]()
    private var displayUpdates = [Double]()

    init(panel: NSPanel) throws {
        guard let screen = panel.screen else { throw CocoaError(.featureUnsupported) }
        self.panel = panel
        self.screen = screen
        print("Screen maximum \(screen.maximumFramesPerSecond) Hz · scale \(screen.backingScaleFactor)")
    }

    func start(fps: Int) {
        arrivals.removeAll(keepingCapacity: true)
        timestamps.removeAll(keepingCapacity: true)
        displayUpdates.removeAll(keepingCapacity: true)
        if CommandLine.arguments.contains("--passive") {
            // Observe screen timestamps without requesting a refresh cadence.
            let timer = Timer(timeInterval: 0.002, target: self, selector: #selector(observeDisplay),
                              userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            sampler = timer
            return
        }
        let link = screen.displayLink(target: self, selector: #selector(tick))
        let maximum = Float(min(fps, screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        arrivals.append(CACurrentMediaTime())
        timestamps.append(link.timestamp)
        observeDisplay()
    }

    @objc private func observeDisplay() {
        let update = screen.lastDisplayUpdateTimestamp
        if update > 0 && displayUpdates.last != update { displayUpdates.append(update) }
    }

    func stop(_ name: String) {
        link?.invalidate()
        link = nil
        sampler?.invalidate()
        sampler = nil
        precondition(panel.screen == screen, "The indicator moved displays. Repeat the run on one screen.")
        for (kind, times) in [("callback", arrivals), ("link", timestamps), ("display", displayUpdates)] {
            if times.isEmpty && kind != "display" { continue }
            guard times.count > 1 else { print("pacing \(name) \(kind) unavailable"); continue }
            let intervals = zip(times.dropFirst(), times).map { 1000 * ($0 - $1) }.sorted()
            let hz = Double(intervals.count) / (times.last! - times.first!)
            let p50 = intervals[intervals.count / 2]
            let p99 = intervals[intervals.count * 99 / 100]
            print(String(format: "pacing %@ %@ n=%d hz=%.2f p50=%.3f p99=%.3f max=%.3f over50=%d",
                         name, kind, intervals.count, hz, p50, p99, intervals.last!, intervals.filter { $0 > 50 }.count))
        }
    }
}

@main @MainActor
private enum MeasureIndicator {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                #if STRESS
                try await stress()
                #else
                try await measure()
                #endif
                app.terminate(nil)
            } catch {
                print("Measurement failed: \(error)")
                exit(1)
            }
        }
        app.run()
    }

    private static func measure() async throws {
        let pacing = CommandLine.arguments.contains("--frames") || CommandLine.arguments.contains("--passive")
        let seconds = Double(ProcessInfo.processInfo.environment["SAMPLE_SECONDS"] ?? "") ?? 8
        guard seconds.isFinite, seconds > 0 else { throw CocoaError(.validationNumberTooSmall) }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        defer { if service != 0 { IOObjectRelease(service) } }
        try await Task.sleep(for: .milliseconds(350))
        let cold = Usage()
        let start = CACurrentMediaTime()
        let indicator = Indicator()
        let initialized = CACurrentMediaTime()
        try await Task.sleep(for: .milliseconds(350))
        let prepared = Usage()
        let trigger = CACurrentMediaTime()
        indicator.recording()
        CATransaction.flush()
        let shown = CACurrentMediaTime()
        #if BASELINE
        guard let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) as? NSPanel
        else { throw CocoaError(.featureUnsupported) }
        #else
        let panel = indicator.panel
        #endif
        let probe = try FrameProbe(panel: panel)
        print(String(format: "initial footprint=%.3f prepared=%.3f MiB init=%.3f first-show=%.3f ms",
                     cold.footprint, prepared.footprint, (initialized - start) * 1000, (shown - trigger) * 1000))
        for phase in ["listening", "speaking", "processing", "hidden"] {
            if phase == "processing" {
                #if BASELINE
                indicator.show("Transcribing…", symbol: "waveform", duration: nil)
                #else
                indicator.processing()
                #endif
            } else if phase == "hidden" {
                indicator.hide()
                if pacing { break }
            }
            try await Task.sleep(for: .milliseconds(700))
            if pacing { probe.start(fps: phase == "speaking" ? 120 : 60) }
            let before = Usage()
            let origin = CACurrentMediaTime()
            var utilization = [Double]()
            var updates = [Double]()
            let recording = phase == "listening" || phase == "speaking"
            var tick = 0
            while CACurrentMediaTime() - origin < seconds {
                let elapsed = CACurrentMediaTime() - origin
                if recording {
                    let level = phase == "speaking" ? SimulatedSpeech.sample(at: elapsed) : .silence
                    let begin = CACurrentMediaTime()
                    #if BASELINE
                    indicator.update(rms: level.rms, seconds: Int(elapsed))
                    #else
                    indicator.update(level)
                    #endif
                    updates.append(1000 * (CACurrentMediaTime() - begin))
                }
                // IOAccelerator observes all GPU clients including WindowServer.
                if !pacing && service != 0 && tick % 5 == 0 {
                    let property = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)
                    if let data = property?.takeRetainedValue() as? [String: Any],
                       let usage = data["Device Utilization %"] as? Double { utilization.append(usage) }
                }
                tick += recording ? 1 : 5
                let remaining = origin + min(Double(tick) * 0.05, seconds) - CACurrentMediaTime()
                if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            }
            let elapsed = CACurrentMediaTime() - origin
            let after = Usage()
            if pacing {
                probe.stop(phase)
                if !updates.isEmpty {
                    updates.sort()
                    print(String(format: "updates %@ p99=%.3f max=%.3f ms", phase,
                                 updates[updates.count * 99 / 100], updates.last!))
                }
            } else {
                let gpu = utilization.reduce(0, +) / Double(utilization.count)
                print(String(format: "resources %@ seconds=%.3f cpu=%.3f footprint=%.3f peak=%.3f energy_mW=%.3f gpu_device=%.2f gpu_task_delta=%llu",
                             phase, elapsed, 100 * (after.cpu - before.cpu) / elapsed,
                             after.footprint, after.peak, (after.energy - before.energy) / elapsed, gpu,
                             after.gpu - before.gpu))
            }
        }
    }
}
