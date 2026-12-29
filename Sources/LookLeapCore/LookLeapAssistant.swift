import Foundation

/// The engine with the "Assist" features around it.
///
/// The engine decides which display the user faces and when the cursor jumps
/// there. The assistant runs the engine on every step, hands its answer on,
/// and adds four things, each behind its own switch and each off unless the
/// user turned it on:
///
/// - Land where I look: a jump lands in the area of the display the user is
///   looking at, instead of where the cursor last was.
/// - Touch to appear: when the hand reaches for the mouse after a pause, the
///   cursor appears where the user has been looking, inside the same display.
/// - Follow inside a display: whenever the look comes to rest somewhere else
///   on the display and the hands are off, the cursor moves there.
/// - Scroll with a double blink: two deliberate blinks start scroll mode, in
///   which looking lower or higher scrolls the page.
///
/// All four need to know where on a display the user looks, which only a
/// calibration with nine dots per display can tell. With any other
/// calibration, and with every switch off, a step returns exactly what
/// the engine returned.
///
/// The app holds one of these where it used to hold a `LookLeapEngine` and
/// feeds it the same way: one `step` per analysed camera frame, or per timer
/// tick with a nil sample when no face is visible.
public struct LookLeapAssistant: Sendable {
    public private(set) var engine: LookLeapEngine
    public private(set) var assistStats = AssistStats()

    /// The engine's count of what became of the jumps.
    public var stats: JumpStats { engine.stats }

    /// A blink is over in a few tenths of a second. To time one, frames must
    /// be analysed at least this often while "scroll with a double blink" is on…
    public static let blinkWatchInterval: TimeInterval = 1.0 / 20.0
    /// …this often while the cursor follows the look inside a display…
    public static let followInterval: TimeInterval = 1.0 / 12.0
    /// …and this often while scroll mode is on, so that the page moves evenly.
    public static let scrollInterval: TimeInterval = 1.0 / 30.0
    /// A double blink asks for scroll mode. If the look cannot be placed in
    /// that very step (the eyes have only just opened), the mode starts at
    /// the first step within this time in which it can.
    static let scrollStartsWithin: TimeInterval = 0.3

    /// A shortcut asks for scroll mode just as clearly, and leaves more time:
    /// the hand has yet to leave the keys.
    static let shortcutStartsWithin: TimeInterval = 1.5
    /// Letting go of the shortcut's keys is not a touch that ends scroll mode.
    static let shortcutRelease: TimeInterval = 0.7

    private var estimator = GazeEstimator()
    private var follow = FollowInside()
    /// Where on a display a look falls; made anew for every calibration.
    private var places: PlaceModel?
    private var blinks = DoubleBlinkDetector()
    private var touch = TouchToAppear()
    private var scroll = ScrollController()
    /// The display the user was last clearly facing, and when.
    private var faced: (screenID: String, at: TimeInterval)?
    /// When a double blink asked for scroll mode that has not started yet.
    private var scrollAskedAt: TimeInterval?
    /// True when it was the shortcut that asked for scroll mode.
    private var askedByShortcut = false
    /// The shortcut was pressed since the last step.
    private var shortcutPressed = false

    /// For measurements only: also place the look with a five-dot
    /// calibration, to compare it with nine dots. The app never sets this.
    var placesLooksWithAnyPatch = false

    public init(settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = nil) {
        engine = LookLeapEngine(settings: settings, profile: profile)
        places = profile.map { PlaceModel($0.model) }
    }

    /// True when a switch is on that cannot work with the calibration in use,
    /// because it has fewer than nine dots per display. The app has to say so.
    public var isHeldBackByCalibration: Bool {
        guard engine.settings.needsPreciseCalibration, let profile = engine.profile else { return false }
        return !profile.isPrecise
    }

    /// The scroll shortcut was pressed: starts scroll mode, or ends it.
    public mutating func toggleScroll() {
        shortcutPressed = true
    }

    public mutating func update(settings: LookLeapSettings) {
        engine.update(settings: settings)
        if !settings.blinkScroll {
            // Switched off in the middle of scrolling: stop at once.
            endScrolling()
            blinks.reset()
        }
    }

    public mutating func update(profile: CalibrationProfile?) {
        engine.update(profile: profile)
        places = profile.map { PlaceModel($0.model) }
        follow.reset()
        // Everything gathered so far was measured against the old calibration.
        estimator.reset()
        blinks.reset()
        endScrolling()
        faced = nil
    }

    /// Forget everything that depends on the recent past (after sleep, after
    /// the camera changed, after tracking was switched back on).
    public mutating func reset() {
        engine.reset()
        estimator.reset()
        blinks.reset()
        touch.reset()
        follow.reset()
        endScrolling()
        faced = nil
    }

    /// Start counting again from zero, the engine's counts and the assistant's.
    public mutating func resetStats() {
        engine.resetStats()
        assistStats = AssistStats()
    }

    /// Passes through to the engine.
    public var lowPower: Bool {
        get { engine.lowPower }
        set { engine.lowPower = newValue }
    }

    public mutating func step(sample: FaceSample?, now: TimeInterval, environment: EngineContext) -> AssistOutput {
        var out = engine.step(sample: sample, now: now, environment: environment)
        let settings = engine.settings
        let layout = environment.layout
        let activity = environment.activity

        // The mouse is watched on every step, so that "it had rested" is
        // known the moment the switch is turned on.
        let reached = touch.handHasJustReached(now: now, activity: activity)
        if out.jump != nil {
            touch.cursorWasMoved(at: now)
            follow.cursorWasMoved(at: now)
        }
        let shortcut = shortcutPressed
        shortcutPressed = false

        // The display the user is clearly facing: the engine's own test for
        // a look that may move the cursor. Frames without a clear answer (a
        // blink, the border between two displays) are bridged for a moment;
        // a look away from every display ends it at once.
        let facing = LookLeapAssistant.clearlyFaced(out.classification, settings: settings)
        if let id = facing {
            faced = (id, now)
        } else if out.classification?.away == true {
            faced = nil
        } else if let last = faced, now - last.at > GazeEstimator.gapTolerance {
            faced = nil
        }

        // Where on a display the user looks can only be told with a
        // calibration of nine dots per display, made for these displays.
        // Without one there is nothing to add to the engine's answer.
        guard let profile = engine.profile, let places = places, layout.screens.count >= 2,
              profile.layoutSignature == layout.signature,
              profile.isPrecise || placesLooksWithAnyPatch
        else {
            estimator.reset()
            blinks.reset()
            endScrolling()
            return AssistOutput(engine: out, facingScreenID: faced?.screenID, nextInterval: out.nextInterval)
        }

        // Blinks are only watched while the switch for them is on.
        var doubleBlink = false
        var blinking = false
        if settings.blinkScroll, let frame = sample {
            doubleBlink = blinks.note(openness: frame.eyeOpenness, at: frame.time)
            blinking = blinks.isBlinking(at: frame.time)
        }

        // Where the user looks. A frame taken in the middle of a blink says
        // nothing about that and is left out.
        var reading: GazeReading?
        if let frame = sample, frame.isFinite, !blinking {
            let smoothed = estimator.smooth(frame.features, at: frame.time)
            if out.classification?.away == true {
                // Looking at something that is not a display: there is no
                // place on a display to speak of, not even the last one.
                estimator.forgetLook()
            } else if let id = facing ?? scroll.screenID {
                // In scroll mode a look at the border still says how high or
                // low the user looks, and the page should keep moving.
                reading = estimator.place(
                    LookLeapAssistant.asCalibrated(smoothed, profile: profile, settings: settings),
                    on: id, places: places, layout: layout, now: now
                )
            } else {
                reading = estimator.nothing(now: now)
            }
        } else {
            reading = estimator.nothing(now: now)
        }

        // Land where I look: the engine has decided to jump; only the place
        // changes. Without an estimate for that display its own point stands.
        if let jump = out.jump, settings.jumpTarget == .gaze,
           let look = reading?.estimate, look.screenID == jump.screenID {
            out.jump = (jump.screenID, look.point)
            assistStats.gazeLandings += 1
        }

        // Touch to appear. Never in the step of a jump, and never by the
        // touch that ends scroll mode: one touch, one effect.
        let wasScrolling = scroll.isScrolling
        var warp: ScreenPoint?
        if settings.warpOnTouch, !wasScrolling,
           let point = touch.target(
               reached: reached, now: now, environment: environment,
               reading: reading, places: places, jumped: out.jump != nil
           ) {
            warp = point
            assistStats.warps += 1
            touch.cursorWasMoved(at: now)
            follow.cursorWasMoved(at: now)
        }
        // Follow inside a display.
        if settings.followInside, !wasScrolling, out.jump == nil, warp == nil, scrollAskedAt == nil,
           let point = follow.target(now: now, environment: environment, reading: reading, places: places) {
            warp = point
            assistStats.follows += 1
            touch.cursorWasMoved(at: now)
        }
        // While the hand moves the mouse the user looks at what it is doing.
        // Not in a step in which the cursor was moved for them: there the
        // hand's movement belongs to where the cursor was before.
        if out.jump == nil, warp == nil {
            touch.noteLook(reading, activity: activity)
            if activity.mouseButtonDown || activity.secondsSinceMouseMove < 0.1 { follow.noteHand(reading) }
        }

        // Scroll with a double blink.
        var lines = 0.0
        let cursorScreen = layout.screen(containing: environment.cursor)?.id
        if !settings.blinkScroll {
            endScrolling()
        } else if wasScrolling {
            let sinceStart = now - (scroll.startedAt ?? now)
            // Any touch of the mouse or the keyboard since scroll mode began.
            let touched = activity.mouseButtonDown
                || min(activity.secondsSinceMouseMove, activity.secondsSinceKey)
                    < sinceStart - (askedByShortcut ? LookLeapAssistant.shortcutRelease : 0)
            // The user has turned to another display: the engine has moved
            // the cursor there, or would have if nothing held it back.
            let turned = out.jump != nil || cursorScreen != scroll.screenID
                || (out.pendingScreen != nil && out.dwellProgress >= 1)
            if doubleBlink || shortcut || touched || turned {
                endScrolling()
            } else {
                lines = scroll.step(reading: reading, now: now)
            }
        } else {
            if doubleBlink || shortcut {
                scrollAskedAt = now
                askedByShortcut = shortcut
            }
            if let asked = scrollAskedAt {
                let handsOff = askedByShortcut || !activity.mouseButtonDown
                    && min(activity.secondsSinceMouseMove, activity.secondsSinceKey) >= ScrollController.handsOffFor
                if now - asked > (askedByShortcut ? LookLeapAssistant.shortcutStartsWithin
                    : LookLeapAssistant.scrollStartsWithin) || !handsOff || out.jump != nil {
                    scrollAskedAt = nil
                } else if let seen = reading, seen.fresh, seen.estimate.screenID == cursorScreen {
                    // Scrolling goes to whatever is under the cursor, so the
                    // user must be looking at the display the cursor is on.
                    // And the start must be measured now, with open eyes.
                    let place = places.model(for: seen.estimate.screenID)
                    let units = place.flatMap { $0.model.noiseUnits(between: (0.5, 0), and: (0.5, 1), on: $0.region) }
                    scroll.start(on: seen.estimate.screenID, height: seen.height, noiseUnits: units ?? 0, now: now)
                    assistStats.scrollSessions += 1
                    scrollAskedAt = nil
                }
            }
        }

        // While blinks must be seen, every frame counts and they must come
        // quickly; otherwise the engine's own rhythm stands.
        var interval = out.nextInterval
        var reuse = true
        if settings.blinkScroll {
            interval = min(
                interval,
                scroll.isScrolling ? LookLeapAssistant.scrollInterval : LookLeapAssistant.blinkWatchInterval
            )
            reuse = false
        }
        if settings.followInside {
            // A look moved by the eyes alone changes very little of the picture.
            interval = min(interval, LookLeapAssistant.followInterval)
            reuse = false
        }

        return AssistOutput(
            engine: out, warp: warp, scrollLines: lines, scrolling: scroll.isScrolling,
            gaze: reading?.estimate, facingScreenID: faced?.screenID,
            nextInterval: interval, allowStillFrameReuse: reuse
        )
    }

    private mutating func endScrolling() {
        scroll.stop()
        scrollAskedAt = nil
    }

    /// The measurements as they were when the calibration was made.
    ///
    /// With "learning from the mouse" on, the engine may have learned that
    /// the user sits differently now: `CalibrationProfile.learnedShift`, by
    /// how much every measurement has moved. The engine takes that off
    /// before it asks the model which display the measurements belong to
    /// (its own helper for this is private to it). Exactly the same has to
    /// happen before the model is asked where on a display they fall, or the
    /// place would be off by the very shift the engine has learned.
    static func asCalibrated(
        _ values: [Double], profile: CalibrationProfile, settings: LookLeapSettings
    ) -> [Double] {
        guard settings.learnFromMouse, let shift = profile.learnedShift, shift.count == values.count else {
            return values
        }
        var corrected = values
        for i in corrected.indices { corrected[i] -= shift[i] }
        return corrected
    }

    /// The display a frame clearly shows the user facing, or nil. "Clearly"
    /// is the engine's own test for a look that may move the cursor: on the
    /// display, not at the border to its neighbour, not away from all of them.
    static func clearlyFaced(_ classification: Classification?, settings: LookLeapSettings) -> String? {
        guard let c = classification, c.onScreen, !c.away,
              c.separation >= settings.sensitivity.minSeparation
        else { return nil }
        return c.best
    }
}
