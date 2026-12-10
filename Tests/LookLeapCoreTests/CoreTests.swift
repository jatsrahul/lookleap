import XCTest
@testable import LookLeapCore

private func twoScreens() -> ScreenLayout {
    ScreenLayout(screens: [
        ScreenInfo(id: "A", name: "Left", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800), isMain: true),
        ScreenInfo(id: "B", name: "Right", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
    ])
}

/// Two screens side by side as a camera would see them: yaw runs from -0.5 to
/// -0.1 across the left screen and from 0.1 to 0.5 across the right one (the
/// gap is the bezel), pitch from 0.15 at the top to -0.15 at the bottom.
/// The noise is 0.02 in both, so one noise unit is 0.02.
private func simpleModel() -> GazeModel {
    var targets: [TargetStats] = []
    for (id, yaw0) in [("A", -0.5), ("B", 0.1)] {
        for o in CalibrationPlan.standardOffsets {
            targets.append(TargetStats(
                screenID: id, u: o.u, v: o.v,
                mean: [yaw0 + 0.4 * o.u, 0.15 - 0.3 * o.v, 0, 0, 0, 0],
                variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20
            ))
        }
    }
    return GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!
}

private func looking(at id: String, separation: Double = 8, onScreen: Bool = true,
                     away: Bool = false) -> Classification {
    Classification(best: id, bestDistance: 0.5, second: id == "A" ? "B" : "A",
                   secondDistance: 0.5 + separation, separation: separation,
                   onScreen: onScreen, away: away)
}

final class GeometryTests: XCTestCase {
    func testSharedEdgeBelongsToOneScreen() {
        let layout = twoScreens()
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 999.9, y: 10))?.id, "A")
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 1000, y: 10))?.id, "B")
    }

    func testPointInAGapGoesToTheNearestScreen() {
        let layout = twoScreens()
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 2500, y: 900))?.id, "B")
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: -40, y: -40))?.id, "A")
    }

    func testSignatureIgnoresOrderButNotArrangement() {
        let layout = twoScreens()
        let reversed = ScreenLayout(screens: layout.screens.reversed())
        XCTAssertEqual(layout.signature, reversed.signature)
        var moved = layout
        moved.screens[1].frame.y = 200
        XCTAssertNotEqual(layout.signature, moved.signature)
    }

    func testNegativeCoordinatesForAScreenLeftOfThePrimary() {
        let layout = ScreenLayout(screens: [
            ScreenInfo(id: "P", name: "Primary", frame: ScreenRect(x: 0, y: 0, width: 1440, height: 900)),
            ScreenInfo(id: "L", name: "Left", frame: ScreenRect(x: -1920, y: -200, width: 1920, height: 1080)),
        ])
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: -1, y: 0))?.id, "L")
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 0, y: 0))?.id, "P")
    }

    func testClampKeepsThePointInside() {
        let r = ScreenRect(x: 100, y: 100, width: 200, height: 100)
        let p = r.clamped(ScreenPoint(x: 5000, y: -5000), inset: 6)
        XCTAssertTrue(r.contains(p))
        XCTAssertEqual(p.x, 293)
        XCTAssertEqual(p.y, 106)
    }
}

final class OneEuroFilterTests: XCTestCase {
    func testSmoothsJitterAndFollowsATurn() {
        var rng = SeededRNG(seed: 7)
        var filter = OneEuroFilter()
        var rawError = 0.0
        var filteredError = 0.0
        var t = 0.0
        for _ in 0..<400 {
            t += 0.05
            let raw = 0.2 + 0.03 * rng.normal()
            let out = filter.filter(raw, at: t)
            rawError += (raw - 0.2) * (raw - 0.2)
            filteredError += (out - 0.2) * (out - 0.2)
        }
        XCTAssertLessThan(filteredError, rawError * 0.5, "a resting signal should come out calmer")

        var step = OneEuroFilter()
        _ = step.filter(0, at: 0)
        var value = 0.0
        var time = 0.0
        while time < 0.3 {
            time += 0.05
            value = step.filter(0.6, at: time)
        }
        XCTAssertGreaterThan(value, 0.45, "a deliberate turn should be through within 0.3 s")
    }

    func testALongGapStartsAfresh() {
        var filter = OneEuroFilter()
        _ = filter.filter(1.0, at: 0)
        XCTAssertEqual(filter.filter(5.0, at: 10), 5.0)
    }
}

final class CalibrationTests: XCTestCase {
    func testPlanWalksLeftToRightWithFiveDotsPerScreen() {
        let points = CalibrationPlan.points(for: twoScreens())
        XCTAssertEqual(points.count, 10)
        XCTAssertEqual(points.prefix(5).map { $0.screenID }, Array(repeating: "A", count: 5))
        XCTAssertEqual(points[0].u, 0.5)
        XCTAssertEqual(CalibrationPlan.points(for: twoScreens(), quick: true).count, 2)
    }

    func testSummaryIgnoresABlink() {
        var samples = (0..<20).map { i in [0.10 + 0.001 * Double(i % 3), 0, 0, 0, 0, 0] }
        samples.append([2.5, 0, 0, 0, 0, 0])
        let point = CalibrationPoint(screenID: "A", u: 0.5, v: 0.5)
        let stats = TargetStats.summarise(point: point, samples: samples)!
        XCTAssertEqual(stats.count, 20)
        XCTAssertEqual(stats.mean[0], 0.101, accuracy: 0.002)
    }

    func testTrainingNeedsEveryDot() {
        let points = CalibrationPlan.points(for: twoScreens(), quick: true)
        var recorder = CalibrationRecorder(points: points)
        for i in 0..<10 {
            recorder.add(FaceSample(time: Double(i), features: [0.1, 0, 0, 0, 0, 0]), toPoint: 0)
        }
        guard case .failure(let error) = GazeModel.train(recorder: recorder) else {
            return XCTFail("expected a failure")
        }
        XCTAssertEqual(error, .notEnoughSamples(pointIndex: 1))
    }

    func testTrainingRejectsScreensThatLookAlike() {
        var rng = SeededRNG(seed: 3)
        let points = CalibrationPlan.points(for: twoScreens(), quick: true)
        var recorder = CalibrationRecorder(points: points)
        for index in 0..<2 {
            for i in 0..<20 {
                let f = (0..<GazeFeature.count).map { _ in 0.02 * rng.normal() }
                recorder.add(FaceSample(time: Double(i), features: f), toPoint: index)
            }
        }
        guard case .failure(let error) = GazeModel.train(recorder: recorder) else {
            return XCTFail("expected a failure")
        }
        XCTAssertEqual(error, .screensLookTheSame)
    }

    func testNonFiniteSamplesAreIgnored() {
        var recorder = CalibrationRecorder(points: CalibrationPlan.points(for: twoScreens(), quick: true))
        recorder.add(FaceSample(time: 0, features: [.nan, 0, 0, 0, 0, 0]), toPoint: 0)
        XCTAssertEqual(recorder.count(forPoint: 0), 0)
    }

    func testGrades() {
        XCTAssertEqual(CalibrationGrade(accuracy: 0.99), .excellent)
        XCTAssertEqual(CalibrationGrade(accuracy: 0.93), .good)
        XCTAssertEqual(CalibrationGrade(accuracy: 0.80), .fair)
        XCTAssertEqual(CalibrationGrade(accuracy: 0.50), .poor)
    }
}

final class GazeModelTests: XCTestCase {
    func testTheMiddleOfAScreenIsClearlyThatScreen() {
        let model = simpleModel()
        let left = model.classify([-0.3, 0, 0, 0, 0, 0])!
        XCTAssertEqual(left.best, "A")
        XCTAssertEqual(left.bestDistance, 0, accuracy: 1e-6)
        XCTAssertTrue(left.onScreen)
        XCTAssertFalse(left.away)
        XCTAssertEqual(left.separation, 20, accuracy: 1e-6, "0.4 of yaw to the other screen is 20 noise units")
    }

    func testCornersAndEdgesBelongToTheScreen() {
        let model = simpleModel()
        // Top-left corner of the right screen, well outside its calibration dots.
        let corner = model.classify([0.1, 0.15, 0, 0, 0, 0])!
        XCTAssertEqual(corner.best, "B")
        XCTAssertEqual(corner.bestDistance, 0, accuracy: 1e-6)
        XCTAssertTrue(corner.onScreen)
    }

    func testDistanceGrowsWithTheOvershoot() {
        let model = simpleModel()
        // 0.1 of yaw past the right edge of B and 0.06 of pitch above its top edge.
        let c = model.classify([0.6, 0.21, 0, 0, 0, 0])!
        XCTAssertEqual(c.best, "B")
        XCTAssertEqual(c.bestDistance, (25.0 + 9.0).squareRoot(), accuracy: 1e-6)
    }

    func testTheBezelIsNobodys() {
        let model = simpleModel()
        let seam = model.classify([0.0, 0, 0, 0, 0, 0])!
        XCTAssertEqual(seam.separation, 0, accuracy: 1e-6)
        XCTAssertFalse(seam.onScreen)
    }

    func testFarFromEveryScreenCountsAsAway() {
        let model = simpleModel()
        let phone = model.classify([0, -1.0, 0, 0, 0, 0])!
        XCTAssertTrue(phone.away)
        XCTAssertFalse(phone.onScreen)
        let door = model.classify([1.6, 0, 0, 0, 0, 0])!
        XCTAssertTrue(door.away)
        // Just below the bottom edge: off the screen, but not "away".
        let keyboard = model.classify([-0.3, -0.25, 0, 0, 0, 0])!
        XCTAssertFalse(keyboard.onScreen)
        XCTAssertFalse(keyboard.away)
    }

    func testFitNeedsTwoScreens() {
        let a = TargetStats(screenID: "A", u: 0.5, v: 0.5, mean: [0, 0, 0, 0, 0, 0],
                            variance: [0, 0, 0, 0, 0, 0], count: 10)
        XCTAssertNil(GazeModel.fit(targets: [a], featureSet: FeatureSet.candidates[0]))
    }

    func testFeaturesWithoutSignalAreLeftOut() {
        let model = simpleModel()
        XCTAssertEqual(model.activeFeatures, [GazeFeature.yaw.rawValue, GazeFeature.pitch.rawValue])
        // A wild value in an unused feature must not change the answer.
        let c = model.classify([-0.3, 0, 9, 9, 9, 9])!
        XCTAssertEqual(c.best, "A")
        XCTAssertEqual(c.bestDistance, 0, accuracy: 1e-6)
    }

    func testOneDotPerScreenFallsBackToNearestDot() {
        let a = TargetStats(screenID: "A", u: 0.5, v: 0.5, mean: [-0.3, 0, 0, 0, 0, 0],
                            variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20)
        let b = TargetStats(screenID: "B", u: 0.5, v: 0.5, mean: [0.3, 0, 0, 0, 0, 0],
                            variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20)
        let model = GazeModel.fit(targets: [a, b], featureSet: FeatureSet.candidates[0])!
        XCTAssertFalse(model.regions[0].isPatch)
        XCTAssertEqual(model.classify([-0.25, 0, 0, 0, 0, 0])!.best, "A")
        XCTAssertEqual(model.classify([0.25, 0, 0, 0, 0, 0])!.best, "B")
    }

    func testDotsOnOneLineFallBackToNearestDot() {
        XCTAssertNil(solve3([[1, 2, 3], [2, 4, 6], [1, 1, 1]], [1, 2, 3]))
        var targets: [TargetStats] = []
        for (id, yaw0) in [("A", -0.5), ("B", 0.1)] {
            for u in [0.2, 0.5, 0.8] {
                targets.append(TargetStats(screenID: id, u: u, v: 0.5, mean: [yaw0 + 0.4 * u, 0, 0, 0, 0, 0],
                                           variance: [0.0004, 0, 0, 0, 0, 0], count: 20))
            }
        }
        let model = GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!
        XCTAssertFalse(model.regions[0].isPatch)
        XCTAssertEqual(model.classify([-0.3, 0, 0, 0, 0, 0])!.best, "A")
    }

    func testModelSurvivesJSON() throws {
        let model = simpleModel()
        let data = try JSONEncoder().encode(model)
        XCTAssertEqual(try JSONDecoder().decode(GazeModel.self, from: data), model)
    }

    func testAPoseThatComesInStepsIsLeftOut() {
        var desk = Desk.twoSideBySide
        desk.poseStep = 0.6
        var rng = SeededRNG(seed: 11)
        guard case .success(let fit) = DeskSimulator.calibrate(desk: desk, rng: &rng) else {
            return XCTFail("calibration failed")
        }
        XCTAssertFalse(fit.model.activeFeatures.contains(GazeFeature.yaw.rawValue))
        XCTAssertFalse(fit.model.activeFeatures.contains(GazeFeature.pitch.rawValue))
        XCTAssertTrue(fit.model.activeFeatures.contains(GazeFeature.noseX.rawValue))
        XCTAssertGreaterThanOrEqual(fit.quality.accuracy, 0.9)
    }

    func testCalibrationLeavesOutEyesThatAreAllNoise() {
        var desk = Desk.twoSideBySide
        desk.noise.eyeX = 0.4
        desk.noise.eyeY = 0.4
        var rng = SeededRNG(seed: 5)
        guard case .success(let fit) = DeskSimulator.calibrate(desk: desk, rng: &rng) else {
            return XCTFail("calibration failed")
        }
        XCTAssertFalse(fit.quality.featureSet.contains("eyes"), "chose \(fit.quality.featureSet)")
    }
}

final class SwitchDeciderTests: XCTestCase {
    func testALookMustLastTheDwell() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.2))
        XCTAssertEqual(d.step(now: 0.00, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .hold(.dwelling))
        XCTAssertEqual(d.step(now: 0.10, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .hold(.dwelling))
        XCTAssertEqual(d.dwellProgress(now: 0.10), 0.5, accuracy: 1e-9)
        XCTAssertEqual(d.step(now: 0.20, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .jump(to: "B"))
    }

    func testAShortGlanceDoesNothing() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.2))
        _ = d.step(now: 0.00, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        _ = d.step(now: 0.08, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        XCTAssertEqual(d.step(now: 0.13, classification: looking(at: "A"), cursorScreenID: "A", activity: .idle), .hold(.alreadyThere))
        XCTAssertNil(d.pendingScreen)
        // Looking over again starts a new dwell.
        XCTAssertEqual(d.step(now: 0.25, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .hold(.dwelling))
    }

    func testTheBezelIsIgnored() {
        var d = SwitchDecider()
        for i in 0..<20 {
            let r = d.step(now: Double(i) * 0.05, classification: looking(at: "B", separation: 0.5),
                           cursorScreenID: "A", activity: .idle)
            XCTAssertEqual(r, .hold(.uncertain))
        }
    }

    func testABlinkDoesNotRestartTheDwell() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.2, gapTolerance: 0.25))
        _ = d.step(now: 0.00, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        XCTAssertEqual(d.step(now: 0.10, classification: nil, cursorScreenID: "A", activity: .idle), .hold(.noFace))
        XCTAssertEqual(d.step(now: 0.22, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .jump(to: "B"))
    }

    func testALongGapForgetsTheLook() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.2, gapTolerance: 0.25))
        _ = d.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        _ = d.step(now: 0.5, classification: nil, cursorScreenID: "A", activity: .idle)
        XCTAssertNil(d.pendingScreen)
        XCTAssertEqual(d.step(now: 0.55, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .hold(.dwelling))
    }

    func testLookingAwayNeverJumps() {
        var d = SwitchDecider()
        for i in 0..<40 {
            let r = d.step(now: Double(i) * 0.05, classification: looking(at: "B", away: true),
                           cursorScreenID: "A", activity: .idle)
            XCTAssertEqual(r, .hold(.lookingAway))
        }
        var relaxed = SwitchDecider(config: SwitchConfig(dwell: 0.1, respectLookAway: false))
        _ = relaxed.step(now: 0, classification: looking(at: "B", away: true), cursorScreenID: "A", activity: .idle)
        XCTAssertEqual(
            relaxed.step(now: 0.1, classification: looking(at: "B", away: true), cursorScreenID: "A", activity: .idle),
            .jump(to: "B")
        )
    }

    func testTheMouseAlwaysWins() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.1, mouseGrace: 1.0))
        let busy = HandActivity(secondsSinceMouseMove: 0.3)
        _ = d.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: busy)
        XCTAssertEqual(d.step(now: 0.2, classification: looking(at: "B"), cursorScreenID: "A", activity: busy), .hold(.mouseInUse))
        // Still looking once the hand has let go: the jump follows.
        XCTAssertEqual(
            d.step(now: 1.4, classification: looking(at: "B"), cursorScreenID: "A",
                   activity: HandActivity(secondsSinceMouseMove: 1.2)),
            .jump(to: "B")
        )
    }

    func testNoJumpDuringADrag() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.1))
        let dragging = HandActivity(mouseButtonDown: true)
        _ = d.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: dragging)
        XCTAssertEqual(d.step(now: 0.3, classification: looking(at: "B"), cursorScreenID: "A", activity: dragging), .hold(.dragging))
    }

    func testTypingGraceOnlyWhenAskedFor() {
        let typing = HandActivity(secondsSinceKey: 0.5)
        var off = SwitchDecider(config: SwitchConfig(dwell: 0.1, typingGrace: 0))
        _ = off.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: typing)
        XCTAssertEqual(off.step(now: 0.1, classification: looking(at: "B"), cursorScreenID: "A", activity: typing), .jump(to: "B"))
        var on = SwitchDecider(config: SwitchConfig(dwell: 0.1, typingGrace: 2.0))
        _ = on.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: typing)
        XCTAssertEqual(on.step(now: 0.1, classification: looking(at: "B"), cursorScreenID: "A", activity: typing), .hold(.typing))
    }

    func testCooldownStopsPingPong() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.1, cooldown: 0.6))
        _ = d.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        XCTAssertEqual(d.step(now: 0.1, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .jump(to: "B"))
        _ = d.step(now: 0.15, classification: looking(at: "A"), cursorScreenID: "B", activity: .idle)
        XCTAssertEqual(d.step(now: 0.3, classification: looking(at: "A"), cursorScreenID: "B", activity: .idle), .hold(.coolingDown))
        XCTAssertEqual(d.step(now: 0.75, classification: looking(at: "A"), cursorScreenID: "B", activity: .idle), .jump(to: "A"))
    }

    func testCarryingOnToAThirdScreenIsNotDelayed() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.1, cooldown: 0.6))
        _ = d.step(now: 0.0, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        XCTAssertEqual(d.step(now: 0.1, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle), .jump(to: "B"))
        let c = Classification(best: "C", bestDistance: 0.5, second: "B", secondDistance: 9,
                               separation: 8.5, onScreen: true, away: false)
        _ = d.step(now: 0.15, classification: c, cursorScreenID: "B", activity: .idle)
        XCTAssertEqual(d.step(now: 0.25, classification: c, cursorScreenID: "B", activity: .idle), .jump(to: "C"))
    }

    func testOffScreenFramesNeverSupportAJump() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.1))
        for i in 0..<20 {
            let r = d.step(now: Double(i) * 0.05, classification: looking(at: "B", onScreen: false),
                           cursorScreenID: "A", activity: .idle)
            XCTAssertEqual(r, .hold(.uncertain))
        }
    }

    func testChangingTargetRestartsTheDwell() {
        var d = SwitchDecider(config: SwitchConfig(dwell: 0.2))
        _ = d.step(now: 0.00, classification: looking(at: "B"), cursorScreenID: "A", activity: .idle)
        let c = Classification(best: "C", bestDistance: 0.5, second: "B", secondDistance: 9,
                               separation: 8.5, onScreen: true, away: false)
        XCTAssertEqual(d.step(now: 0.15, classification: c, cursorScreenID: "A", activity: .idle), .hold(.dwelling))
        XCTAssertEqual(d.step(now: 0.30, classification: c, cursorScreenID: "A", activity: .idle), .hold(.dwelling))
        XCTAssertEqual(d.step(now: 0.36, classification: c, cursorScreenID: "A", activity: .idle), .jump(to: "C"))
    }
}

final class CursorMemoryTests: XCTestCase {
    func testReturnsToTheLastPositionOnEachScreen() {
        let layout = twoScreens()
        var memory = CursorMemory()
        memory.note(cursor: ScreenPoint(x: 250, y: 600), in: layout)
        memory.note(cursor: ScreenPoint(x: 1700, y: 100), in: layout)
        XCTAssertEqual(memory.landingPoint(on: layout.screens[0], mode: .lastPosition), ScreenPoint(x: 250, y: 600))
        XCTAssertEqual(memory.landingPoint(on: layout.screens[1], mode: .lastPosition), ScreenPoint(x: 1700, y: 100))
        XCTAssertEqual(memory.landingPoint(on: layout.screens[0], mode: .center), ScreenPoint(x: 500, y: 400))
    }

    func testFirstVisitLandsInTheCentre() {
        let layout = twoScreens()
        let memory = CursorMemory()
        XCTAssertEqual(memory.landingPoint(on: layout.screens[1], mode: .lastPosition), ScreenPoint(x: 1500, y: 400))
    }

    func testAnEdgePositionIsPulledInside() {
        let layout = twoScreens()
        var memory = CursorMemory()
        memory.note(cursor: ScreenPoint(x: 0, y: 0), in: layout)
        let p = memory.landingPoint(on: layout.screens[0], mode: .lastPosition)
        XCTAssertEqual(p, ScreenPoint(x: 6, y: 6))
    }

    func testPositionFollowsAScreenThatMoved() {
        var layout = twoScreens()
        var memory = CursorMemory()
        memory.note(cursor: ScreenPoint(x: 1500, y: 400), in: layout)
        layout.screens[1].frame = ScreenRect(x: -1000, y: 0, width: 1000, height: 800)
        XCTAssertEqual(memory.landingPoint(on: layout.screens[1], mode: .lastPosition), ScreenPoint(x: -500, y: 400))
    }
}

final class SettingsTests: XCTestCase {
    func testMissingAndUnknownKeysFallBackToDefaults() throws {
        let json = #"{"enabled": false, "responsiveness": "relaxed", "somethingNew": 42}"#
        let s = try JSONDecoder().decode(LookLeapSettings.self, from: Data(json.utf8))
        XCTAssertFalse(s.enabled)
        XCTAssertEqual(s.responsiveness, .relaxed)
        XCTAssertEqual(s.jumpTarget, .lastPosition)
        XCTAssertTrue(s.showJumpHighlight)
    }

    func testBadValuesFallBackToDefaults() throws {
        let json = #"{"responsiveness": "warp-speed", "mouseGrace": 500, "enabled": "yes"}"#
        let s = try JSONDecoder().decode(LookLeapSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.responsiveness, .fast)
        XCTAssertEqual(s.mouseGrace, 10)
        XCTAssertTrue(s.enabled)
    }

    func testTypingGraceFollowsWindowFocus() {
        var s = LookLeapSettings()
        XCTAssertEqual(s.switchConfig.typingGrace, 0)
        s.focusWindowAfterJump = true
        XCTAssertEqual(s.switchConfig.typingGrace, 2.0)
        s.responsiveness = .instant
        XCTAssertEqual(s.switchConfig.dwell, 0.1)
        s.sensitivity = .careful
        XCTAssertEqual(s.switchConfig.minSeparation, 2.5)
    }
}

final class StateFileTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lookleap-tests-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
    }

    func testRoundTrip() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var state = StoredState()
        state.settings.responsiveness = .balanced
        state.settings.cameraID = "cam-1"
        let quality = CalibrationQuality(accuracy: 0.98, perScreen: ["A": 1, "B": 0.96], featureSet: "head")
        state.save(CalibrationProfile(
            layoutSignature: twoScreens().signature, cameraID: "cam-1",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000), model: simpleModel(), quality: quality
        ))
        let file = StateFile(url: url)
        try file.save(state)
        let loaded = file.load()
        XCTAssertEqual(loaded, state)
        XCTAssertNotNil(loaded.profile(layoutSignature: twoScreens().signature, cameraID: "cam-1"))
        XCTAssertNil(loaded.profile(layoutSignature: twoScreens().signature, cameraID: "other-camera"))
    }

    func testADamagedFileGivesDefaults() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(StateFile(url: url).load(), StoredState())
        XCTAssertEqual(StateFile(url: temporaryURL()).load(), StoredState())
    }
}

final class EngineTests: XCTestCase {
    private func profile(for layout: ScreenLayout) -> CalibrationProfile {
        CalibrationProfile(
            layoutSignature: layout.signature, cameraID: "cam", createdAt: Date(timeIntervalSince1970: 0),
            model: simpleModel(),
            quality: CalibrationQuality(accuracy: 1, perScreen: [:], featureSet: "head")
        )
    }

    private func sample(_ yaw: Double, at t: Double) -> FaceSample {
        FaceSample(time: t, features: [yaw, 0, 0, 0, 0, 0])
    }

    func testOneScreenMeansNothingToDo() {
        var engine = LookLeapEngine()
        let layout = ScreenLayout(screens: [twoScreens().screens[0]])
        let out = engine.step(sample: nil, now: 0, environment: EngineContext(layout: layout, cursor: ScreenPoint(x: 1, y: 1)))
        XCTAssertEqual(out.status, .singleScreen)
        XCTAssertNil(out.jump)
    }

    func testNoCalibrationOrAnotherArrangementAsksForCalibration() {
        let layout = twoScreens()
        var engine = LookLeapEngine()
        let env = EngineContext(layout: layout, cursor: ScreenPoint(x: 10, y: 10))
        XCTAssertEqual(engine.step(sample: sample(0.3, at: 0), now: 0, environment: env).status, .needsCalibration)
        engine.update(profile: profile(for: layout))
        XCTAssertEqual(engine.step(sample: sample(0.3, at: 0), now: 0, environment: env).status, .tracking)
        var rearranged = layout
        rearranged.screens[1].frame.y = 300
        let out = engine.step(sample: sample(0.3, at: 0.1), now: 0.1,
                              environment: EngineContext(layout: rearranged, cursor: ScreenPoint(x: 10, y: 10)))
        XCTAssertEqual(out.status, .needsCalibration)
        XCTAssertNil(out.jump)
    }

    func testJumpsAfterTheDwellAndComesBackToWhereTheCursorWas() {
        let layout = twoScreens()
        var engine = LookLeapEngine(profile: profile(for: layout))
        var cursor = ScreenPoint(x: 123, y: 456)
        var t = 0.0
        var jumps: [(String, ScreenPoint)] = []
        func run(yaw: Double, seconds: Double) {
            let end = t + seconds
            while t < end {
                let out = engine.step(sample: sample(yaw, at: t), now: t,
                                      environment: EngineContext(layout: layout, cursor: cursor))
                if let j = out.jump {
                    jumps.append((j.screenID, j.point))
                    cursor = j.point
                }
                t += out.nextInterval
            }
        }
        run(yaw: -0.3, seconds: 1)
        XCTAssertTrue(jumps.isEmpty, "looking at the cursor's own screen moves nothing")
        run(yaw: 0.3, seconds: 1.5)
        XCTAssertEqual(jumps.count, 1)
        XCTAssertEqual(jumps[0].0, "B")
        XCTAssertEqual(jumps[0].1, ScreenPoint(x: 1500, y: 400), "first visit lands in the centre")
        run(yaw: -0.3, seconds: 1.5)
        XCTAssertEqual(jumps.count, 2)
        XCTAssertEqual(jumps[1].0, "A")
        XCTAssertEqual(jumps[1].1, ScreenPoint(x: 123, y: 456), "back where the cursor was left")
    }

    func testNoFaceReportsNoFaceAndSlowsDown() {
        let layout = twoScreens()
        var engine = LookLeapEngine(profile: profile(for: layout))
        let env = EngineContext(layout: layout, cursor: ScreenPoint(x: 10, y: 10))
        _ = engine.step(sample: sample(-0.3, at: 0), now: 0, environment: env)
        let soon = engine.step(sample: nil, now: 1, environment: env)
        XCTAssertEqual(soon.status, .noFace)
        XCTAssertEqual(soon.nextInterval, engine.idleInterval)
        let later = engine.step(sample: nil, now: 6, environment: env)
        XCTAssertEqual(later.nextInterval, LookLeapEngine.absentInterval)
    }

    func testAnalysisSpeedsUpWhileALookIsPending() {
        let layout = twoScreens()
        var engine = LookLeapEngine(profile: profile(for: layout))
        let env = EngineContext(layout: layout, cursor: ScreenPoint(x: 10, y: 10))
        XCTAssertEqual(engine.step(sample: sample(-0.3, at: 0), now: 0, environment: env).nextInterval,
                       engine.idleInterval)
        let out = engine.step(sample: sample(0.3, at: 0.1), now: 0.1, environment: env)
        XCTAssertEqual(out.pendingScreen, "B")
        XCTAssertEqual(out.nextInterval, LookLeapEngine.activeInterval)
    }
}
