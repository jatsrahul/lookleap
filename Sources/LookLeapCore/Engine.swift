import Foundation

/// What the rest of the system looks like at the moment of a frame.
public struct EngineContext: Sendable {
    public var layout: ScreenLayout
    public var cursor: ScreenPoint
    public var activity: HandActivity

    public init(layout: ScreenLayout, cursor: ScreenPoint, activity: HandActivity = .idle) {
        self.layout = layout
        self.cursor = cursor
        self.activity = activity
    }
}

/// The one-line state shown in the menu.
public enum TrackingStatus: String, Equatable, Sendable {
    /// Fewer than two displays: nothing to do.
    case singleScreen
    /// No calibration for this arrangement of displays and this camera.
    case needsCalibration
    /// The camera sees no face.
    case noFace
    /// A face is in view but it is turned away from every screen.
    case lookingAway
    /// Watching and ready to jump.
    case tracking
}

public struct EngineOutput: Equatable, Sendable {
    /// Set when the cursor should move now: the screen and the exact point.
    public var jump: (screenID: String, point: ScreenPoint)?
    public var status: TrackingStatus
    public var hold: HoldReason?
    public var classification: Classification?
    /// The screen the user appears to be turning to, with dwell progress 0...1.
    public var pendingScreen: String?
    public var dwellProgress: Double
    /// How long the caller may wait before analysing the next frame.
    public var nextInterval: TimeInterval
    /// Set only in the step in which the engine learned something from the
    /// mouse (see `LookLeapEngine`): the profile as it is now, for the caller
    /// to save.
    public var learnedProfile: CalibrationProfile? = nil

    public static func == (a: EngineOutput, b: EngineOutput) -> Bool {
        a.jump?.screenID == b.jump?.screenID && a.jump?.point == b.jump?.point
            && a.status == b.status && a.hold == b.hold
            && a.classification == b.classification
            && a.pendingScreen == b.pendingScreen && a.dwellProgress == b.dwellProgress
            && a.nextInterval == b.nextInterval
            && a.learnedProfile == b.learnedProfile
    }
}

/// What became of the jumps, so the app can show whether LookLeap is helping.
/// A jump is judged for three seconds: taken back by hand in that time it was
/// wrong, left alone it was right.
public struct JumpStats: Codable, Equatable, Sendable {
    /// Every jump the engine asked for.
    public var jumps = 0
    /// Jumps after which the user carried the cursor straight back by hand.
    public var undone = 0
    /// Jumps the user kept: the cursor was still on the display three seconds
    /// later, or the user clicked there before that.
    public var confirmed = 0
    /// Times the user carried the cursor to another display by hand.
    public var manualCrossings = 0

    public init() {}
}

/// The whole decision pipeline, free of any operating-system call:
/// smoothing, classification, switching rules and cursor memory.
/// Feed it one `step` per analysed camera frame (or per timer tick with a nil
/// sample when no face is visible) and carry out the jump it returns.
public struct LookLeapEngine: Sendable {
    public private(set) var settings: LookLeapSettings
    public private(set) var profile: CalibrationProfile?

    public private(set) var stats = JumpStats()

    private var smoother = FeatureSmoother()
    private var decider: SwitchDecider
    private var memory = CursorMemory()
    private var lastFaceTime: TimeInterval = -Double.infinity

    // What the cursor did between one step and the next. The statistics and
    // the learning are both read off this.

    /// The display the cursor was on at the previous step, and the
    /// arrangement of displays that belonged to.
    private var previousCursorScreen: String?
    private var previousLayout: ScreenLayout?
    /// The display the engine sent the cursor to in the previous step, if any.
    private var jumpedToLastStep: String?
    /// The most recent jump. `open` until it has been counted as undone or
    /// confirmed, or the three seconds have passed.
    private var lastJump: (time: TimeInterval, from: String?, to: String, open: Bool)?
    /// The measurements being gathered after the user carried the cursor to
    /// `screenID` by hand at time `start`: their sum, the sum of their
    /// squares (for how steady they were) and their number.
    private var attempt: (screenID: String, start: TimeInterval, sum: [Double], squares: [Double], frames: Int)?
    /// The last time the learned shift was changed.
    private var lastLearned: TimeInterval = -Double.infinity
    /// What recent crossings by hand suggested, each waiting for a second one
    /// that says the same before anything is changed.
    private var lessons: [Lesson] = []

    /// What one crossing by hand suggests: by how much the measurements were
    /// off, compared with what the calibration expects for the place the
    /// cursor was put.
    private struct Lesson: Sendable {
        var time: TimeInterval
        var shift: [Double]
        /// True when the measurements lay at the display the hand went to, or
        /// just off its edge and on no other display. False when they lay on
        /// another display: that is what a changed posture looks like near a
        /// border, and also what a person looks like who moved the cursor
        /// across without looking. Such a lesson only ever supports a clear one.
        var clear: Bool
    }

    /// A jump is judged this many seconds after it happened.
    public static let jumpVerdictTime: TimeInterval = 3.0
    /// After a crossing by hand the user is still finding the place to work.
    /// Measurements count from this many seconds after it…
    public static let learningStart: TimeInterval = 0.5
    /// …to this many seconds after it.
    public static let learningEnd: TimeInterval = 2.5
    /// Measurements count only while the mouse or the keyboard was used this
    /// recently: hands at work on a display mean eyes on that display.
    public static let learningHandRecency: Double = 2.0
    /// Fewer measurements than this are too few to trust.
    public static let learningMinimumFrames = 5
    /// Measurements off every display count as a clear lesson only within
    /// this share of the display's size of the display the hand went to.
    /// Further out, the user was more likely watching something else while
    /// the cursor sat there.
    public static let learningMaxDistanceFraction = 0.35
    /// Nothing is learned from a crossing this soon after a jump: the user is
    /// then reacting to the jump, not choosing where to work.
    public static let learningQuietAfterJump: TimeInterval = 3.0
    /// At most one change to what was learned in this many seconds, so that
    /// one busy minute cannot rewrite it.
    public static let learningMinimumGap: TimeInterval = 10.0
    /// While the measurements were gathered they must not have wobbled more
    /// than this, in units of measurement noise (root mean square over the
    /// measurements in use). More means the head was turning: the user was
    /// on the way to somewhere else.
    public static let learningSteadiness = 1.0
    /// Two lessons say the same when they differ by no more than this many
    /// units of measurement noise.
    public static let learningAgreement = 3.0
    /// Each change moves the learned shift this share of the way the lessons
    /// point, so that it arrives in two or three steps and not in one.
    public static let learningRate = 0.75
    /// The learned shift never grows beyond this share of a display's size,
    /// and a single lesson that asks for more is not believed.
    public static let learningMaxShiftFraction = 0.5
    /// A lesson waits this many seconds at most for a second one…
    public static let learningLessonLifetime: TimeInterval = 600
    /// …and at most this many wait at a time.
    public static let learningLessonsKept = 3

    /// Analysis rates. The camera runs at its own rate; these say how many of
    /// its frames are worth the CPU.
    public static let activeInterval: TimeInterval = 1.0 / 20.0
    public static let absentInterval: TimeInterval = 1.0 / 3.0
    /// The resting rate follows the responsiveness setting.
    public var idleInterval: TimeInterval {
        settings.responsiveness.idleInterval * (lowPower ? 2 : 1)
    }
    /// Set while the Mac is in Low Power Mode: resting analysis runs at half rate.
    public var lowPower = false

    public init(settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = nil) {
        self.settings = settings
        self.profile = profile
        self.decider = SwitchDecider(config: settings.switchConfig)
    }

    public mutating func update(settings: LookLeapSettings) {
        self.settings = settings
        decider.config = settings.switchConfig
    }

    public mutating func update(profile: CalibrationProfile?) {
        self.profile = profile
        decider.reset()
        smoother.reset()
        attempt = nil
        // What waited for a second opinion was about the profile before.
        lessons = []
    }

    /// Forget everything that depends on the recent past (after sleep, after
    /// the camera changed, after tracking was switched back on).
    public mutating func reset() {
        decider.reset()
        smoother.reset()
        lastFaceTime = -Double.infinity
        // The cursor may have been anywhere in the meantime.
        previousCursorScreen = nil
        previousLayout = nil
        jumpedToLastStep = nil
        lastJump = nil
        attempt = nil
        lessons = []
    }

    /// Start counting again from zero.
    public mutating func resetStats() {
        stats = JumpStats()
        // A jump from before belongs to the old count.
        lastJump?.open = false
    }

    public mutating func step(sample: FaceSample?, now: TimeInterval, environment: EngineContext) -> EngineOutput {
        let layout = environment.layout
        // Track the cursor on every tick, also while nothing else can be done.
        memory.note(cursor: environment.cursor, in: layout)
        let cursorScreen = layout.screen(containing: environment.cursor)?.id
        let crossedByHand = followCursor(to: cursorScreen, now: now, environment: environment)

        guard layout.screens.count >= 2 else {
            attempt = nil
            return EngineOutput(
                jump: nil, status: .singleScreen, hold: nil, classification: nil,
                pendingScreen: nil, dwellProgress: 0, nextInterval: LookLeapEngine.absentInterval
            )
        }
        guard let profile = profile, profile.layoutSignature == layout.signature else {
            attempt = nil
            return EngineOutput(
                jump: nil, status: .needsCalibration, hold: nil, classification: nil,
                pendingScreen: nil, dwellProgress: 0, nextInterval: LookLeapEngine.absentInterval
            )
        }

        var classification: Classification?
        var smoothed: [Double]?
        if let sample = sample, sample.isFinite {
            lastFaceTime = now
            let values = smoother.smooth(sample.features, at: sample.time)
            smoothed = values
            classification = profile.model.classify(correctedForPosture(values, profile))
        }

        let decision = decider.step(
            now: now, classification: classification,
            cursorScreenID: cursorScreen, activity: environment.activity
        )

        var jump: (screenID: String, point: ScreenPoint)?
        var hold: HoldReason?
        switch decision {
        case .jump(let id):
            if let screen = layout.screen(withID: id) {
                let point = memory.landingPoint(on: screen, mode: settings.jumpTarget)
                jump = (id, point)
                // The cursor is about to be there; remember it right away so a
                // quick look back returns to the screen that was just left.
                memory.note(cursor: point, in: layout)
                stats.jumps += 1
                lastJump = (now, cursorScreen, id, true)
                jumpedToLastStep = id
            }
        case .hold(let reason):
            hold = reason
        }

        var learnedProfile: CalibrationProfile?
        if !settings.learnFromMouse {
            attempt = nil
            lessons = []
        } else if jump == nil {
            learnedProfile = learn(
                crossedTo: crossedByHand, cursorScreen: cursorScreen, measurements: smoothed,
                now: now, environment: environment, profile: profile
            )
        } else if let gathered = attempt {
            // The cursor is about to leave under its own power, which ends the
            // gathering. What was gathered until now is still worth hearing:
            // after a change of posture the cursor is often taken away again
            // before the two seconds are up.
            attempt = nil
            if !environment.activity.mouseButtonDown {
                learnedProfile = conclude(gathered, now: now, environment: environment, profile: profile)
            }
        }

        let status: TrackingStatus
        if classification == nil {
            status = .noFace
        } else if hold == .lookingAway {
            status = .lookingAway
        } else {
            status = .tracking
        }

        let interval: TimeInterval
        if decider.pendingScreen != nil || hold == .uncertain || jump != nil {
            interval = LookLeapEngine.activeInterval
        } else if classification == nil, now - lastFaceTime > 3 {
            interval = LookLeapEngine.absentInterval
        } else {
            interval = idleInterval
        }

        return EngineOutput(
            jump: jump, status: status, hold: hold, classification: classification,
            pendingScreen: decider.pendingScreen,
            dwellProgress: decider.dwellProgress(now: now),
            nextInterval: interval,
            learnedProfile: learnedProfile
        )
    }

    // MARK: Statistics

    /// Compares where the cursor is with where it was at the previous step
    /// and keeps the statistics. Returns the display the user has just carried
    /// the cursor to by hand, or nil when that did not happen.
    private mutating func followCursor(
        to screen: String?, now: TimeInterval, environment: EngineContext
    ) -> String? {
        let previous = previousCursorScreen
        let jumpedTo = jumpedToLastStep
        let sameDisplays = previousLayout == environment.layout
        previousCursorScreen = screen
        previousLayout = environment.layout
        jumpedToLastStep = nil

        guard sameDisplays else {
            // The first step, or a display was plugged in, unplugged or moved.
            // The cursor can then be on another display without anyone having
            // moved it, so nothing is read into where it is now.
            lastJump?.open = false
            attempt = nil
            return nil
        }

        // On another display than a moment ago, and the engine did not send it there.
        var crossedTo: String?
        if let screen = screen, let previous = previous, screen != previous, screen != jumpedTo {
            crossedTo = screen
            stats.manualCrossings += 1
        }

        if let jump = lastJump, jump.open {
            let age = now - jump.time
            if crossedTo != nil, crossedTo == jump.from, age <= LookLeapEngine.jumpVerdictTime {
                // Straight back to where the jump took the cursor from.
                stats.undone += 1
                lastJump?.open = false
            } else if age >= LookLeapEngine.jumpVerdictTime {
                if screen == jump.to { stats.confirmed += 1 }
                lastJump?.open = false
            } else if screen == jump.to, environment.activity.mouseButtonDown {
                // A click on the display the cursor was sent to: the user has taken it up.
                stats.confirmed += 1
                lastJump?.open = false
            }
        }
        return crossedTo
    }

    // MARK: Learning from the mouse

    // What is learned, and why this and nothing more.
    //
    // A calibration goes stale when the user sits differently: they lean
    // back, roll the chair along, raise the desk. That moves what the camera
    // measures for EVERY display by about the same amount. So one thing is
    // learned for the whole desk: a shift, `CalibrationProfile.learnedShift`,
    // which is taken off the measurements before the model is asked which
    // display they belong to. The model itself (the dots of the calibration
    // and the patches fitted to them) is never touched.
    //
    // The teacher is the hand. When a look was not followed, the user carries
    // the cursor across and puts it where they are looking. The calibration
    // says what the camera should measure for that place; the difference to
    // what it does measure is the lesson.
    //
    // A hand can also lie: the cursor is pushed out of the way, or a slider is
    // dragged on one display while the eyes are on the other. So:
    //  - a small difference teaches nothing: the look was missed for some
    //    other reason, and the calibration is as good as it was;
    //  - a difference larger than any change of posture is not believed;
    //  - nothing changes until two crossings have asked for the same shift,
    //    and one of them must have been clear (see `Lesson.clear`);
    //  - each change goes only part of the way, at most once in ten seconds,
    //    and the shift as a whole is bounded.
    // And it is easy to undo: as soon as one crossing shows the camera
    // measuring just what the calibration expects, the shift is dropped at
    // once, and a new calibration starts without one.

    /// The measurements as they would have been in the posture of the
    /// calibration: the learned shift taken off. Unchanged while learning is
    /// switched off, so that switching it off gives exactly the calibration.
    private func correctedForPosture(_ values: [Double], _ profile: CalibrationProfile) -> [Double] {
        guard settings.learnFromMouse, let shift = profile.learnedShift, shift.count == values.count else {
            return values
        }
        var corrected = values
        for i in corrected.indices { corrected[i] -= shift[i] }
        return corrected
    }

    /// Gathers what the camera measures while the user works on a display
    /// they have just carried the cursor to by hand. Returns the updated
    /// profile in the step in which that changed what is learned.
    private mutating func learn(
        crossedTo: String?, cursorScreen: String?, measurements: [Double]?,
        now: TimeInterval, environment: EngineContext, profile: CalibrationProfile
    ) -> CalibrationProfile? {
        let activity = environment.activity

        if let screen = crossedTo {
            // A new crossing ends whatever was being gathered before it.
            attempt = nil
            let soonAfterJump = lastJump.map { now - $0.time <= LookLeapEngine.learningQuietAfterJump } ?? false
            // A crossing with the button held is something being dragged
            // across; the eyes may be anywhere.
            let dragging = activity.mouseButtonDown
            if !soonAfterJump, !dragging, profile.model.screenIDs.contains(screen) {
                let zeros = [Double](repeating: 0, count: GazeFeature.count)
                attempt = (screen, now, zeros, zeros, 0)
            }
            return nil
        }

        guard var current = attempt else { return nil }
        guard cursorScreen == current.screenID else {
            // The cursor has left the display: the user did not stay to work there.
            attempt = nil
            return nil
        }

        let age = now - current.start
        let handsAtWork = min(activity.secondsSinceMouseMove, activity.secondsSinceKey)
            <= LookLeapEngine.learningHandRecency
        if age >= LookLeapEngine.learningStart, age <= LookLeapEngine.learningEnd,
           handsAtWork, !activity.mouseButtonDown, let values = measurements {
            for i in 0..<min(values.count, current.sum.count) {
                current.sum[i] += values[i]
                current.squares[i] += values[i] * values[i]
            }
            current.frames += 1
            attempt = current
        }
        guard age >= LookLeapEngine.learningEnd else { return nil }

        // The gathering is over. Either a lesson comes out of it now or nothing does.
        attempt = nil
        guard !activity.mouseButtonDown else { return nil }
        return conclude(current, now: now, environment: environment, profile: profile)
    }

    /// Turns what was gathered into a lesson, and the lesson, if a second one
    /// agrees with it, into a change of the learned shift. Returns the
    /// updated profile when the shift changed.
    private mutating func conclude(
        _ gathered: (screenID: String, start: TimeInterval, sum: [Double], squares: [Double], frames: Int),
        now: TimeInterval, environment: EngineContext, profile: CalibrationProfile
    ) -> CalibrationProfile? {
        let model = profile.model
        guard gathered.frames >= LookLeapEngine.learningMinimumFrames,
              now - lastLearned >= LookLeapEngine.learningMinimumGap,
              let region = model.regions.first(where: { $0.screenID == gathered.screenID }),
              let screen = environment.layout.screen(withID: gathered.screenID)
        else { return nil }

        let frames = Double(gathered.frames)
        let mean = gathered.sum.map { $0 / frames }
        // A head that was turning while the frames were gathered was on its
        // way somewhere: their average is a place nobody looked at.
        var wobble = 0.0
        for i in model.activeFeatures {
            let variance = max(gathered.squares[i] / frames - mean[i] * mean[i], 0)
            wobble += variance / (model.scale[i] * model.scale[i])
        }
        wobble = (wobble / Double(max(model.activeFeatures.count, 1))).squareRoot()
        guard wobble <= LookLeapEngine.learningSteadiness else { return nil }

        // What the calibration expects the camera to measure while the user
        // looks at the place where they have put the cursor. A display with
        // too few dots for a patch has no such expectation and teaches nothing.
        let place = screen.frame.normalised(environment.cursor)
        guard let expected = model.expected(on: region, u: place.u, v: place.v) else { return nil }

        let zeros = [Double](repeating: 0, count: GazeFeature.count)
        let corrected = correctedForPosture(mean, profile)
        var difference = zeros
        for i in model.activeFeatures { difference[i] = corrected[i] - expected[i] }
        let size = model.scaledDistance(difference, zeros)
        // The margin within which a frame counts as "on" a display is also
        // the margin within which the measurements count as "where the
        // cursor is": the hand is not put down more exactly than that.
        let margin = model.onScreenLimit(of: region)
        // Nothing to learn: the camera already measures what is expected.
        // The look was missed for another reason (a glance too short, a
        // blurred frame, the hand on the mouse).
        guard size > margin else { return nil }

        if profile.learnedShift != nil, model.scaledDistance(mean, expected) <= margin {
            // Without the learned shift the measurements are just what the
            // calibration expects: the user sits as they did when it was
            // made. Going back to the calibration needs no second opinion.
            var updated = profile
            updated.learnedShift = nil
            self.profile = updated
            lessons = []
            lastLearned = now
            return updated
        }

        // The largest shift there is any use in learning.
        let most = LookLeapEngine.learningMaxShiftFraction * model.typicalSpan
        guard size <= most else { return nil }

        let near = model.distance(corrected, to: region).distance
        let onSomeDisplay = model.classify(corrected)?.onScreen ?? false
        let clear = near <= margin
            || (!onSomeDisplay && near <= LookLeapEngine.learningMaxDistanceFraction * model.span(of: region))
        let lesson = Lesson(time: now, shift: difference, clear: clear)

        lessons.removeAll { now - $0.time > LookLeapEngine.learningLessonLifetime }
        let agreeing = lessons.filter {
            model.scaledDistance($0.shift, lesson.shift) <= LookLeapEngine.learningAgreement
        }
        guard !agreeing.isEmpty, clear || agreeing.contains(where: { $0.clear }) else {
            // The first to say so, or nobody clear has said so yet: remember it and wait.
            lessons.append(lesson)
            if lessons.count > LookLeapEngine.learningLessonsKept { lessons.removeFirst() }
            return nil
        }

        // Two or more crossings ask for the same shift. Go part of the way
        // to their average.
        var average = lesson.shift
        for other in agreeing {
            for i in model.activeFeatures { average[i] += other.shift[i] }
        }
        var shift = profile.learnedShift ?? zeros
        if shift.count != zeros.count { shift = zeros }
        for i in model.activeFeatures {
            shift[i] += LookLeapEngine.learningRate * average[i] / Double(agreeing.count + 1)
        }
        let length = model.scaledDistance(shift, zeros)
        if length > most {
            for i in model.activeFeatures { shift[i] *= most / length }
        }

        var updated = profile
        updated.learnedShift = shift
        self.profile = updated
        lessons = []
        lastLearned = now
        return updated
    }
}
