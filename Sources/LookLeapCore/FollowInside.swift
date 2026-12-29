import Foundation

/// Decides when the cursor should follow the look to another place on the
/// display it is already on.
///
/// The eyes never hold still, so a cursor tied to them would never hold still
/// either. This moves it in steps: the look has to come to rest somewhere
/// clearly different from where it was, with the hands off the mouse and the
/// keyboard, and then the cursor is moved there once. After that it stays put
/// until the look comes to rest somewhere else.
///
/// What is compared is the look with the look before, not the look with the
/// cursor. A camera's idea of where someone looks is off by a constant amount
/// whenever they sit a little differently, and that amount drops out of a
/// difference. It is also why a cursor that the hand has corrected is left
/// where the hand put it.
struct FollowInside: Sendable {
    /// The look must have moved at least this far, as a share of the display's width.
    static let minimumMove = 0.16
    /// …and the cursor must be at least this far from it; nearer is near enough.
    static let minimumDistance = 0.12
    /// The two places must also be this far apart in what the camera can tell
    /// apart, in units of noise.
    static let minimumNoiseUnits = 2.5
    /// Hands off the mouse and the keyboard for this long.
    static let handsOffFor: TimeInterval = 1.0
    /// The cursor is not moved again sooner than this.
    static let quiet: TimeInterval = 0.5

    /// Where the user looked when the cursor was last put somewhere, by this
    /// or by the hand. Nil when that is not known.
    private var before: (screenID: String, u: Double, v: Double)?
    private var lastMoved: TimeInterval = -Double.infinity

    mutating func reset() {
        before = nil
        lastMoved = -Double.infinity
    }

    /// The cursor was just moved by something else than the hand: a jump, or
    /// an appearance at the look. The look may still be settling, so the
    /// next resting look is compared with the cursor itself.
    mutating func cursorWasMoved(at now: TimeInterval) {
        before = nil
        lastMoved = now
    }

    /// The hand is moving the mouse: where the user looks now belongs to
    /// where the hand puts the cursor.
    mutating func noteHand(_ reading: GazeReading?) {
        guard let seen = reading, seen.fresh else { return }
        before = (seen.estimate.screenID, seen.estimate.u, seen.estimate.v)
    }

    /// The point the cursor should move to now, or nil.
    mutating func target(
        now: TimeInterval, environment: EngineContext, reading: GazeReading?, places: PlaceModel
    ) -> ScreenPoint? {
        let hand = environment.activity
        guard !hand.mouseButtonDown,
              min(hand.secondsSinceMouseMove, hand.secondsSinceKey) >= FollowInside.handsOffFor,
              now - lastMoved >= FollowInside.quiet,
              let seen = reading, seen.fresh, seen.estimate.steady,
              let screen = environment.layout.screen(containing: environment.cursor),
              screen.id == seen.estimate.screenID, screen.frame.width > 0,
              let place = places.model(for: screen.id)
        else { return nil }
        let look = seen.estimate
        guard look.point.distance(to: environment.cursor) >= FollowInside.minimumDistance * screen.frame.width
        else { return nil }

        let from: (u: Double, v: Double)
        if let known = before, known.screenID == screen.id {
            from = (known.u, known.v)
        } else {
            from = screen.frame.normalised(environment.cursor)
        }
        let du = look.u - from.u
        let dv = (look.v - from.v) * screen.frame.height / screen.frame.width
        guard (du * du + dv * dv).squareRoot() >= FollowInside.minimumMove,
              let apart = place.model.noiseUnits(between: (look.u, look.v), and: from, on: place.region),
              apart >= FollowInside.minimumNoiseUnits
        else { return nil }
        before = (screen.id, look.u, look.v)
        lastMoved = now
        return look.point
    }
}
