import XCTest
@testable import LookLeapCore

// Jump statistics and learning from the mouse. Both are read off the same
// thing: where the cursor is from one engine step to the next.

private func twoScreens() -> ScreenLayout {
    ScreenLayout(screens: [
        ScreenInfo(id: "A", name: "Left", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800), isMain: true),
        ScreenInfo(id: "B", name: "Right", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
    ])
}

/// What the camera sees for position (u, v) of a screen in `simpleModel`:
/// yaw runs from -0.5 to -0.1 across A and from 0.1 to 0.5 across B, pitch
/// from 0.15 at the top to -0.15 at the bottom.
private func seen(_ id: String, u: Double, v: Double) -> [Double] {
    [(id == "A" ? -0.5 : 0.1) + 0.4 * u, 0.15 - 0.3 * v, 0, 0, 0, 0]
}

/// The same two screens as in CoreTests: the noise is 0.02, so one noise unit
/// is 0.02 and a screen measures 25 noise units from corner to corner.
private func simpleModel() -> GazeModel {
    var targets: [TargetStats] = []
    for id in ["A", "B"] {
        for o in CalibrationPlan.standardOffsets {
            targets.append(TargetStats(
                screenID: id, u: o.u, v: o.v, mean: seen(id, u: o.u, v: o.v),
                variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20
            ))
        }
    }
    return GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!
}

private func profile(for layout: ScreenLayout, model: GazeModel = simpleModel()) -> CalibrationProfile {
    CalibrationProfile(
        layoutSignature: layout.signature, cameraID: "cam", createdAt: Date(timeIntervalSince1970: 0),
        model: model, quality: CalibrationQuality(accuracy: 1, perScreen: [:], featureSet: "head")
    )
}

private let onA = ScreenPoint(x: 100, y: 100)
/// The middle of each screen.
private let midA = ScreenPoint(x: 500, y: 400)
private let onB = ScreenPoint(x: 1500, y: 400)
/// Looking at the middle of each screen.
private let atA = -0.3
private let atB = 0.3
/// In the learning tests the user sits a little differently than during the
/// calibration: the camera measures every yaw this much larger (five units
/// of noise). These are the middles of the screens as the camera sees them then.
private let lean = 0.1
private let seenA = atA + lean
private let seenB = atB + lean
/// A hand that is using the mouse. It also keeps the engine from jumping.
private let busy = HandActivity(secondsSinceMouseMove: 0.5)

/// An engine driven by hand in steps of an eighth of a second. An eighth is
/// exact in binary, so "exactly 3.0 s later" means exactly that.
private struct Bench {
    static let tick = 0.125

    var engine: LookLeapEngine
    var layout = twoScreens()
    var cursor = onA
    var t = 0.0
    /// False pretends the app could not move the cursor.
    var carriesOutJumps = true

    init(settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = profile(for: twoScreens())) {
        engine = LookLeapEngine(settings: settings, profile: profile)
    }

    /// One step. `yaw` nil means the camera sees no face.
    @discardableResult
    mutating func step(yaw: Double?, hand: HandActivity = .idle) -> EngineOutput {
        let sample = yaw.map { FaceSample(time: t, features: [$0, 0, 0, 0, 0, 0]) }
        let out = engine.step(
            sample: sample, now: t,
            environment: EngineContext(layout: layout, cursor: cursor, activity: hand)
        )
        if let jump = out.jump, carriesOutJumps { cursor = jump.point }
        t += Bench.tick
        return out
    }

    @discardableResult
    mutating func run(yaw: Double?, seconds: Double, hand: HandActivity = .idle) -> [EngineOutput] {
        (0..<Int((seconds / Bench.tick).rounded())).map { _ in step(yaw: yaw, hand: hand) }
    }

    /// Looks at B with idle hands until the engine moves the cursor there.
    /// Returns the time of the jump.
    mutating func jumpToB() -> Double {
        for _ in 0..<8 {
            let time = t
            if step(yaw: atB).jump != nil { return time }
        }
        XCTFail("the engine should have jumped")
        return t
    }

    /// The user carries the cursor to `point` by hand; then `seconds` pass.
    /// `frame` says what the camera and the hands report at each step, given
    /// the seconds since the crossing. Returns, for every step in which a dot
    /// was learned, the seconds since the crossing.
    mutating func cross(
        to point: ScreenPoint, seconds: Double = 3.5,
        _ frame: (Double) -> (yaw: Double?, hand: HandActivity) = { _ in (seenB, busy) }
    ) -> [Double] {
        cursor = point
        var learned: [Double] = []
        for i in 0...Int((seconds / Bench.tick).rounded()) {
            let age = Double(i) * Bench.tick
            let now = frame(age)
            if step(yaw: now.yaw, hand: now.hand).learnedProfile != nil { learned.append(age) }
        }
        return learned
    }
}

extension Bench {
    /// A bench on which the user, sitting `lean` further round than at the
    /// calibration, has already corrected the engine once: they carried the
    /// cursor to the middle of B and worked there. The engine has heard that
    /// lesson and waits for a second one. The cursor is back on A; the eyes
    /// have been on the middle of B all along.
    static func primed(
        settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = profile(for: twoScreens())
    ) -> Bench {
        var bench = Bench(settings: settings, profile: profile)
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB), [], "one correction alone changes nothing")
        bench.cursor = onA
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        return bench
    }

    /// The learned shift in units of measurement noise, yaw only.
    var shiftInUnits: Double? { engine.profile?.learnedShift.map { $0[0] / 0.02 } }
}

private func counts(jumps: Int = 0, undone: Int = 0, confirmed: Int = 0, manualCrossings: Int = 0) -> JumpStats {
    var stats = JumpStats()
    stats.jumps = jumps
    stats.undone = undone
    stats.confirmed = confirmed
    stats.manualCrossings = manualCrossings
    return stats
}

final class JumpStatsTests: XCTestCase {
    func testEveryJumpIsCountedAndIsNotAManualCrossing() {
        var bench = Bench()
        _ = bench.jumpToB()
        XCTAssertEqual(bench.engine.stats.jumps, 1)
        bench.run(yaw: atA, seconds: 2)
        XCTAssertEqual(bench.engine.stats.jumps, 2, "and back again once the cooldown is over")
        bench.run(yaw: atA, seconds: 1)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 0, "the engine moved the cursor both times")
    }

    func testCarryingTheCursorAcrossByHandIsAManualCrossing() {
        var bench = Bench()
        bench.run(yaw: atA, seconds: 0.5, hand: busy)
        bench.cursor = onB
        bench.run(yaw: atB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1)
        bench.cursor = onA
        bench.run(yaw: atA, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 2)
        XCTAssertEqual(bench.engine.stats.jumps, 0)
    }

    func testAJumpTheAppDidNotCarryOutDoesNotExcuseALaterCrossing() {
        var bench = Bench()
        bench.carriesOutJumps = false
        _ = bench.jumpToB()
        bench.run(yaw: atB, seconds: 0.25, hand: busy)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 0, "the cursor has not moved")
        // Now the user takes it there. The jump was several steps ago.
        bench.cursor = onB
        bench.step(yaw: atB, hand: busy)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1)
    }

    func testAJumpTakenStraightBackByHandIsUndone() {
        var bench = Bench()
        let jumped = bench.jumpToB()
        bench.run(yaw: atB, seconds: jumped + 1 - bench.t)
        bench.cursor = onA
        bench.step(yaw: atA, hand: busy)
        XCTAssertEqual(bench.engine.stats.undone, 1)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1)
        // Once only, and an undone jump is never confirmed later.
        bench.run(yaw: atA, seconds: 4, hand: busy)
        XCTAssertEqual(bench.engine.stats, counts(jumps: 1, undone: 1, manualCrossings: 1))
    }

    func testThreeSecondsIsTheLimitForUndoing() {
        // Exactly three seconds after the jump still counts.
        var bench = Bench()
        var jumped = bench.jumpToB()
        bench.run(yaw: atB, seconds: jumped + 3 - bench.t)
        XCTAssertEqual(bench.t, jumped + 3)
        bench.cursor = onA
        bench.step(yaw: atA, hand: busy)
        XCTAssertEqual(bench.engine.stats.undone, 1)
        XCTAssertEqual(bench.engine.stats.confirmed, 0)

        // One step later the jump has already been kept.
        bench = Bench()
        jumped = bench.jumpToB()
        bench.run(yaw: atB, seconds: jumped + 3.125 - bench.t)
        bench.cursor = onA
        bench.step(yaw: atA, hand: busy)
        XCTAssertEqual(bench.engine.stats.undone, 0)
        XCTAssertEqual(bench.engine.stats.confirmed, 1)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1)
    }

    func testAJumpIsConfirmedWhenTheCursorIsStillThereAfterThreeSeconds() {
        var bench = Bench()
        let jumped = bench.jumpToB()
        bench.run(yaw: atB, seconds: jumped + 3 - bench.t)
        XCTAssertEqual(bench.engine.stats.confirmed, 0, "not yet: 2.875 s")
        bench.step(yaw: atB)
        XCTAssertEqual(bench.engine.stats.confirmed, 1, "at 3.0 s")
        bench.run(yaw: atB, seconds: 5)
        XCTAssertEqual(bench.engine.stats.confirmed, 1, "once only")
        XCTAssertEqual(bench.engine.stats.undone, 0)
    }

    func testAClickOnTheNewDisplayConfirmsTheJumpAtOnce() {
        var bench = Bench()
        _ = bench.jumpToB()
        bench.run(yaw: atB, seconds: 0.5)
        XCTAssertEqual(bench.engine.stats.confirmed, 0)
        bench.step(yaw: atB, hand: HandActivity(secondsSinceMouseMove: 0.1, mouseButtonDown: true))
        XCTAssertEqual(bench.engine.stats.confirmed, 1)
        // Going back by hand afterwards does not turn it into an undone jump.
        bench.cursor = onA
        bench.run(yaw: atA, seconds: 4, hand: busy)
        XCTAssertEqual(bench.engine.stats.confirmed, 1)
        XCTAssertEqual(bench.engine.stats.undone, 0)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1)
    }

    func testAJumpTheEngineItselfReversedIsNeitherUndoneNorConfirmed() {
        var bench = Bench()
        _ = bench.jumpToB()
        // The user looks back; the engine takes the cursor back.
        bench.run(yaw: atA, seconds: 2)
        XCTAssertEqual(bench.engine.stats.jumps, 2)
        XCTAssertEqual(bench.engine.stats.undone, 0)
        XCTAssertEqual(bench.engine.stats.confirmed, 0)
        bench.run(yaw: atA, seconds: 3)
        XCTAssertEqual(bench.engine.stats.confirmed, 1, "only the second jump was kept")
    }

    func testADisplayThatWasMovedIsNotACrossing() {
        var bench = Bench()
        bench.run(yaw: atA, seconds: 0.5)
        // The two displays swap places: the same point now belongs to B.
        bench.layout = ScreenLayout(screens: [
            ScreenInfo(id: "B", name: "Right", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800)),
            ScreenInfo(id: "A", name: "Left", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
        ])
        bench.run(yaw: atA, seconds: 0.5)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 0)
        bench.cursor = onB
        bench.step(yaw: atA, hand: busy)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 1, "moving it afterwards is one")
    }

    func testAJumpIsNotJudgedAfterTheDisplaysChanged() {
        var bench = Bench()
        _ = bench.jumpToB()
        bench.run(yaw: atB, seconds: 1)
        // The left display is moved up a little. The cursor is still on B, but
        // whether it stays there no longer says anything about the jump.
        bench.layout.screens[0].frame.y = -100
        bench.run(yaw: atB, seconds: 4)
        XCTAssertEqual(bench.engine.stats, counts(jumps: 1))
    }

    func testAfterAResetTheCursorMayBeAnywhere() {
        var bench = Bench()
        bench.run(yaw: atA, seconds: 0.5)
        bench.engine.reset()
        bench.cursor = onB
        bench.run(yaw: atB, seconds: 0.5)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 0)
    }

    func testResetStatsStartsFromZero() {
        var bench = Bench()
        _ = bench.jumpToB()
        bench.step(yaw: atB)
        bench.cursor = onA
        bench.step(yaw: atA, hand: busy)
        XCTAssertEqual(bench.engine.stats, counts(jumps: 1, undone: 1, manualCrossings: 1))
        bench.engine.resetStats()
        XCTAssertEqual(bench.engine.stats, JumpStats())

        // A jump from before the reset is not counted as kept afterwards.
        bench = Bench()
        _ = bench.jumpToB()
        bench.engine.resetStats()
        bench.run(yaw: atB, seconds: 4)
        XCTAssertEqual(bench.engine.stats, JumpStats())
    }

    func testStatsSurviveJSON() throws {
        var stats = JumpStats()
        stats.jumps = 12
        stats.undone = 1
        stats.confirmed = 10
        stats.manualCrossings = 3
        let data = try JSONEncoder().encode(stats)
        XCTAssertEqual(try JSONDecoder().decode(JumpStats.self, from: data), stats)
    }
}

// What these tests are about: when a look was not followed and the user
// carries the cursor across by hand, the engine compares what the camera
// measures with what the calibration expects for the place the cursor was
// put. Two such corrections that agree move a shift that is applied to the
// measurements for every display; the calibration itself is never changed.
final class LearningTests: XCTestCase {
    func testTwoCorrectionsThatAgreeShiftTheWholeDesk() {
        let original = profile(for: twoScreens())
        var bench = Bench(profile: original)
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)

        // The first correction: the cursor is carried to the middle of B, where
        // the camera should measure a yaw of 0.3 and measures 0.4.
        XCTAssertEqual(bench.cross(to: onB), [], "one correction alone changes nothing")
        XCTAssertEqual(bench.engine.profile, original)

        // The second, on the other display, says the same: 0.1 too much.
        let learned = bench.cross(to: midA) { _ in (seenA, busy) }
        XCTAssertEqual(learned, [2.5], "in the step that ends the two seconds of gathering")

        let now = bench.engine.profile!
        XCTAssertEqual(now.model, original.model, "the calibration itself is never touched")
        XCTAssertFalse(now.model.targets.contains { $0.learned })
        XCTAssertEqual(now.layoutSignature, original.layoutSignature)
        XCTAssertEqual(now.quality, original.quality)
        // Three quarters of the way, and only in the measurement that was off.
        let shift = now.learnedShift!
        XCTAssertEqual(shift.count, GazeFeature.count)
        XCTAssertEqual(shift[0], 0.75 * lean, accuracy: 1e-3)
        XCTAssertEqual(shift[1], 0, accuracy: 1e-3)
        XCTAssertEqual(Array(shift[2...]), [0, 0, 0, 0], "measurements the calibration does not use stay out")

        // The shift belongs to the whole desk. The right edge of A is at yaw
        // -0.1; the camera now sees a look at it at 0.0, half-way to B, where
        // it used to belong to neither display.
        let before = original.model.classify([0, 0, 0, 0, 0, 0])!
        XCTAssertFalse(before.onScreen)
        XCTAssertEqual(before.separation, 0, accuracy: 1e-9)
        bench.run(yaw: 0, seconds: 1, hand: busy)
        let after = bench.step(yaw: 0, hand: busy).classification!
        XCTAssertEqual(after.best, "A")
        XCTAssertTrue(after.onScreen)
        XCTAssertEqual(after.bestDistance, 1.25, accuracy: 0.05)
        XCTAssertEqual(after.separation, 7.5, accuracy: 0.1)
    }

    func testTheLearnedProfileIsHandedOutOnlyInTheStepThatLearnedIt() {
        var bench = Bench.primed()
        bench.cursor = onB
        var handedOut: [CalibrationProfile] = []
        for _ in 0..<40 {
            if let p = bench.step(yaw: seenB, hand: busy).learnedProfile {
                handedOut.append(p)
                XCTAssertEqual(p, bench.engine.profile, "the engine uses it from now on")
            }
        }
        XCTAssertEqual(handedOut.count, 1)
        XCTAssertNotNil(handedOut.first?.learnedShift)
    }

    func testNothingIsLearnedWhenSwitchedOff() {
        var settings = LookLeapSettings()
        settings.learnFromMouse = false
        let original = profile(for: twoScreens())
        var bench = Bench.primed(settings: settings, profile: original)
        XCTAssertEqual(bench.cross(to: onB), [])
        XCTAssertEqual(bench.engine.profile, original)
        XCTAssertEqual(bench.engine.stats.manualCrossings, 3, "the statistics do not depend on the switch")
    }

    func testAShiftLearnedEarlierIsNotUsedWhileSwitchedOff() {
        var shifted = profile(for: twoScreens())
        shifted.learnedShift = [0.075, 0, 0, 0, 0, 0]
        var off = LookLeapSettings()
        off.learnFromMouse = false

        var with = Bench(settings: off, profile: shifted)
        var without = Bench(settings: off, profile: profile(for: twoScreens()))
        for yaw in [atA, 0.0, atB, 0.0, atA, seenB] {
            let a = with.run(yaw: yaw, seconds: 1)
            let b = without.run(yaw: yaw, seconds: 1)
            XCTAssertEqual(a.map { $0.classification }, b.map { $0.classification })
            XCTAssertEqual(a.map { $0.jump?.screenID }, b.map { $0.jump?.screenID })
        }
        XCTAssertEqual(with.engine.profile, shifted, "and it is kept for when the switch is turned on again")

        // Switched on, the same profile does shift the measurements.
        var on = Bench(profile: shifted)
        XCTAssertEqual(on.step(yaw: 0).classification?.best, "A")
        XCTAssertEqual(on.step(yaw: 0).classification?.onScreen, true)
    }

    func testSwitchingOffHalfWayDropsWhatWasGatheredAndWhatWasWaiting() {
        var bench = Bench.primed()
        bench.cursor = onB
        bench.run(yaw: seenB, seconds: 1.5, hand: busy)
        var settings = LookLeapSettings()
        settings.learnFromMouse = false
        bench.engine.update(settings: settings)
        bench.step(yaw: seenB, hand: busy)
        bench.engine.update(settings: LookLeapSettings())
        XCTAssertTrue(bench.run(yaw: seenB, seconds: 3, hand: busy).allSatisfy { $0.learnedProfile == nil })

        // The lesson heard before the switch was turned off is gone as well:
        // the next correction is a first one again, the one after it a second.
        bench.cursor = onA
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB), [])
        bench.cursor = onA
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
    }

    func testNothingIsLearnedWithoutACalibrationForTheseDisplays() {
        var elsewhere = twoScreens()
        elsewhere.screens[1].frame.y = 300
        let other = profile(for: elsewhere)
        var bench = Bench(profile: other)
        XCTAssertEqual(bench.step(yaw: seenB, hand: busy).status, .needsCalibration)
        XCTAssertEqual(bench.cross(to: onB), [])
        XCTAssertEqual(bench.cross(to: midA) { _ in (seenA, busy) }, [])
        XCTAssertEqual(bench.engine.profile, other)

        // A crossing made before the calibration was loaded does not count.
        bench = Bench(profile: nil)
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        bench.cursor = onB
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        bench.engine.update(profile: profile(for: twoScreens()))
        bench.run(yaw: seenB, seconds: 4, hand: busy)
        XCTAssertEqual(bench.cross(to: midA) { _ in (seenA, busy) }, [], "this is the first that counts")
    }

    func testMeasurementsCountFromHalfASecondToTwoAndAHalfSeconds() {
        // A face only before and after the two seconds: nothing to learn from.
        var bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (age < 0.5 || age > 2.5 ? seenB : nil, busy) }, [])

        // Both ends belong to the two seconds: these are five frames.
        bench = Bench.primed()
        let five = [0.5, 1.0, 1.5, 2.0, 2.5]
        XCTAssertEqual(bench.cross(to: onB) { age in (five.contains(age) ? seenB : nil, busy) }, [2.5])

        // One of the five just too early: four frames are too few.
        bench = Bench.primed()
        let four = [0.375, 1.0, 1.5, 2.0, 2.5]
        XCTAssertEqual(bench.cross(to: onB) { age in (four.contains(age) ? seenB : nil, busy) }, [])
    }

    func testFewerThanFiveFramesAreNotEnough() {
        var bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (age >= 1.0 && age < 1.5 ? seenB : nil, busy) }, [],
                       "four frames")
        bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (age >= 1.0 && age <= 1.5 ? seenB : nil, busy) }, [2.5],
                       "five frames")
    }

    func testTheHandsMustHaveBeenAtWorkInTheLastTwoSeconds() {
        func learned(_ hand: HandActivity) -> [Double] {
            var bench = Bench.primed()
            return bench.cross(to: onB) { _ in (seenB, hand) }
        }
        XCTAssertEqual(learned(HandActivity(secondsSinceMouseMove: 5)), [], "the mouse was let go long ago")
        XCTAssertEqual(learned(.idle), [])
        XCTAssertEqual(learned(HandActivity(secondsSinceMouseMove: 2.0)), [2.5])
        XCTAssertEqual(learned(HandActivity(secondsSinceMouseMove: 2.125)), [])
        XCTAssertEqual(learned(HandActivity(secondsSinceMouseMove: 60, secondsSinceKey: 0.3)), [2.5], "typing counts")

        // The hands rest during most of the two seconds: only four frames count.
        var bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, age < 1.0 ? busy : HandActivity(secondsSinceMouseMove: 9)) }, [])
    }

    func testLeavingTheDisplayAbandonsTheAttempt() {
        var bench = Bench.primed()
        let crossed = bench.t
        bench.cursor = onB
        bench.run(yaw: seenB, seconds: 1, hand: busy)
        // Back to A for half a second, then to B again.
        bench.cursor = onA
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        let crossedAgain = bench.t
        bench.cursor = onB
        var learnedAt: [Double] = []
        for _ in 0..<32 {
            let time = bench.t
            if bench.step(yaw: seenB, hand: busy).learnedProfile != nil { learnedAt.append(time) }
        }
        XCTAssertEqual(crossedAgain, crossed + 1.5)
        XCTAssertEqual(learnedAt, [crossedAgain + 2.5], "counted from the second crossing; nothing from the first")
    }

    func testTheCursorOnOneDisplayWhileWatchingTheOtherIsNotLearned() {
        let original = profile(for: twoScreens())
        var bench = Bench(profile: original)
        bench.run(yaw: atA, seconds: 0.5, hand: busy)
        // The mouse goes to B; the eyes stay on the film on A. However often
        // that happens and however alike the crossings are, it teaches nothing:
        // the camera is thirty units of noise from where the cursor was put,
        // and no change of posture is that large.
        for _ in 0..<4 {
            XCTAssertEqual(bench.cross(to: onB) { _ in (atA, busy) }, [])
            bench.cursor = onA
            bench.run(yaw: atA, seconds: 0.5, hand: busy)
        }
        XCTAssertEqual(bench.engine.profile, original)
    }

    func testCrossingsWithoutLookingTeachNothingEvenWhenTheEyesAreNearTheBorder() {
        // The eyes rest on the right edge of A (yaw -0.1) while the hand puts
        // the cursor just across the border, a twentieth into B, where a yaw of
        // 0.12 is expected. That is eleven units off: not too large to be a
        // change of posture. But the camera sees the user on A, not at B, and
        // such a lesson only ever supports a clear one. Alone, however often
        // it is repeated, it changes nothing.
        let original = profile(for: twoScreens())
        var bench = Bench(profile: original)
        let nearBorder = ScreenPoint(x: 1050, y: 400)
        bench.run(yaw: -0.1, seconds: 0.5, hand: busy)
        for _ in 0..<5 {
            XCTAssertEqual(bench.cross(to: nearBorder) { _ in (-0.1, busy) }, [])
            bench.cursor = onA
            bench.run(yaw: -0.1, seconds: 0.5, hand: busy)
        }
        XCTAssertEqual(bench.engine.profile, original)
    }

    func testALessonSeenOnTheOtherDisplaySupportsAClearOne() {
        // The same measurements as in the test before, but this time they are
        // true: the user sits 0.22 further to the left as the camera sees it,
        // and does look at the left edge of B. Then they carry the cursor to
        // the middle of A, and the camera sees them at A, 0.22 off. That is
        // clear, the earlier lesson agrees with it, and the shift is learned.
        var bench = Bench()
        let nearBorder = ScreenPoint(x: 1050, y: 400)
        bench.run(yaw: -0.1, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: nearBorder) { _ in (-0.1, busy) }, [])
        XCTAssertEqual(bench.cross(to: midA) { _ in (atA - 0.22, busy) }, [2.5])
        XCTAssertEqual(bench.shiftInUnits!, 0.75 * -11, accuracy: 0.05)
    }

    func testASmallDifferenceTeachesNothing() {
        // The camera measures within three units of noise of what the
        // calibration expects for the place of the cursor: the look was missed
        // for some other reason, and there is nothing to learn. Three units is
        // the margin within which a frame counts as "on" a display.
        func learned(off units: Double) -> [Double] {
            var bench = Bench()
            let yaw = atB + units * 0.02
            bench.run(yaw: yaw, seconds: 0.5, hand: busy)
            var all: [Double] = []
            for _ in 0..<3 {
                all += bench.cross(to: onB) { _ in (yaw, busy) }
                bench.cursor = onA
                bench.run(yaw: yaw, seconds: 0.5, hand: busy)
            }
            return all
        }
        XCTAssertEqual(learned(off: 0), [])
        XCTAssertEqual(learned(off: 2.9), [])
        XCTAssertEqual(learned(off: -2.9), [])
        XCTAssertEqual(learned(off: 3.1), [2.5], "at the second of the three corrections")
    }

    func testADifferenceLargerThanHalfADisplayIsNotBelieved() {
        // A display measures 25 units of noise from corner to corner. Half of
        // that is the most the engine will take for a change of posture.
        let model = simpleModel()
        XCTAssertEqual(model.span(of: model.regions[1]), 25, accuracy: 1e-9)
        func learned(off units: Double) -> [Double] {
            var bench = Bench()
            let yaw = atB + units * 0.02
            bench.run(yaw: yaw, seconds: 0.5, hand: busy)
            var all: [Double] = []
            for _ in 0..<3 {
                all += bench.cross(to: onB) { _ in (yaw, busy) }
                bench.cursor = onA
                bench.run(yaw: yaw, seconds: 0.5, hand: busy)
            }
            return all
        }
        XCTAssertEqual(learned(off: 12.4), [2.5])
        XCTAssertEqual(learned(off: 12.6), [])
    }

    func testTwoCorrectionsThatDisagreeChangeNothing() {
        // Five units too far right on B, then five units too far left on A:
        // whatever made these two looks miss, it was not one change of posture.
        var bench = Bench()
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB), [])
        XCTAssertEqual(bench.cross(to: midA) { _ in (atA - lean, busy) }, [])
        XCTAssertNil(bench.engine.profile?.learnedShift)
        // Each of the two is still waiting for one that agrees with it.
        XCTAssertEqual(bench.cross(to: onB), [2.5])
        XCTAssertEqual(bench.shiftInUnits!, 3.75, accuracy: 0.05)
    }

    func testAHeadThatWasTurningTeachesNothing() {
        // During the two seconds the head goes from B to A: the average is a
        // place between the displays that nobody looked at.
        var bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (age < 1.5 ? seenB : seenB - 0.1, busy) }, [])
        // The same frames held still are learned.
        bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB), [2.5])
    }

    func testGoingBackToTheCalibrationNeedsOnlyOneCorrection() {
        let original = profile(for: twoScreens())
        var bench = Bench.primed(profile: original)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
        XCTAssertNotNil(bench.engine.profile?.learnedShift)

        // Later the user sits as they did when the calibration was made. One
        // correction in which the camera measures just what the calibration
        // expects is enough: the shift is dropped, all of it, at once.
        bench.run(yaw: atB, seconds: 10, hand: busy)
        XCTAssertEqual(bench.cross(to: midA) { _ in (atA, busy) }, [2.5])
        XCTAssertEqual(bench.engine.profile, original, "exactly the calibration again")
    }

    func testTheShiftIsBounded() {
        // The user leans twelve units, and later twenty-one. Each correction
        // is believable by itself, but the shift stops at half a display.
        var bench = Bench()
        var posture = 0.24
        bench.run(yaw: atB + posture, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB) { _ in (atB + posture, busy) }, [])
        XCTAssertEqual(bench.cross(to: midA) { _ in (atA + posture, busy) }, [2.5])
        XCTAssertEqual(bench.shiftInUnits!, 9, accuracy: 0.05)

        posture = 0.42
        bench.run(yaw: atA + posture, seconds: 10, hand: busy)
        XCTAssertEqual(bench.cross(to: onB) { _ in (atB + posture, busy) }, [])
        XCTAssertEqual(bench.cross(to: midA) { _ in (atA + posture, busy) }, [2.5])
        XCTAssertEqual(bench.shiftInUnits!, 12.5, accuracy: 1e-9)
    }

    func testANewCalibrationStartsWithNothingLearned() {
        let original = profile(for: twoScreens())
        var bench = Bench.primed(profile: original)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
        XCTAssertNotNil(bench.engine.profile?.learnedShift)

        // "Calibrate" makes a new profile and hands it to the engine.
        let fresh = profile(for: twoScreens())
        XCTAssertNil(fresh.learnedShift)
        bench.engine.update(profile: fresh)
        XCTAssertEqual(bench.engine.profile, original)
        XCTAssertEqual(bench.step(yaw: 0, hand: busy).classification?.onScreen, false, "no shift is applied")

        // A lesson that was waiting belongs to the calibration before.
        bench = Bench.primed(profile: original)
        bench.engine.update(profile: fresh)
        XCTAssertEqual(bench.cross(to: onB), [], "the first for the new calibration")
        bench.cursor = onA
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
    }

    func testAtMostThirtyLearnedDotsPerDisplayAndTheOldestGoFirst() {
        // The engine no longer adds dots to a calibration, but profiles saved
        // by earlier versions contain them and the model still keeps this rule.
        var model = simpleModel()
        // Thirty learned dots on B, marked by their height on the screen, and one on A.
        for i in 0..<30 {
            let v = Double(i) / 100
            model = model.adding(learnedDot: seen("B", u: 0.5, v: v), screenID: "B", u: 0.5, v: v)!
        }
        model = model.adding(learnedDot: seen("A", u: 0.5, v: 0.5), screenID: "A", u: 0.5, v: 0.5)!
        XCTAssertEqual(model.targets.count, 41)
        model = model.adding(learnedDot: seen("B", u: 0.5, v: 0.5), screenID: "B", u: 0.5, v: 0.5)!

        let targets = model.targets
        XCTAssertEqual(targets.count, 41)
        XCTAssertEqual(targets.filter { !$0.learned }.count, 10, "calibration dots are never dropped")
        let learnedOnB = targets.filter { $0.learned && $0.screenID == "B" }
        XCTAssertEqual(learnedOnB.count, 30)
        XCTAssertEqual(learnedOnB.first?.v, 0.01, "the oldest, at height 0.00, has gone")
        XCTAssertEqual(learnedOnB.last?.v, 0.5, "the newest is last")
        XCTAssertEqual(targets.filter { $0.learned && $0.screenID == "A" }.count, 1, "other displays keep theirs")
    }

    func testAProfileWithDotsLearnedByAnEarlierVersionIsLeftAsItIs() {
        // Such a profile still works, and the engine neither adds to its dots
        // nor removes them: only a new calibration does away with them.
        let model = simpleModel().adding(learnedDot: seen("B", u: 0.5, v: 0.5), screenID: "B", u: 0.5, v: 0.5)!
        let old = profile(for: twoScreens(), model: model)
        var bench = Bench.primed(profile: old)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
        XCTAssertEqual(bench.engine.profile?.model, model)
        XCTAssertNotNil(bench.engine.profile?.learnedShift)
    }

    func testADotThatCannotBeFittedGivesNoModel() {
        // A damaged profile: the dots of B are missing, so after one more dot
        // on A all dots sit on one display and nothing can be fitted to them.
        var model = simpleModel()
        model.targets.removeAll { $0.screenID == "B" }
        XCTAssertNil(model.adding(learnedDot: seen("A", u: 0.5, v: 0.5), screenID: "A", u: 0.5, v: 0.5))
    }

    func testADisplayWithoutAPatchTeachesNothing() {
        // One dot per display (a quick calibration): the model knows where the
        // middle of each display is, but not what the camera should measure
        // for any other place on it. There is nothing to compare a correction with.
        let targets = ["A", "B"].map {
            TargetStats(screenID: $0, u: 0.5, v: 0.5, mean: seen($0, u: 0.5, v: 0.5),
                        variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20)
        }
        let quick = profile(for: twoScreens(), model: GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!)
        var bench = Bench(profile: quick)
        bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        for _ in 0..<3 {
            XCTAssertEqual(bench.cross(to: onB), [])
            bench.cursor = onA
            bench.run(yaw: seenB, seconds: 0.5, hand: busy)
        }
        XCTAssertEqual(bench.engine.profile, quick)
    }

    func testAMeasurementTheCalibrationLeftOutStaysOut() {
        // Head pose in coarse steps: the calibration uses the nose only.
        var desk = Desk.twoSideBySide
        desk.poseStep = 0.6
        var rng = SeededRNG(seed: 11)
        guard case .success(let fit) = DeskSimulator.calibrate(desk: desk, rng: &rng) else {
            return XCTFail("calibration failed")
        }
        var model = fit.model
        XCTAssertFalse(model.activeFeatures.contains(GazeFeature.yaw.rawValue))
        // Learned dots must not water down "most dots never wobbled" until the
        // stepped pose counts as a real measurement again.
        for _ in 0..<12 {
            model = model.adding(learnedDot: model.targets[0].mean, screenID: model.targets[0].screenID, u: 0.5, v: 0.5)!
        }
        XCTAssertEqual(model.activeFeatures, fit.model.activeFeatures)
        XCTAssertEqual(model.featureSetName, fit.model.featureSetName)
        XCTAssertEqual(model.scale, fit.model.scale)
    }

    func testNothingIsLearnedWithinThreeSecondsOfAJump() {
        // One lesson is waiting. The engine jumps to B; the user takes the
        // cursor back to A by hand `after` seconds later and works there.
        func learned(after: Double) -> ([Double], JumpStats) {
            var bench = Bench.primed()
            bench.run(yaw: atA, seconds: 1.5)
            let jumped = bench.jumpToB()
            bench.run(yaw: atB, seconds: jumped + after - bench.t)
            let ages = bench.cross(to: midA) { _ in (seenA, busy) }
            return (ages, bench.engine.stats)
        }
        XCTAssertEqual(learned(after: 1).0, [])
        XCTAssertEqual(learned(after: 1).1.undone, 1)
        XCTAssertEqual(learned(after: 3).0, [], "three seconds exactly is still too soon")
        XCTAssertEqual(learned(after: 3.125).0, [2.5])
        XCTAssertEqual(learned(after: 3.125).1.undone, 0)
    }

    func testAJumpEndsTheGatheringAndWhatWasGatheredStillCounts() {
        // After a change of posture the cursor is often taken away again
        // before the two seconds are up. Five frames had been gathered by then.
        var bench = Bench.primed()
        bench.cursor = onB
        bench.run(yaw: seenB, seconds: 1.125, hand: busy)
        // The user lets go of the mouse and looks back at A: the engine jumps.
        let outputs = bench.run(yaw: seenA, seconds: 4)
        XCTAssertEqual(bench.engine.stats.jumps, 1)
        let learned = outputs.filter { $0.learnedProfile != nil }
        XCTAssertEqual(learned.count, 1)
        XCTAssertEqual(learned.first?.jump?.screenID, "A", "in the step of the jump")

        // Four frames are too few, as always.
        bench = Bench.primed()
        bench.cursor = onB
        bench.run(yaw: seenB, seconds: 1, hand: busy)
        XCTAssertTrue(bench.run(yaw: seenA, seconds: 4).allSatisfy { $0.learnedProfile == nil })
        XCTAssertEqual(bench.engine.stats.jumps, 1)
    }

    func testNothingIsLearnedWhileAMouseButtonIsDown() {
        let drag = HandActivity(secondsSinceMouseMove: 0.5, mouseButtonDown: true)

        // Something is dragged across: no attempt starts.
        var bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, age == 0 ? drag : busy) }, [])

        // Frames with the button down are left out. The button is up at the
        // crossing, for four frames of the two seconds and at the end: too few.
        bench = Bench.primed()
        let four = [0, 1.0, 1.125, 1.25, 2.5]
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, four.contains(age) ? busy : drag) }, [])
        // One frame more with the button up is enough.
        bench = Bench.primed()
        let five = four + [1.375]
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, five.contains(age) ? busy : drag) }, [2.5])

        // The button is down at the moment of deciding.
        bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, age == 2.5 ? drag : busy) }, [])

        // A click in between costs one frame and nothing else.
        bench = Bench.primed()
        XCTAssertEqual(bench.cross(to: onB) { age in (seenB, age == 1.0 ? drag : busy) }, [2.5])
    }

    func testAtMostOneChangeInTenSeconds() {
        // The shift has just been changed. The user leans further, to twice
        // as much. A correction that ends `gap` seconds after the change is
        // followed by another one: do the two together change the shift?
        func second(gap: Double) -> [Double] {
            var bench = Bench.primed()
            XCTAssertEqual(bench.cross(to: onB, seconds: 2.5), [2.5])
            let first = bench.t - Bench.tick
            bench.run(yaw: seenB + lean, seconds: first + gap - 2.5 - bench.t, hand: busy)
            XCTAssertEqual(bench.cross(to: midA, seconds: 2.5) { _ in (seenA + lean, busy) }, [])
            XCTAssertEqual(bench.t - Bench.tick, first + gap)
            return bench.cross(to: onB) { _ in (seenB + lean, busy) }
        }
        XCTAssertEqual(second(gap: 4), [], "the correction came too soon and was not even heard")
        XCTAssertEqual(second(gap: 9.875), [])
        XCTAssertEqual(second(gap: 10), [2.5])
    }

    func testProfilesSavedBeforeLearningStillLoad() throws {
        let old = #"{"screenID":"A","u":0.5,"v":0.5,"mean":[0,0,0,0,0,0],"variance":[0,0,0,0,0,0],"count":20}"#
        XCTAssertFalse(try JSONDecoder().decode(TargetStats.self, from: Data(old.utf8)).learned)

        // A whole model with the mark removed from every dot, as an older version wrote it.
        let model = simpleModel()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as! [String: Any]
        json["targets"] = (json["targets"] as! [[String: Any]]).map { dot -> [String: Any] in
            var dot = dot
            XCTAssertNotNil(dot.removeValue(forKey: "learned"))
            return dot
        }
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try JSONDecoder().decode(GazeModel.self, from: data), model)

        // And the mark survives a round trip.
        let learned = model.adding(learnedDot: seen("B", u: 0.5, v: 0.5), screenID: "B", u: 0.5, v: 0.5)!
        let back = try JSONDecoder().decode(GazeModel.self, from: JSONEncoder().encode(learned))
        XCTAssertEqual(back, learned)
        XCTAssertEqual(back.targets.map { $0.learned }, Array(repeating: false, count: 10) + [true])
    }

    func testTheLearnedShiftIsSavedWithTheProfileAndOptionalWhenReading() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // A profile in which nothing was learned is written exactly as before:
        // without the key. That is also what every older file looks like.
        let plain = profile(for: twoScreens())
        let written = try JSONSerialization.jsonObject(with: encoder.encode(plain)) as! [String: Any]
        XCTAssertNil(written["learnedShift"])
        XCTAssertEqual(Set(written.keys), ["version", "layoutSignature", "cameraID", "createdAt", "model", "quality"])
        XCTAssertEqual(try decoder.decode(CalibrationProfile.self, from: encoder.encode(plain)), plain)

        // What was learned survives the file, in the profile and in the stored state.
        var bench = Bench.primed(profile: plain)
        XCTAssertEqual(bench.cross(to: onB), [2.5])
        let learned = bench.engine.profile!
        XCTAssertEqual(try decoder.decode(CalibrationProfile.self, from: encoder.encode(learned)), learned)
        var state = StoredState()
        state.save(learned)
        let back = try decoder.decode(StoredState.self, from: encoder.encode(state))
        XCTAssertEqual(back.profiles[learned.key]?.learnedShift, learned.learnedShift)
    }

    func testTheSettingIsOnByDefaultAndReadTolerantly() throws {
        func decode(_ json: String) throws -> LookLeapSettings {
            try JSONDecoder().decode(LookLeapSettings.self, from: Data(json.utf8))
        }
        XCTAssertTrue(LookLeapSettings().learnFromMouse)
        XCTAssertTrue(try decode("{}").learnFromMouse)
        XCTAssertFalse(try decode(#"{"learnFromMouse": false}"#).learnFromMouse)
        XCTAssertTrue(try decode(#"{"learnFromMouse": "no"}"#).learnFromMouse, "a bad value falls back to the default")
        var off = LookLeapSettings()
        off.learnFromMouse = false
        XCTAssertEqual(try JSONDecoder().decode(LookLeapSettings.self, from: JSONEncoder().encode(off)), off)
    }

    func testWithoutCrossingsByHandTheSwitchChangesNothing() {
        var off = LookLeapSettings()
        off.learnFromMouse = false
        var a = Bench()
        var b = Bench(settings: off)
        for yaw in [atA, atB, atB, atA, 0.0, atB, atA] {
            XCTAssertEqual(a.run(yaw: yaw, seconds: 1.5), b.run(yaw: yaw, seconds: 1.5))
        }
        XCTAssertGreaterThan(a.engine.stats.jumps, 2)
        XCTAssertEqual(a.engine.stats, b.engine.stats)
        XCTAssertEqual(a.engine.profile, b.engine.profile)
    }
}
