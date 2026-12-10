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
    /// Set only in the step in which the engine added a learned dot to the
    /// calibration: the profile as it is now, for the caller to save.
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
    /// `screenID` by hand at time `start`.
    private var attempt: (screenID: String, start: TimeInterval, sum: [Double], frames: Int)?
    private var lastLearned: TimeInterval = -Double.infinity
    private var pendingLessons: [(time: TimeInterval, shift: [Double])] = []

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
    /// The measurements must lie within this share of the display's size of
    /// the display as it is calibrated now. Further out, the user was more
    /// likely watching something else while the cursor sat there.
    public static let learningMaxDistanceFraction = 0.35
    /// Nothing is learned from a crossing this soon after a jump: the user is
    /// then reacting to the jump, not choosing where to work.
    public static let learningQuietAfterJump: TimeInterval = 3.0
    /// At most one learned dot in this many seconds, so that one busy minute
    /// cannot rewrite the calibration.
    public static let learningMinimumGap: TimeInterval = 10.0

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
            classification = profile.model.classify(seen(values, profile))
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
        if settings.learnFromMouse, jump == nil {
            learnedProfile = learn(
                crossedTo: crossedByHand, cursorScreen: cursorScreen, measurements: smoothed,
                now: now, environment: environment, profile: profile
            )
        } else {
            // Switched off, or the cursor is about to leave under its own power.
            if let current = attempt, settings.learnFromMouse {
                Proto.note("x cut by jump")
                if Proto.salvage > 0, current.frames >= LookLeapEngine.learningMinimumFrames, !environment.activity.mouseButtonDown {
                    attempt = nil
                    learnedProfile = conclude(current, now: now, environment: environment, profile: profile)
                }
            }
            attempt = nil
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

    /// When the user carries the cursor to another display by hand and goes on
    /// working there, they are almost certainly looking at it. What the camera
    /// measures in those seconds is a calibration sample nobody had to ask for.
    /// Returns the updated profile in the step in which a dot was added.
    private mutating func learn(
        crossedTo: String?, cursorScreen: String?, measurements: [Double]?,
        now: TimeInterval, environment: EngineContext, profile: CalibrationProfile
    ) -> CalibrationProfile? {
        let activity = environment.activity

        if let screen = crossedTo {
            // A new crossing ends whatever was being gathered before it.
            if attempt != nil { Proto.note("x cut by crossing") }
            Proto.note("a crossing")
            attempt = nil
            let soonAfterJump = lastJump.map { now - $0.time <= LookLeapEngine.learningQuietAfterJump } ?? false
            // A crossing with the button held is something being dragged
            // across; the eyes may be anywhere.
            let dragging = activity.mouseButtonDown
            if !soonAfterJump, !dragging, profile.model.screenIDs.contains(screen) {
                attempt = (screen, now, [Double](repeating: 0, count: GazeFeature.count), 0)
            }
            return nil
        }

        guard var current = attempt else { return nil }
        guard cursorScreen == current.screenID else {
            // The cursor has left the display: the user did not stay to work there.
            Proto.note("x cursor left")
            attempt = nil
            return nil
        }

        let age = now - current.start
        let handsAtWork = min(activity.secondsSinceMouseMove, activity.secondsSinceKey)
            <= LookLeapEngine.learningHandRecency
        if age >= LookLeapEngine.learningStart, age <= LookLeapEngine.learningEnd,
           handsAtWork, !activity.mouseButtonDown, let values = measurements {
            for i in 0..<min(values.count, current.sum.count) { current.sum[i] += values[i] }
            current.frames += 1
            attempt = current
        }
        guard age >= LookLeapEngine.learningEnd else { return nil }

        // The gathering is over. Either a dot comes out of it now or nothing does.
        attempt = nil
        Proto.note("0 gathered")
        guard current.frames >= LookLeapEngine.learningMinimumFrames, !activity.mouseButtonDown else { return nil }
        return conclude(current, now: now, environment: environment, profile: profile)
    }

    private mutating func conclude(
        _ current: (screenID: String, start: TimeInterval, sum: [Double], frames: Int),
        now: TimeInterval, environment: EngineContext, profile: CalibrationProfile
    ) -> CalibrationProfile? {
        guard now - lastLearned >= LookLeapEngine.learningMinimumGap,
              let region = profile.model.regions.first(where: { $0.screenID == current.screenID }),
              let screen = environment.layout.screen(withID: current.screenID)
        else { return nil }
        let mean = current.sum.map { $0 / Double(current.frames) }
        let model = profile.model
        let shift = profile.learnedShift
        let corrected = seen(mean, profile)
        let place = screen.frame.normalised(environment.cursor)
        guard let expected = model.expected(on: region, u: place.u, v: place.v) else { return nil }
        let zero = [Double](repeating: 0, count: GazeFeature.count)

        let near = model.distance(corrected, to: region).distance
        let onLimit = model.onScreenLimit(of: region)
        let dead = Proto.dead * onLimit
        let most = Proto.maxShift * model.typicalSpan
        var residual = zero
        for i in model.activeFeatures { residual[i] = corrected[i] - expected[i] }
        let size = model.scaledDistance(residual, zero)
        let cls = model.classify(corrected)
        Proto.log.append((size, near, cls?.best == current.screenID, cls?.onScreen ?? false))
        if size <= dead { Proto.note("3 small"); return nil }

        var lesson: [Double]?
        // home: as calibrated the camera sees the person looking at the cursor
        if shift != nil, Proto.snap > 0, model.scaledDistance(mean, expected) <= dead {
            Proto.note("4 home candidate")
            lesson = shift!.map { -$0 }
        } else {
            let atX = near <= Proto.gate * onLimit
                || (cls?.best == current.screenID && near <= LookLeapEngine.learningMaxDistanceFraction * model.span(of: region))
            if !atX { Proto.note("5 elsewhere"); return nil }
            if size > most { Proto.note("5 too big"); return nil }
            Proto.note("6 candidate")
            lesson = residual
        }
        guard let heard = lesson else { return nil }
        pendingLessons.removeAll { now - $0.time > Proto.age }
        guard let match = pendingLessons.lastIndex(where: { model.scaledDistance($0.shift, heard) <= Proto.tol }) else {
            pendingLessons.append((now, heard))
            if pendingLessons.count > Proto.mem { pendingLessons.removeFirst() }
            return nil
        }
        Proto.note("7 learned")
        let other = pendingLessons[match].shift
        pendingLessons.removeAll()
        var next = shift ?? zero
        for i in model.activeFeatures { next[i] += Proto.rate * (heard[i] + other[i]) / 2 }
        let total = model.scaledDistance(next, zero)
        if total > most { for i in model.activeFeatures { next[i] *= most / total } }
        var updated = profile
        updated.learnedShift = model.scaledDistance(next, zero) < 1e-9 ? nil : next
        self.profile = updated
        lastLearned = now
        return updated
    }

    func seen(_ values: [Double], _ profile: CalibrationProfile) -> [Double] {
        guard settings.learnFromMouse, let shift = profile.learnedShift, shift.count == values.count else { return values }
        var out = values
        for i in out.indices { out[i] -= shift[i] }
        return out
    }
}

public enum Proto {
    nonisolated(unsafe) public static var notes: [String: Int] = [:]
    nonisolated(unsafe) public static var log: [(r: Double, d: Double, nearest: Bool, on: Bool)] = []
    public static func dumpLog() -> String {
        func pct(_ xs: [Double]) -> String {
            let s = xs.sorted(); guard !s.isEmpty else { return "-" }
            return [0.1, 0.25, 0.5, 0.75, 0.9, 0.97].map { String(format: "%.1f", s[min(Int($0 * Double(s.count)), s.count - 1)]) }.joined(separator: "/")
        }
        let mine = log.filter { $0.nearest }, other = log.filter { !$0.nearest }
        let text = "n=\(log.count) nearestX=\(mine.count) |r| p10/25/50/75/90/97: nearestX \(pct(mine.map { $0.r })) d \(pct(mine.map { $0.d })); other \(pct(other.map { $0.r })) d \(pct(other.map { $0.d }))"
        log = []
        return text
    }
    static func note(_ what: String) { notes[what, default: 0] += 1 }
    public static func dump() -> String {
        let text = notes.keys.sorted().map { "\($0)=\(notes[$0]!)" }.joined(separator: ", ")
        notes = [:]
        return text
    }
    static func env(_ name: String, _ fallback: Double) -> Double {
        ProcessInfo.processInfo.environment[name].flatMap(Double.init) ?? fallback
    }
    static let rate = env("LL_RATE", 1.0)
    static let snap = Int(env("LL_SNAP", 1))
    static let gate = env("LL_GATE", 1.0)
    static let dead = env("LL_DEAD", 1.0)
    static let maxShift = env("LL_MAXSHIFT", 0.5)
    static let salvage = Int(env("LL_SALVAGE", 1))
    static let tol = env("LL_TOL", 3.0)
    static let mem = Int(env("LL_MEM", 3))
    static let age = env("LL_AGE", 600)
}
