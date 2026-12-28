import AppKit
import IOKit.graphics
import QuartzCore

struct DropletEnvironment: Equatable {
    var hour: Double = 12
    var brightness: Double = 0.5
    var dark = false
    var lowPower = false
    var reduceMotion = false
    var reduceTransparency = false
    var increaseContrast = false
    var maximumFPS = 60

    @MainActor static func current(screen: NSScreen?, appearance: NSAppearance) -> Self {
        let clock = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute, .second], from: Date())
        let workspace = NSWorkspace.shared
        let hour = Double(clock.hour ?? 12) + Double(clock.minute ?? 0) / 60 + Double(clock.second ?? 0) / 3600
        return Self(hour: hour, brightness: brightness(on: screen),
                    dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                    lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
                    reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                    increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
                    maximumFPS: screen?.maximumFramesPerSecond ?? 60)
    }

    /// The built-in backlight may expose a read-only brightness range via IOKit.
    /// Never apply the laptop's setting to an external monitor.
    @MainActor private static func brightness(on screen: NSScreen?) -> Double {
        guard let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) != 0 else { return 0.5 }
        for name in ["AppleARMBacklight", "AppleBacklightDisplay"] {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }
            let property = IORegistryEntryCreateCFProperty(service, kIODisplayParametersKey as CFString, nil, 0)
            guard let parameters = property?.takeRetainedValue() as? [String: Any],
                  let range = parameters[kIODisplayBrightnessKey] as? [String: Double],
                  let value = range[kIODisplayValueKey], let lo = range[kIODisplayMinValueKey],
                  let hi = range[kIODisplayMaxValueKey], hi > lo else { continue }
            return min(1, max(0, (value - lo) / (hi - lo)))
        }
        return 0.5
    }

    func frameRate(adaptive: Bool) -> CAFrameRateRange {
        let fps = Float(maximumFPS > 0 ? maximumFPS : 60)
        let maximum = min(fps, adaptive ? 120 : 60)
        return CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
    }
}
