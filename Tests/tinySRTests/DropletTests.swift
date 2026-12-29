import AppKit
import QuartzCore
import Testing
@testable import tinySR

private func rgb(_ color: CGColor) -> [CGFloat] {
    Array(color.components!.prefix(3))
}

@Test func oklchConversionPreservesTheSRGBPrimaries() {
    let primaries = [
        OKLCH(0.627955, 0.257683, 29.234),
        OKLCH(0.866440, 0.294827, 142.495),
        OKLCH(0.452014, 0.313214, 264.052)
    ]
    for (index, primary) in primaries.enumerated() {
        for (channel, value) in rgb(primary.color).enumerated() {
            #expect(abs(value - (channel == index ? 1 : 0)) < 0.005)
        }
    }
}

@Test func palettesVaryWithoutJumpsAtDayBoundariesOrMidnight() {
    var environment = DropletEnvironment()
    func sample(_ hour: Double, seed: Double = 4, time: Double = 0) -> [CGFloat] {
        environment.hour = hour
        return DropletPalette.colors(in: environment, seed: seed, time: time).flatMap(rgb)
    }
    // Straddle each minute boundary by one second. A whole minute can
    // traverse several sRGB code values, especially close to black.
    for seed in [1.0, 4, 6, 113] {
        var maximumStep = 0.0
        for minute in 1...1440 {
            let hour = Double(minute) / 60
            let previous = sample(hour - 1 / 3600, seed: seed)
            let current = sample(hour, seed: seed)
            let step = zip(previous, current).map { abs($0 - $1) }.max()!
            maximumStep = max(maximumStep, step)
            #expect(current.allSatisfy { (0...1).contains($0) })
        }
        #expect(maximumStep < 1 / 255.0)
    }
    let morning = sample(7)
    let noon = sample(12)
    #expect(morning[0] > morning[2])
    #expect(noon[2] > noon[0])
    #expect(Set([sample(2), morning, noon, sample(16), sample(20)]).count == 5)
    #expect(noon != sample(12, seed: 8))
    #expect(noon != sample(12, time: 4))
    environment.dark = true
    let dark = sample(12)
    #expect(noon != dark)
    environment.brightness = 0.1
    #expect(dark != sample(12))
}

@Test func responseSeparatesLoudnessFromTheThreeBandsAndRejectsBadLevels() {
    func reaction(_ rms: Float, low: Float = 0, mid: Float = 0, high: Float = 0) -> SpeechReaction {
        SpeechReaction(SpeechLevels(rms: rms, low: low, mid: mid, high: high))
    }
    let quiet = reaction(0)
    let voice = reaction(0.1)
    #expect(!quiet.isSpeaking(wasSpeaking: true))
    #expect(voice.isSpeaking(wasSpeaking: false))
    #expect(voice.width > quiet.width)
    #expect(reaction(0.1, low: 0.05).height != voice.height)
    #expect(reaction(0.1, mid: 0.05).wave != voice.wave)
    #expect(reaction(0.1, high: 0.05).shine != voice.shine)
    #expect(reaction(.nan, low: .infinity, mid: -1, high: .nan) == quiet)
    #expect(reaction(50).width == reaction(1).width)
}

@Test func refreshPreferenceHonorsTheDisplayAndDoesNotThrottleLowPower() {
    var environment = DropletEnvironment()
    for maximum in [30, 60, 75, 120, 144] {
        environment.maximumFPS = maximum
        for lowPower in [false, true] {
            environment.lowPower = lowPower
            let active = environment.frameRate(adaptive: true)
            #expect(active.maximum == min(120, Float(maximum)))
            #expect(active.minimum == min(60, Float(maximum)))
            #expect(active.preferred == active.maximum)
            #expect(environment.frameRate(adaptive: false).preferred == min(60, Float(maximum)))
        }
    }
}

@MainActor @Test func contoursCanInterpolateAndLoopWithoutClipping() throws {
    func commands(_ path: CGPath) -> [CGPathElementType] {
        var elements = [CGPathElementType]()
        path.applyWithBlock { elements.append($0.pointee.type) }
        return elements
    }
    for cycle in [DropletGeometry.contours, DropletGeometry.waves] {
        let start = try #require(cycle.first)
        #expect(start == cycle.last)
        #expect(cycle.contains { $0 != start })
        for frame in cycle {
            #expect(commands(frame) == commands(start))
        }
    }
    for contour in DropletGeometry.contours {
        #expect(DropletGeometry.bounds.contains(contour.boundingBoxOfPath))
        #expect(contour.contains(CGPoint(x: DropletGeometry.bounds.midX, y: DropletGeometry.bounds.midY)))
    }
}

@MainActor @Test func solarFlaresCurlOutsideTheDiskAndRetractWithoutLeavingTheCanvas() throws {
    let center = CGPoint(x: DropletGeometry.bounds.midX, y: DropletGeometry.bounds.midY)
    let disk = try #require(DropletGeometry.contours.first).boundingBoxOfPath
    #expect(abs(disk.width - disk.height) < disk.height * 0.15)
    for cycle in [DropletGeometry.flames, DropletGeometry.prominences] {
        let start = try #require(cycle.first)
        #expect(start == cycle.last)
        #expect(cycle.contains { $0 != start })
        var topology = [CGPathElementType]()
        for frame in cycle {
            var commands = [CGPathElementType]()
            frame.applyWithBlock { commands.append($0.pointee.type) }
            if topology.isEmpty { topology = commands }
            #expect(commands == topology)
            #expect(commands.contains(.addCurveToPoint))
            #expect(DropletGeometry.bounds.contains(frame.boundingBoxOfPath))
            #expect(frame.boundingBoxOfPath.width > disk.width + 5)
            #expect(frame.boundingBoxOfPath.height > disk.height + 5)
        }
    }
    #expect(DropletGeometry.contours.allSatisfy { $0.contains(center) })
}

@Test func voiceEnergizesTheCoronaIndependentlyOfOverallStretch() {
    let quiet = SpeechReaction(.silence)
    let low = SpeechReaction(SpeechLevels(rms: 0.1, low: 0.1, mid: 0, high: 0))
    let voiced = SpeechReaction(SpeechLevels(rms: 0.1, low: 0, mid: 0.1, high: 0.08))
    #expect(quiet.flareScale < voiced.flareScale)
    #expect(low.width == voiced.width)
    #expect(low.shine < voiced.shine)
    #expect(low.flareScale < voiced.flareScale)
}

@MainActor @Test func solarCurrentsFollowTheSphereAndRotatingRegionsDisappearAtTheLimb() throws {
    func vertices(_ path: CGPath) -> [CGPoint] {
        var points = [CGPoint]()
        path.applyWithBlock { item in
            let element = item.pointee
            if element.type == .moveToPoint || element.type == .addLineToPoint {
                points.append(element.points[0])
            }
        }
        return points
    }
    let center = DropletGeometry.center
    for sequence in [DropletGeometry.waves, DropletGeometry.activeRegions] {
        let start = try #require(sequence.first)
        #expect(start == sequence.last)
        let count = vertices(start).count
        #expect(count > 20)
        for frame in sequence {
            let points = vertices(frame)
            #expect(points.count == count)
            #expect(points.allSatisfy { hypot($0.x - center.x, $0.y - center.y) < 21.1 })
        }
    }
    // Shrink behind the star, keeping nonzero segments. Core Animation
    // discards zero-length lines before interpolating compound paths.
    let regions = DropletGeometry.activeRegions
    let front = vertices(regions[0])
    let back = vertices(regions[(regions.count - 1) / 2])
    try #require(front.count >= 2 && back.count >= 2)
    #expect(front[0] != front[1])
    let length = hypot(back[0].x - back[1].x, back[0].y - back[1].y)
    #expect(length > 0 && length < 0.1)
}

@MainActor @Test func solarProminencesFormTaperedLoopsWithoutOpenEnds() {
    for frame in DropletGeometry.prominences {
        var loops = 0, closed = 0
        frame.applyWithBlock { item in
            if item.pointee.type == .moveToPoint { loops += 1 }
            if item.pointee.type == .closeSubpath { closed += 1 }
        }
        #expect(loops > 0 && loops == closed)
    }
}
