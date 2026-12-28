import AppKit
import QuartzCore
import Testing
@testable import KeyMic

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
    let heart = try #require(sequences.first { $0.keyPath == "opacity" })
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
    #expect(rgba[center] > 232)
    #expect(rgba[center + 1] > 200)
    #expect(rgba[center + 2] > 110)
    #expect(rgba[center + 4 * 25 + 3] > 30)
    #expect(rgba[3] == 0)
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
