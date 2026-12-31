import Foundation

/// Story told by the recording indicator, in seconds since recording became
/// ready. The first minute shows only the sun. Earth then gathers from the
/// surrounding sun dust through the third minute, and from the fourth minute
/// the rocket launches from Earth and starts to orbit it.
@MainActor enum RecordingTimeline {
    static let formationStart = 60.0
    static let formationEnd = 160.0
    static let orbitStart = formationEnd
    static let liftOff = 180.0
}
