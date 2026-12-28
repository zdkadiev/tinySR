import AppKit
import QuartzCore

// Only linked in this compiler-instrumented probe, never the app or preview.
@_silgen_name("__llvm_profile_reset_counters")
private func resetCounters()

@main @MainActor
private enum CheckHidden {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let indicator = Indicator()
        indicator.recording()
        indicator.update(SpeechLevels(rms: 0.21, low: 0.2, mid: 0.1, high: 0.05), seconds: 1)
        CATransaction.flush()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.36))
        indicator.processing()
        indicator.success(sound: false, copied: true)
        indicator.recording()
        indicator.hide()
        CATransaction.flush()
        let root = indicator.panel.contentView!.layer!
        precondition(isStopped(root))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        resetCounters()
        withExtendedLifetime(indicator) {
            // Exceed both the pending dismissal and the 18-second palette refill.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 20))
            precondition(isStopped(root))
        }
    }

    private static func isStopped(_ layer: CALayer) -> Bool {
        guard layer.animationKeys()?.isEmpty != false, layer.mask?.animationKeys()?.isEmpty != false else {
            return false
        }
        return (layer.sublayers ?? []).allSatisfy(isStopped)
    }
}
