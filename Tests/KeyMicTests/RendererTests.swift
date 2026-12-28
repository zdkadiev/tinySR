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

@MainActor @Test func panelNeverTakesFocusAndOnlyRevealsControlsWhileRecording() throws {
    _ = NSApplication.shared
    let indicator = Indicator()
    defer { indicator.hide() }
    let previousKey = NSApp.keyWindow
    indicator.recording()
    let panel = indicator.panel
    #expect(panel.isVisible)
    #expect(!panel.canBecomeKey && !panel.canBecomeMain)
    #expect(!panel.isKeyWindow && NSApp.keyWindow === previousKey)
    let view = try #require(panel.contentView)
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
    var cancellations = 0
    indicator.onCancel = { cancellations += 1 }
    cancel.performClick(nil)
    #expect(cancellations == 1)
    indicator.processing()
    view.mouseEntered(with: event)
    #expect(cancel.isHiddenOrHasHiddenAncestor && panel.ignoresMouseEvents)
    cancel.performClick(nil)
    #expect(cancellations == 1)
    indicator.hide()
    #expect(!panel.isVisible)
    #expect(animations(try #require(view.layer)).isEmpty)
}

@MainActor @Test func reactivationSupersedesDismissalAndLateNotices() async throws {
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
