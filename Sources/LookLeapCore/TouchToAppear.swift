import Foundation

/// Decides when the cursor should appear where the user is looking, inside
/// the display it is already on.
///
/// The idea is old (MAGIC pointing: Zhai, Morimoto and Ihde, CHI 1999) and
/// this is its cautious form. The eyes are always moving, so a cursor that
/// followed them would never hold still. The hand is different: when it
/// starts to move the mouse after a pause, the user wants the cursor, and by
/// then the eyes are almost always resting on the place it is wanted. So the
/// cursor is moved once, at that moment, and only when every sign points the
/// same way. Whenever one is missing nothing happens and the hand moves the
/// cursor as it always did.
///
/// A webcam's idea of where the user looks is coarse, and it is off by a
/// constant amount whenever the user sits a little differently than during
/// calibration. Two of the rules below are there for that reason: the look
/// must be far from the cursor not only on the display but also in what the
/// camera can tell apart, and it must have moved since the hand last put the
/// cursor down. Someone who has been looking at the cursor all along has not
/// moved their look, whatever the camera thinks that look is.
struct TouchToAppear: Sendable {
    /// The mouse must have been still for this long before the hand's first
    /// movement counts as "reaching for the mouse". A mouse that pauses for
    /// less is in the middle of being used.
    static let rest: TimeInterval = 0.6
    /// The look must be at least this far from the cursor, as a share of the
    /// display's width. Nearer than that the hand gets there faster by
    /// itself, and the estimate is not fine enough to help.
    static let minimumDistance = 0.25
    /// The look must also be this far from the cursor in units of the
    /// camera's own noise. On a display that the camera sees as small, a
    /// quarter of the width can be little more than the estimate's wobble.
    static let minimumNoiseUnits = 6.0
    /// The cursor is not moved again this soon after a jump or after it was
    /// last brought to the look.
    static let quiet: TimeInterval = 1.0
    /// When steps come further apart than this, nobody knows what the mouse
    /// did in between, so nothing is read into it.
    static let longestStepGap: TimeInterval = 1.0

    /// When the previous step was, and how long the mouse had then been still.
    private var previous: (time: TimeInterval, sinceMove: Double)?
    /// When the assistant or the engine last moved the cursor.
    private var lastMoved: TimeInterval = -Double.infinity
    /// True when the mouse moved between the previous step and this one.
    private var handMoving = false
    /// Where the user was looking while the hand last moved the cursor.
    /// Eyes go ahead of the hand, so this is where the cursor was put down.
    private var handLook: (screenID: String, u: Double, v: Double)?

    mutating func reset() {
        previous = nil
        lastMoved = -Double.infinity
        handMoving = false
        handLook = nil
    }

    /// Tell the decider that the cursor was just moved for the user (a jump
    /// to another display, or an appearance at the look).
    mutating func cursorWasMoved(at now: TimeInterval) {
        lastMoved = now
        // The cursor is no longer where the hand left it.
        handLook = nil
    }

    /// Watches the mouse. Call on every step, whether or not the switch is
    /// on, so that "had rested" is always known. True in the one step in
    /// which the mouse has begun to move after a rest.
    mutating func handHasJustReached(now: TimeInterval, activity: HandActivity) -> Bool {
        defer { previous = (now, activity.secondsSinceMouseMove) }
        handMoving = false
        guard let before = previous, now > before.time,
              now - before.time <= TouchToAppear.longestStepGap
        else { return false }
        handMoving = activity.secondsSinceMouseMove < now - before.time
        // Still at the previous step for long enough, and moved since then.
        return handMoving && before.sinceMove >= TouchToAppear.rest
    }

    /// The point at which the cursor should appear now, or nil. `reached` is
    /// what `handHasJustReached` said for this step. Call before `noteLook`.
    func target(
        reached: Bool, now: TimeInterval, environment: EngineContext, reading: GazeReading?,
        model: GazeModel, jumped: Bool
    ) -> ScreenPoint? {
        guard reached, !jumped, !environment.activity.mouseButtonDown,
              now - lastMoved >= TouchToAppear.quiet,
              let seen = reading, seen.fresh, seen.estimate.steady,
              // Only inside the display the cursor is on. Moving it to
              // another display is the engine's decision, with its own rules.
              let screen = environment.layout.screen(containing: environment.cursor),
              screen.id == seen.estimate.screenID, screen.frame.width > 0,
              seen.estimate.point.distance(to: environment.cursor)
                  >= TouchToAppear.minimumDistance * screen.frame.width,
              let region = model.regions.first(where: { $0.screenID == screen.id })
        else { return nil }
        let look = seen.estimate

        // Far enough for the camera to tell the two places apart.
        let cursorPlace = screen.frame.normalised(environment.cursor)
        guard let apart = model.noiseUnits(between: (look.u, look.v), and: cursorPlace, on: region),
              apart >= TouchToAppear.minimumNoiseUnits
        else { return nil }

        // And the look has moved since the hand last put the cursor down.
        if let before = handLook, before.screenID == look.screenID {
            let du = look.u - before.u
            let dv = (look.v - before.v) * screen.frame.height / screen.frame.width
            if (du * du + dv * dv).squareRoot() < TouchToAppear.minimumDistance { return nil }
        }
        return look.point
    }

    /// Remembers where the user looks while the hand moves the mouse or holds
    /// its button. Call on every step, after `handHasJustReached` and `target`.
    mutating func noteLook(_ reading: GazeReading?, activity: HandActivity) {
        guard handMoving || activity.mouseButtonDown, let seen = reading, seen.fresh else { return }
        handLook = (seen.estimate.screenID, seen.estimate.u, seen.estimate.v)
    }
}
