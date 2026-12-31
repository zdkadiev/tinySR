import AppKit
import QuartzCore
import Testing
@testable import tinySR

@MainActor
private func animations(_ layer: CALayer) -> [CAAnimation] {
    var result = (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) }
    if let mask = layer.mask { result += animations(mask) }
    for child in layer.sublayers ?? [] { result += animations(child) }
    return result
}

private let speaking = SpeechLevels(rms: 0.15, low: 0.05, mid: 0.08, high: 0.04)

@MainActor @Test func rendererRunsAheadAndDropsLateAudioAfterProcessingOrHide() throws {
    let droplet = DropletRenderer()
    #expect(animations(droplet.root).isEmpty)
    var environment = DropletEnvironment(maximumFPS: 120)
    droplet.activate(in: environment, seed: 7)
    let listening = animations(droplet.root)
    #expect(listening.contains { $0 is CASpringAnimation && $0.preferredFrameRateRange.maximum == 120 })
    #expect(listening.contains { $0 is CAKeyframeAnimation && $0.repeatCount > 100 && $0.preferredFrameRateRange.preferred == 60 })
    droplet.update(speaking)
    #expect(droplet.phase == .speaking)
    let moving = animations(droplet.root)
    #expect(moving.contains { $0.repeatCount > 100 && $0.preferredFrameRateRange.maximum == 120 })
    droplet.update(.silence)
    #expect(droplet.phase == .listening)
    droplet.process()
    droplet.update(speaking)
    #expect(droplet.phase == .processing)
    let processing = animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
    let flow = try #require(processing.first { $0.keyPath == "locations" })
    let stops = try #require(flow.values as? [[NSNumber]])
    #expect(stops.contains { $0.first!.doubleValue > 0.2 && $0.last!.doubleValue < 0.8 })
    environment.lowPower = true
    droplet.refresh(environment)
    #expect(droplet.phase == .processing)
    droplet.finish(success: true)
    #expect(droplet.phase == .success)
    droplet.stop()
    droplet.update(speaking)
    droplet.refresh(environment)
    #expect(droplet.phase == .hidden)
    #expect(animations(droplet.root).isEmpty)
}

@MainActor @Test func lowPowerSimplifiesTheSceneAndReducedMotionStopsLoops() {
    let droplet = DropletRenderer()
    var environment = DropletEnvironment(maximumFPS: 120)
    droplet.activate(in: environment)
    func loops() -> [CAAnimation] { animations(droplet.root).filter { $0.repeatCount > 100 } }
    let full = loops().count
    environment.lowPower = true
    droplet.refresh(environment)
    #expect(!loops().isEmpty)
    #expect(loops().count < full)
    droplet.update(speaking)
    #expect(loops().contains { $0.preferredFrameRateRange.preferred == 120 })
    environment.reduceMotion = true
    environment.reduceTransparency = true
    droplet.refresh(environment)
    droplet.update(.silence)
    droplet.process()
    #expect(loops().isEmpty)
    #expect(!animations(droplet.root).contains { $0 is CASpringAnimation })
    droplet.stop()
}

// These tests order real floating panels in the same AppKit session.
@MainActor @Suite(.serialized) struct IndicatorTests {
    @Test func panelIsClickThroughAndShowsOnlyThePlanetClockDuringCapture() throws {
        _ = NSApplication.shared
        let indicator = Indicator()
        defer { indicator.hide() }
        let previousKey = NSApp.keyWindow
        let prepared = try #require(indicator.panel.contentView)
        #expect(!indicator.panel.isVisible)
        #expect(indicator.phase == .hidden)
        indicator.recording()
        let panel = indicator.panel
        #expect(panel.isVisible)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(!panel.isKeyWindow && NSApp.keyWindow === previousKey)
        let view = try #require(panel.contentView)
        #expect(view === prepared)
        #expect(panel.ignoresMouseEvents)
        #expect(view.subviews.isEmpty)
        let layer = try #require(view.layer)
        func orbits() -> [CAKeyframeAnimation] {
            animations(layer).compactMap { $0 as? CAKeyframeAnimation }
                .filter { $0.keyPath == "position" && $0.duration == 60 }
        }
        let clock = try #require(orbits().first)
        let positions = try #require(clock.values as? [NSValue])
        let times = try #require(clock.keyTimes)
        let ticks = zip(positions, times).filter { abs($1.doubleValue * 60 - ($1.doubleValue * 60).rounded()) < 0.0001 }
        try #require(ticks.count == 61)
        #expect(ticks[0].0.pointValue == ticks[60].0.pointValue)
        #expect(ticks[0].0.pointValue.y > 85)
        #expect(ticks[15].0.pointValue.x > 90)
        #expect(ticks[30].0.pointValue.y < 11)
        #expect(ticks[45].0.pointValue.x < 6)
        indicator.update(speaking)
        #expect(orbits().first?.beginTime == clock.beginTime)
        indicator.processing()
        #expect(orbits().isEmpty)
        #expect(panel.ignoresMouseEvents)
        indicator.hide()
        #expect(!panel.isVisible)
        #expect(animations(try #require(view.layer)).isEmpty)
    }

    @Test func noticeUsesNativeMaterialAndWrapsWithoutStealingFocus() throws {
        _ = NSApplication.shared
        let indicator = Indicator()
        defer { indicator.hide() }
        let previousKey = NSApp.keyWindow
        let panel = indicator.panel

        func check(_ message: String) throws -> CGFloat {
            indicator.show(message, symbol: "mic.slash.fill", color: .systemOrange)
            let root = try #require(panel.contentView)
            root.layoutSubtreeIfNeeded()
            let content: NSView
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                let glass = try #require(root as? NSGlassEffectView)
                #expect(glass.style == .regular)
                #expect(glass.tintColor == nil)
                content = try #require(glass.contentView)
                #expect(content.isMember(of: NSView.self))
            } else {
                content = try #require((root as? NSVisualEffectView)?.subviews.first)
            }
            #else
            content = try #require((root as? NSVisualEffectView)?.subviews.first)
            #endif
            let label = try #require(content.subviews.compactMap { $0 as? NSTextField }.first)
            #expect(label.stringValue == message)
            #expect(label.textColor == .labelColor)
            #expect(label.font?.pointSize == 14)
            #expect(label.lineBreakMode == .byWordWrapping)
            #expect(content.bounds.contains(label.frame))
            #expect(label.frame.height >= label.intrinsicContentSize.height)
            #expect(panel.frame.width <= 430)
            #expect(panel.isVisible && panel.ignoresMouseEvents && panel.hasShadow)
            #expect(!panel.isKeyWindow && NSApp.keyWindow === previousKey)
            return panel.frame.height
        }

        let short = try check("No speech detected")
        #expect(short == 44)
        let long = try check("The microphone could not be opened. Check your input device in System Settings and try recording again.")
        #expect(long > short)
        indicator.recording()
        #expect(!panel.hasShadow)
        #expect(panel.frame.size == NSSize(width: 218, height: 114))
    }

    @Test func insertionWarningClearsBeforeProcessing() throws {
        _ = NSApplication.shared
        let indicator = Indicator()
        defer { indicator.hide() }
        indicator.recording()
        let panel = indicator.panel
        let surface = try #require(panel.contentView)
        let size = panel.frame.size
        indicator.update(speaking, insertionStopped: true)
        indicator.update(speaking, insertionStopped: true)
        #expect(surface.subviews.count == 1)
        let warning = try #require(surface.subviews.first)
        #expect(surface.bounds.contains(warning.frame))
        #expect(panel.frame.height > size.height)
        indicator.update(speaking, insertionStopped: false)
        #expect(surface.subviews.isEmpty)
        #expect(panel.frame.size == size)
        indicator.update(speaking, insertionStopped: true)
        indicator.processing()
        #expect(surface.subviews.isEmpty)
        #expect(panel.frame.size == size)
    }

    @Test func expiredNoticeCannotHideANewerRecording() async throws {
        _ = NSApplication.shared
        let indicator = Indicator()
        defer { indicator.hide() }
        indicator.show("Test notice", symbol: "checkmark", duration: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(10))
        // Let sleep finish while the main actor is occupied. Replace the
        // notice before its queued continuation is allowed to run.
        func blockMainActor() { Thread.sleep(forTimeInterval: 0.09) }
        blockMainActor()
        indicator.recording()
        try await Task.sleep(for: .milliseconds(60))
        #expect(indicator.phase == .listening)
        #expect(indicator.panel.isVisible)
    }

    @Test func reactivationSupersedesDismissalAndLateNotices() async throws {
        _ = NSApplication.shared
        let indicator = Indicator()
        defer { indicator.hide() }
        indicator.recording()
        indicator.cancel()
        indicator.recording()
        indicator.processing()
        indicator.success(sound: false, copied: true)
        indicator.recording()
        try await Task.sleep(for: .milliseconds(750))
        #expect(indicator.panel.isVisible)
        #expect(indicator.phase == .listening)
        indicator.cancel()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!indicator.panel.isVisible)
        #expect(indicator.phase == .hidden)
    }
}

@MainActor @Test func processingStartsWithTheCurrentGradientInsteadOfJumpingIntoItsCycle() throws {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment())
    let release = CACurrentMediaTime()
    droplet.process()
    let sequences = animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
    let flow = try #require(sequences.first { $0.keyPath == "locations" })
    #expect(flow.beginTime >= release)
    let heart = try #require(sequences.first { $0.keyPath == "opacity" && $0.duration == flow.duration })
    #expect(heart.beginTime == flow.beginTime)
    #expect(heart.values?.first as? Double == 0)
    droplet.stop()
}

@MainActor @Test func sunHasAnIncandescentCoreAndVisibleCoronaEvenAtNight() throws {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(hour: 2, dark: true), seed: 8)
    defer { droplet.stop() }
    let width = Int(droplet.root.bounds.width)
    let context = try #require(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
        bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    droplet.root.render(in: context)
    let rgba = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    let center = 4 * (width / 2 * width + width / 2)
    #expect(rgba[center] > 210)
    #expect(rgba[center + 1] > 140)
    #expect(Int(rgba[center + 1]) - Int(rgba[center + 2]) > 45)
    #expect(rgba[center + 4 * 25 + 3] > 30)
    #expect(rgba[3] == 0)
}

@MainActor @Test func haloRemainsVisibleBeyondTheFlamesAndFadesBeforeThePanelEdge() throws {
    let sun = DropletRenderer()
    sun.activate(in: DropletEnvironment(hour: 16), seed: 1.04)
    defer { sun.stop() }
    let body = try #require(sun.root.sublayers?.first)
    let halo = try #require(body.sublayers?.first as? CAGradientLayer)
    let pulse = try #require(halo.animation(forKey: "transform.scale") as? CAKeyframeAnimation)
    let scales = try #require(pulse.values as? [Double])
    let minimum = try #require(scales.min())
    let maximum = try #require(scales.max())
    try #require(minimum > 0 && minimum < maximum)

    // Render the halo alone so a passing flame or the planet can't mask a weak glow.
    for scale in [1, 2] {
        let side = Int(halo.bounds.width) * scale
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: 4 * side, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        halo.render(in: context)
        let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        let x = side / 2 + Int(32 * Double(scale) / minimum)
        try #require(x < side)
        let alpha = pixels[4 * (side / 2 * side + x) + 3]
        #expect(alpha > 25)
        #expect(pixels[4 * (side / 2 * side + side - 1) + 3] < 5)
    }
    sun.update(SpeechLevels(rms: 1, low: 1, mid: 1, high: 1))
    let extent = body.convert(halo.frame, to: sun.root)
    _ = NSApplication.shared
    let panelSize = Indicator().panel.frame.size
    #expect(extent.height * maximum < panelSize.height)
    #expect(extent.width * maximum < panelSize.width)
    sun.refresh(DropletEnvironment(reduceTransparency: true))
    #expect(halo.isHidden)
    sun.refresh(DropletEnvironment(increaseContrast: true))
    #expect(halo.isHidden)
}

@MainActor @Test func eachActivationStartsWithDifferentFlameAndSurfaceMotion() throws {
    let droplet = DropletRenderer()
    func offset(_ seed: Double) throws -> Double {
        droplet.activate(in: DropletEnvironment(), seed: seed)
        let rotation = try #require(animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
            .first { $0.keyPath == "transform.rotation.z" })
        return CACurrentMediaTime() - rotation.beginTime
    }
    let first = try offset(1.0)
    droplet.stop()
    let second = try offset(4.0)
    #expect(abs(first - second) > 0.1)
    droplet.stop()
}

@MainActor @Test func lightBreathesFromTheCenterBeforeItReachesTheCorona() throws {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(), seed: 1)
    defer { droplet.stop() }
    let pulses = animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
        .filter { $0.keyPath == "transform.scale" && $0.repeatCount > 100 }
    let core = try #require(pulses.first { ($0.values as? [Double])?.min() ?? 1 < 0.7 })
    let glow = try #require(pulses.first { $0.beginTime > core.beginTime && $0.duration == core.duration })
    let coreValues = try #require(core.values as? [Double])
    #expect(coreValues.max()! > 1.15)
    #expect(coreValues.first == coreValues.last)
    #expect(glow.beginTime - core.beginTime < 0.5)
}

@MainActor @Test func currentsChangeColorOnSeparateClocksWithoutAnySpeech() throws {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(), seed: 39)
    defer { droplet.stop() }
    let currents = animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
        .filter { $0.keyPath == "fillColor" && $0.repeatCount > 100 }
    #expect(Set(currents.map(\.duration)).count >= 2)
    for current in currents {
        let stops = try #require(current.values as? [CGColor])
        #expect(stops.first == stops.last)
        #expect(stops.contains { $0 != stops.first })
    }
}

@MainActor @Test func backgroundNoiseDoesNotKeepRequesting120Hz() {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(maximumFPS: 120))
    defer { droplet.stop() }
    droplet.update(SpeechLevels(rms: 0.003, low: 0.002, mid: 0.002, high: 0.001))
    #expect(droplet.phase == .listening)
    let audioAnimations = animations(droplet.root).compactMap { $0 as? CABasicAnimation }
        .filter { $0.keyPath == "transform" || $0.keyPath == "position.y" }
    #expect(audioAnimations.isEmpty)
    droplet.update(speaking)
    droplet.update(SpeechLevels(rms: 0.003, low: 0.002, mid: 0.002, high: 0.001))
    #expect(droplet.phase == .listening)
}

@MainActor @Test func reducedMotionCanShowSpeechWithoutMovingOrRelyingOnTheHalo() {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(reduceMotion: true, reduceTransparency: true))
    defer { droplet.stop() }
    droplet.update(speaking)
    func visibleChildAnimations(_ layer: CALayer) -> [CAPropertyAnimation] {
        var result = [CAPropertyAnimation]()
        for child in layer.sublayers ?? [] where !child.isHidden {
            for key in child.animationKeys() ?? [] {
                if let animation = child.animation(forKey: key) as? CAPropertyAnimation { result.append(animation) }
            }
            result += visibleChildAnimations(child)
        }
        return result
    }
    let changes = visibleChildAnimations(droplet.root)
    #expect(changes.contains { $0.keyPath == "opacity" })
    #expect(!changes.contains { $0.keyPath?.hasPrefix("transform") == true || $0.keyPath == "position.y" })
}

@MainActor @Test func orbitShowsOceanLandAndWhiteCloudsAtRetinaScale() throws {
    let clock = OrbitClock()
    clock.setScale(2)
    clock.start(in: DropletEnvironment(reduceMotion: true))
    let width = Int(clock.planet.bounds.width * 2)
    let height = Int(clock.planet.bounds.height * 2)
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.scaleBy(x: 2, y: 2)
    clock.planet.render(in: context)
    let rgba = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    var blue = 0, green = 0, white = 0
    for i in stride(from: 0, to: width * height * 4, by: 4) where rgba[i + 3] > 170 {
        let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
        if b > g + 40 && b > r + 40 { blue += 1 }
        if g > b + 35 && g > r + 15 { green += 1 }
        if min(r, g, b) > 200 { white += 1 }
    }
    #expect(blue > 70)
    #expect(green > 40)
    #expect(white > 8)
}

@MainActor @Test func lateReadyCannotRestartADiscardedCapture() {
    let droplet = DropletRenderer()
    droplet.activate(in: DropletEnvironment(), preparing: true)
    #expect(droplet.phase == .starting)
    #expect(!animations(droplet.root).contains { $0.duration == 60 })
    droplet.update(speaking)
    #expect(droplet.phase == .starting)
    droplet.finish(success: false)
    droplet.ready()
    #expect(droplet.phase == .cancelled)
    droplet.activate(in: DropletEnvironment(), preparing: true)
    droplet.ready()
    #expect(droplet.phase == .listening)
    #expect(animations(droplet.root).contains { $0.duration == 60 })
    droplet.stop()
}

@MainActor @Test func rocketLaunchesFromTheSurfaceAndSettlesIntoATiltedOrbit() throws {
    let rocket = Rocket()
    let origin = CACurrentMediaTime()
    rocket.start(in: DropletEnvironment(), at: origin)
    defer { rocket.stop() }

    let appear = try #require(rocket.layer.animation(forKey: "appear") as? CAKeyframeAnimation)
    let ascent = try #require(rocket.layer.animation(forKey: "ascent") as? CAKeyframeAnimation)
    let orbit = try #require(rocket.layer.animation(forKey: "orbit") as? CAKeyframeAnimation)
    let pitch = try #require(rocket.ship.animation(forKey: "pitch") as? CAKeyframeAnimation)
    let spin = try #require(rocket.ship.animation(forKey: "spin") as? CAKeyframeAnimation)

    #expect(ascent.keyPath == "position" && orbit.keyPath == "position")
    #expect(appear.keyPath == "opacity")
    #expect(pitch.keyPath == "transform.rotation.z" && spin.keyPath == "transform.rotation.z")
    #expect(appear.beginTime == origin + RocketGeometry.launchDelay)
    #expect(appear.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    #expect(appear.values as? [Double] == [0, 1])
    #expect(rocket.layer.opacity == 1)
    #expect(ascent.beginTime == origin + RocketGeometry.launchDelay)
    #expect(pitch.beginTime == ascent.beginTime)
    #expect(ascent.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    #expect(pitch.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    #expect(abs(orbit.beginTime - ascent.beginTime - RocketGeometry.launchDuration) < 0.0001)
    #expect(spin.beginTime == orbit.beginTime)
    #expect(ascent.duration == RocketGeometry.launchDuration)
    #expect(orbit.duration == RocketGeometry.orbitDuration)
    #expect(orbit.repeatCount == .infinity && spin.repeatCount == .infinity)
    #expect(orbit.preferredFrameRateRange.preferred == 60)

    let center = RocketGeometry.center
    let launch = try #require(ascent.values as? [NSValue]).map(\.pointValue)
    let track = try #require(orbit.values as? [NSValue]).map(\.pointValue)
    let start = launch[0], entry = try #require(launch.last)
    let startDistance = hypot(start.x - center.x, start.y - center.y)
    #expect(abs(startDistance - RocketGeometry.launchRadius) < 0.001)
    #expect(startDistance > Earth.radius && startDistance < Earth.radius + 3)
    #expect(hypot(entry.x - center.x, entry.y - center.y) > startDistance + 2)
    #expect(hypot(entry.x - track[0].x, entry.y - track[0].y) < 0.001)
    #expect(track.first == track.last)
    try #require(track.count == RocketGeometry.orbitSamples + 1)

    let tilt = RocketGeometry.tilt
    let a = RocketGeometry.semiMajor, b = RocketGeometry.semiMinor
    for point in track {
        let x = point.x - center.x, y = point.y - center.y
        let u = x * cos(tilt) + y * sin(tilt)
        let v = -x * sin(tilt) + y * cos(tilt)
        #expect(abs(u * u / (a * a) + v * v / (b * b) - 1) < 0.0001)
        #expect(hypot(x, y) > Earth.radius + 1.5)
    }

    let pitchAngles = try #require(pitch.values as? [Double])
    let orbitAngles = try #require(spin.values as? [Double])
    #expect(abs(pitchAngles[0] - RocketGeometry.launchAngle) < 0.001)
    #expect(abs(try #require(pitchAngles.last) - orbitAngles[0]) < 0.001)
    #expect(abs(try #require(orbitAngles.last) - (orbitAngles[0] - 2 * .pi)) < 0.001)

    let burn = try #require(rocket.flame.animation(forKey: "burn") as? CAKeyframeAnimation)
    #expect(burn.keyPath == "opacity" && burn.beginTime == ascent.beginTime)
    #expect(burn.duration > RocketGeometry.launchDuration)
    let glow = try #require(burn.values as? [Double])
    #expect(try #require(glow.first) < 0.3)
    #expect(try #require(glow.max()) <= 1 && (try #require(glow.max())) > 0.8)
    #expect(try #require(glow.last).isZero)
}

@MainActor @Test func rocketOrbitFitsInsideTheRecordingPanel() throws {
    // The Earth's orbit can carry its centre 43.81 points above the panel
    // middle, leaving 13.19 points before the top edge. The rocket's whole
    // orbit and the ship's widest footprint must stay inside that band.
    let points = RocketGeometry.orbitFrames().positions
    let extentY = try #require(points.map { abs($0.y) }.max()) + 1.6
    let extentX = try #require(points.map { abs($0.x) }.max()) + 2.8
    #expect(extentY < 12)
    #expect(extentX < 16)
}

@MainActor @Test func rocketHonoursMotionPreferencesAndStopsCleanly() {
    let rocket = Rocket()
    rocket.start(in: DropletEnvironment(reduceMotion: true))
    #expect(animations(rocket.layer).compactMap { $0 as? CAPropertyAnimation }
        .allSatisfy { $0.keyPath == "opacity" })
    #expect(rocket.layer.animation(forKey: "appear") != nil)
    #expect(!rocket.layer.isHidden)
    #expect(rocket.layer.position != RocketGeometry.center)
    #expect(rocket.ship.transform.m12 != 0)

    rocket.refresh(DropletEnvironment())
    let orbit = rocket.layer.animation(forKey: "orbit") as? CAKeyframeAnimation
    #expect(orbit != nil)
    #expect(rocket.ship.animation(forKey: "spin") != nil)

    let epoch = orbit?.beginTime
    var lowPower = DropletEnvironment(lowPower: true)
    lowPower.maximumFPS = 120
    rocket.refresh(lowPower)
    let refreshed = rocket.layer.animation(forKey: "orbit") as? CAKeyframeAnimation
    #expect(refreshed?.beginTime == epoch)
    #expect(refreshed?.preferredFrameRateRange.preferred == 60)

    rocket.refresh(DropletEnvironment(reduceMotion: true))
    #expect(animations(rocket.layer).compactMap { $0 as? CAPropertyAnimation }
        .allSatisfy { $0.keyPath == "opacity" })
    #expect(rocket.ship.transform.m12 != 0)

    rocket.stop()
    #expect(!rocket.active && rocket.layer.isHidden)
    #expect(animations(rocket.layer).isEmpty)
}

@MainActor @Test func recordingRocketLaunchesOnlyWhenEarthAppearsAndStopsWithIt() throws {
    let droplet = DropletRenderer()
    func rocketTracks() -> [CAKeyframeAnimation] {
        animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
            .filter {
                $0.keyPath == "position"
                    && ($0.duration == RocketGeometry.launchDuration || $0.duration == RocketGeometry.orbitDuration)
            }
    }
    var environment = DropletEnvironment(maximumFPS: 120)
    droplet.activate(in: environment, preparing: true)
    #expect(rocketTracks().isEmpty)
    droplet.ready()
    let launch = try #require(rocketTracks().first { $0.duration == RocketGeometry.launchDuration })
    let orbit = try #require(rocketTracks().first { $0.duration == RocketGeometry.orbitDuration })
    let epoch = launch.beginTime
    #expect(abs(orbit.beginTime - epoch - RocketGeometry.launchDuration) < 0.0001)
    #expect(orbit.repeatCount == .infinity)

    environment.lowPower = true
    droplet.refresh(environment)
    #expect(rocketTracks().contains { $0.duration == RocketGeometry.orbitDuration && $0.beginTime == orbit.beginTime })
    environment.reduceMotion = true
    droplet.refresh(environment)
    #expect(rocketTracks().isEmpty)
    #expect(!animations(droplet.root).contains { $0.repeatCount > 100 })
    environment.reduceMotion = false
    droplet.refresh(environment)
    #expect(rocketTracks().contains { $0.duration == RocketGeometry.orbitDuration && $0.beginTime == orbit.beginTime })
    droplet.process()
    #expect(rocketTracks().isEmpty)
    droplet.stop()
}

@MainActor @Test func recordingFollowsTheSunDustEarthAndRocketTimeline() throws {
    #expect(RecordingTimeline.formationStart == 60)
    #expect(RecordingTimeline.formationEnd == 160)
    #expect(RecordingTimeline.orbitStart == 160)
    #expect(RecordingTimeline.liftOff == 180)
    #expect(RocketGeometry.launchDelay == RecordingTimeline.liftOff)

    let clock = OrbitClock()
    let before = CACurrentMediaTime()
    clock.start(in: DropletEnvironment())
    defer { clock.stop() }

    // Earth waits out the first minute behind a backwards-filled fade.
    let appear = try #require(clock.planet.animation(forKey: "formation.opacity") as? CAKeyframeAnimation)
    #expect(appear.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    #expect(abs(appear.beginTime - before - RecordingTimeline.formationStart) < 0.2)
    #expect(abs(appear.duration - (RecordingTimeline.formationEnd - RecordingTimeline.formationStart)) < 0.001)
    let opacity = try #require(appear.values as? [Double])
    #expect(opacity.first == 0 && opacity.last == 1)
    let grow = try #require(clock.planet.animation(forKey: "formation.scale") as? CAKeyframeAnimation)
    #expect(grow.beginTime == appear.beginTime)
    #expect(grow.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)

    // Dust gathers around Earth's birth spot, swirls and contracts before vanishing.
    #expect(clock.dust.opacity == 0)
    let veil = try #require(clock.dust.animation(forKey: "formation.opacity") as? CAKeyframeAnimation)
    #expect(veil.beginTime == appear.beginTime)
    #expect(veil.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    let dustOpacity = try #require(veil.values as? [Double])
    #expect(dustOpacity.first == 0 && dustOpacity.last == 0 && (dustOpacity.max() ?? 0) > 0.8)
    let swirl = try #require(clock.dust.animation(forKey: "formation.rotation") as? CAKeyframeAnimation)
    #expect(swirl.beginTime == appear.beginTime)
    let gather = try #require(clock.dust.animation(forKey: "formation.scale") as? CAKeyframeAnimation)
    let gathering = try #require(gather.values as? [Double])
    #expect(try #require(gathering.first) > (try #require(gathering.last)))

    // The orbit and its turns begin only once Earth has formed.
    let track = try #require(clock.planet.animation(forKey: "position") as? CAKeyframeAnimation)
    #expect(abs(track.beginTime - before - RecordingTimeline.orbitStart) < 0.2)
    let turns = animations(clock.planet).compactMap { $0 as? CAKeyframeAnimation }
        .filter { $0.keyPath == "path" }
    #expect(!turns.isEmpty && turns.allSatisfy { $0.beginTime == track.beginTime })
}

@MainActor @Test func reducedMotionEarthWaitsThenFadesWithoutDustOrGrowth() throws {
    let clock = OrbitClock()
    let before = CACurrentMediaTime()
    clock.start(in: DropletEnvironment(reduceMotion: true))
    defer { clock.stop() }
    let appear = try #require(clock.planet.animation(forKey: "formation.opacity") as? CAKeyframeAnimation)
    #expect(appear.fillMode.rawValue == CAMediaTimingFillMode.backwards.rawValue)
    #expect(abs(appear.beginTime - before - RecordingTimeline.formationStart) < 0.2)
    #expect(clock.planet.animation(forKey: "formation.scale") == nil)
    #expect(clock.planet.animation(forKey: "position") == nil)
    #expect(animations(clock.dust).isEmpty)
    #expect(clock.dust.opacity == 0)
}

@MainActor @Test func eachEarthTickAcceleratesAndDeceleratesAtRest() throws {
    let clock = OrbitClock()
    clock.start(in: DropletEnvironment())
    defer { clock.stop() }
    let track = try #require(clock.planet.animation(forKey: "position") as? CAKeyframeAnimation)
    let curves = try #require(track.timingFunctions)
    let times = try #require(track.keyTimes)
    try #require(curves.count == 120 && times.count == 121)
    for second in 0..<60 {
        let moving = second * 2 + 1
        let tickDuration = (times[moving + 1].doubleValue - times[moving].doubleValue) * track.duration
        #expect(tickDuration > 0.4 && tickDuration < 1)
        var first: [Float] = [0, 0], last: [Float] = [0, 0]
        curves[moving].getControlPoint(at: 1, values: &first)
        curves[moving].getControlPoint(at: 2, values: &last)
        #expect(first[0] > 0 && first[1] == 0)
        #expect(last[0] < 1 && last[1] == 1)
    }
}

@MainActor @Test func seededOrbitsVaryInShapeAndInclinationButPreserveClockTime() throws {
    let droplet = DropletRenderer()
    defer { droplet.stop() }
    func ticks(seed: Double) throws -> [CGPoint] {
        droplet.activate(in: DropletEnvironment(), seed: seed)
        let track = try #require(animations(droplet.root).compactMap { $0 as? CAKeyframeAnimation }
            .first { $0.duration == 60 && $0.keyPath == "position" })
        let points = try #require(track.values as? [NSValue])
        return stride(from: 0, to: points.count, by: 2).map { points[$0].pointValue }
    }
    let first = try ticks(seed: 2)
    let second = try ticks(seed: 5)
    #expect(first != second)
    #expect(first == (try ticks(seed: 2)))
    #expect(abs(first[7].x - first[23].x) > 0.1)
    for orbit in [first, second] {
        try #require(orbit.count == 61)
        #expect(orbit.first == orbit.last)
        for (tick, point) in orbit.enumerated() {
            let x = point.x - DropletGeometry.center.x
            let y = point.y - DropletGeometry.center.y
            let angle = Double(tick) * .pi / 30
            #expect(abs(atan2(sin(atan2(x, y) - angle), cos(atan2(x, y) - angle))) < 0.0001)
            #expect(hypot(x, y) > 37 && abs(y) < 46)
        }
    }
}

@MainActor @Test func earthTurnsThroughOceanAndLandWithBackHemisphereHidden() throws {
    let clock = OrbitClock()
    clock.start(in: DropletEnvironment())
    defer { clock.stop() }
    let spins = animations(clock.planet).compactMap { $0 as? CAKeyframeAnimation }.filter { $0.keyPath == "path" }
    try #require(spins.count >= 2)
    let land = try #require(spins.first?.values as? [CGPath])
    let center = CGPoint(x: 7.25, y: 7.25)
    #expect(land[0].contains(center)) // Amazon basin at the central meridian.
    #expect(!land[(land.count - 1) / 4].contains(center)) // Central Pacific.
    #expect(land[(land.count - 1) * 5 / 6].contains(center) == false) // Gulf of Guinea.
    func commands(_ frame: CGPath) -> [CGPathElementType] {
        var result = [CGPathElementType]()
        frame.applyWithBlock { result.append($0.pointee.type) }
        return result
    }
    for spin in spins {
        let frames = try #require(spin.values as? [CGPath])
        let first = try #require(frames.first), last = try #require(frames.last)
        #expect(frames.allSatisfy { commands($0) == commands(first) })
        for y in 1...14 {
            for x in 1...14 {
                let p = CGPoint(x: x, y: y)
                #expect(first.contains(p) == last.contains(p))
            }
        }
    }
}

@MainActor @Test func lowPowerPreservesDirectionalSunlightButDropsCloudMotion() throws {
    let clock = OrbitClock()
    clock.start(in: DropletEnvironment(lowPower: true))
    defer { clock.stop() }
    let sequences = animations(clock.planet).compactMap { $0 as? CAKeyframeAnimation }
    let light = try #require(sequences.first { $0.keyPath == "transform.rotation.z" })
    let orbit = try #require(sequences.first { $0.keyPath == "position" })
    #expect(light.beginTime == orbit.beginTime)
    #expect(light.keyTimes == orbit.keyTimes)
    #expect(sequences.filter { $0.keyPath == "path" }.count == 1)
    let angles = try #require(light.values as? [Double])
    #expect(abs(angles[30] + .pi / 2) < 0.0001)
    #expect(abs(angles[60] + .pi) < 0.0001)
}

@MainActor @Test func projectedEdgesKeepStableTopologyWhenConvertedToDisplayPrecision() {
    // Core Animation simplifies zero-length edges when it converts the
    // model to its interpolation format. One lost edge can join two regions.
    func hasCollapsedEdge(_ path: CGPath) -> Bool {
        var previous = SIMD2<Float>.zero, first = SIMD2<Float>.zero
        var collapsed = false
        path.applyWithBlock { item in
            let element = item.pointee
            if element.type == .closeSubpath {
                if previous == first { collapsed = true }
                return
            }
            let point = SIMD2(Float(element.points[0].x), Float(element.points[0].y))
            if element.type == .moveToPoint { first = point }
            if element.type == .addLineToPoint && point == previous { collapsed = true }
            previous = point
        }
        return collapsed
    }
    for cycle in [Earth.continents, Earth.clouds, DropletGeometry.waves, DropletGeometry.activeRegions] {
        let count = cycle.filter(hasCollapsedEdge).count
        #expect(count == 0)
    }
}

@MainActor @Test func solarDiskStaysRoundAndTexturedWhenSpeakingAndProcessing() throws {
    let sun = DropletRenderer()
    sun.activate(in: DropletEnvironment(hour: 1, dark: true), seed: 1.8)
    defer { sun.stop() }
    let body = try #require(sun.root.sublayers?.first)
    let disk = try #require(body.sublayers?.first { $0.mask is CAShapeLayer })
    let silhouette = try #require((disk.mask as? CAShapeLayer)?.path)
    let radius = silhouette.boundingBoxOfPath
    #expect(abs(radius.width - radius.height) < 1)
    sun.update(speaking)
    let size = disk.convert(radius, to: sun.root)
    #expect(abs(size.width - size.height) / size.height < 0.12)
    sun.process()
    let context = try #require(CGContext(data: nil, width: 192, height: 192, bitsPerComponent: 8,
        bytesPerRow: 4 * 192, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.scaleBy(x: 2, y: 2)
    sun.root.render(in: context)
    let rgba = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    var warm = 0, white = 0, contrast = 0, count = 0
    for y in 67..<126 {
        for x in 67..<126 where hypot(Double(x - 96), Double(y - 96)) < 29 {
            let i = (y * 192 + x) * 4
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            if r > 165 && r >= g && g > b + 32 { warm += 1 }
            if min(r, g, b) > 222 { white += 1 }
            if abs(g - Int(rgba[i + 5])) > 18 { contrast += 1 }
            count += 1
        }
    }
    #expect(warm > count * 9 / 10)
    #expect(white < count / 50)
    #expect(contrast > count / 6)
}

@MainActor @Test func movingGranulesChangeTilesOnlyBehindTheVisibleSample() throws {
    let surface = Photosphere()
    #expect(surface.layer.contents == nil)
    surface.animate(from: 4, in: DropletEnvironment())
    let overlay = try #require(surface.layer.sublayers?.first)
    let even = try #require(surface.layer.animation(forKey: "contentsRect") as? CAKeyframeAnimation)
    let odd = try #require(overlay.animation(forKey: "contentsRect") as? CAKeyframeAnimation)
    let fade = try #require(overlay.animation(forKey: "opacity") as? CAKeyframeAnimation)
    let alpha = try #require(fade.values as? [Double])
    let bottom = try #require(even.values as? [NSValue])
    let top = try #require(odd.values as? [NSValue])
    #expect(even.beginTime == odd.beginTime && even.beginTime == fade.beginTime)
    #expect(even.keyTimes == odd.keyTimes && even.keyTimes == fade.keyTimes)
    #expect(even.calculationMode == .discrete && odd.calculationMode == .discrete)
    #expect(fade.calculationMode == .linear)
    #expect(bottom.first == bottom.last && top.first == top.last && alpha.first == alpha.last)
    try #require(alpha.count > 2 && alpha.count == bottom.count && alpha.count == top.count)
    for i in 1..<alpha.count {
        if top[i] != top[i - 1] { #expect(alpha[i] == 0) }
        if bottom[i] != bottom[i - 1] { #expect(alpha[i] == 1) }
    }
    surface.animate(from: 8, in: DropletEnvironment(lowPower: true))
    #expect(animations(surface.layer).isEmpty)
}
