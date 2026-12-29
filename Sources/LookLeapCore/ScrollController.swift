import Foundation

/// Scroll mode: once it is on, looking lower than at the start scrolls down,
/// looking higher scrolls up, and the further the look is from where it
/// started the faster the page moves.
///
/// The start is the reference because that is where the user was reading
/// when they asked to scroll. Around it lies a zone in which nothing moves,
/// so that reading on, with the small movements that takes, holds the page
/// still.
struct ScrollController: Sendable {
    /// Nothing scrolls while the look is within this share of the display's
    /// height of where it was at the start.
    static let deadZone = 0.10
    /// The speed is highest once the look is this far beyond that zone.
    static let fullSpeedAfter = 0.35
    /// How far the zone reaches on a display where the camera tells high from
    /// low less well: this many units of the camera's noise, but never more
    /// than `widestDeadZone`. Otherwise the wobble alone would move the page.
    static let deadZoneNoiseUnits = 1.0
    static let widestDeadZone = 0.25
    /// Lines per second at the highest speed. A page of text is some fifty
    /// lines, so this is a page in under two seconds.
    static let fastest = 30.0
    /// Scroll mode ends when the user has not been seen looking at the
    /// display for this long: the face is lost, or turned away.
    static let lostAfter: TimeInterval = 1.0
    /// During a shorter gap (a blink, a lost frame) the page keeps the speed
    /// it had; after that it waits.
    static let coastFor: TimeInterval = 0.25
    /// One step never scrolls for more than this much time, so that a frame
    /// that arrives late cannot throw the page.
    static let longestStep: TimeInterval = 0.1
    /// Scroll mode starts only when mouse and keyboard have been still this
    /// long: it is for reading with the hands off, and a touch ends it anyway.
    static let handsOffFor: TimeInterval = 0.5
    /// For this long after the start nothing scrolls and "where the eyes were
    /// at the start" is still being taken: the eyes have only just opened
    /// after the second blink, and a firm blink often comes with a small nod.
    static let settleTime: TimeInterval = 0.3

    private var session: (screenID: String, startHeight: Double, startedAt: TimeInterval)?
    private var lastSeen: TimeInterval = 0
    private var previousStep: TimeInterval = 0
    private var speed = 0.0
    private var zone = ScrollController.deadZone

    var isScrolling: Bool { session != nil }
    var screenID: String? { session?.screenID }
    var startedAt: TimeInterval? { session?.startedAt }

    /// `noiseUnits` is how many units of noise lie between the top and the
    /// bottom of the display.
    mutating func start(on screenID: String, height: Double, noiseUnits: Double, now: TimeInterval) {
        let needed = noiseUnits > 0 ? ScrollController.deadZoneNoiseUnits / noiseUnits : ScrollController.widestDeadZone
        zone = min(max(ScrollController.deadZone, needed), ScrollController.widestDeadZone)
        session = (screenID, height, now)
        lastSeen = now
        previousStep = now
        speed = 0
    }

    mutating func stop() {
        session = nil
        speed = 0
    }

    /// Lines per second for a look `offset` display-heights below (positive)
    /// or above (negative) the start. Slow just outside the dead zone, where
    /// the user is still reading, and rising steeply further out.
    static func linesPerSecond(offset: Double, deadZone: Double = ScrollController.deadZone) -> Double {
        let beyond = abs(offset) - deadZone
        guard beyond > 0 else { return 0 }
        let part = min(beyond / fullSpeedAfter, 1)
        let size = fastest * part * part
        return offset < 0 ? -size : size
    }

    /// One step of scroll mode. `reading` is this step's estimate of the
    /// look. Returns the lines to scroll now; positive moves the page down.
    /// Ends the mode itself when the user has not been seen for too long.
    mutating func step(reading: GazeReading?, now: TimeInterval) -> Double {
        guard let current = session else { return 0 }
        let elapsed = min(max(now - previousStep, 0), ScrollController.longestStep)
        previousStep = now
        if let seen = reading, seen.fresh, seen.estimate.screenID == current.screenID {
            lastSeen = now
            if now - current.startedAt < ScrollController.settleTime {
                session?.startHeight = seen.height
                speed = 0
            } else {
                speed = ScrollController.linesPerSecond(
                    offset: seen.height - current.startHeight, deadZone: zone
                )
            }
        } else if now - lastSeen >= ScrollController.lostAfter {
            stop()
            return 0
        } else if now - lastSeen > ScrollController.coastFor {
            speed = 0
        }
        return speed * elapsed
    }
}
