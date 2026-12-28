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
    @Test func panelNeverTakesFocusAndOnlyRevealsControlsWhileRecording() throws {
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
        let controls = view.subviews.flatMap(\.subviews)
        let cancel = try #require(controls.compactMap { $0 as? NSButton }.first)
        let elapsed = try #require(controls.compactMap { $0 as? NSTextField }.first)
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        view.mouseExited(with: event)
        #expect(cancel.isHiddenOrHasHiddenAncestor && elapsed.isHiddenOrHasHiddenAncestor)
        indicator.update(speaking, seconds: 67)
        view.mouseEntered(with: event)
        #expect(!cancel.isHiddenOrHasHiddenAncestor && elapsed.stringValue == "1:07")
        // The badges must leave the luminous center unobstructed.
        let overlay = try #require(elapsed.superview?.layer)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.translateBy(x: -overlay.bounds.midX, y: -overlay.bounds.midY)
        overlay.render(in: pixel)
        #expect(pixel.data?.assumingMemoryBound(to: UInt8.self)[3] == 0)
        var cancellations = 0
        indicator.onCancel = { cancellations += 1 }
        #expect(cancel.sendAction(cancel.action, to: cancel.target))
        #expect(cancellations == 1)
        indicator.processing()
        view.mouseEntered(with: event)
        #expect(cancel.isHiddenOrHasHiddenAncestor && panel.ignoresMouseEvents)
        #expect(cancel.sendAction(cancel.action, to: cancel.target))
        #expect(cancellations == 1)
        indicator.hide()
        #expect(!panel.isVisible)
        #expect(animations(try #require(view.layer)).isEmpty)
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
