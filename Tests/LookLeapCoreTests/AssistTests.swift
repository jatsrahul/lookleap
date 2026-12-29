import XCTest
@testable import LookLeapCore

// Tests of the "Assist" features: the small additions to existing types, and
// every rule of `LookLeapAssistant`. They use two displays side by side that
// are easy to reason about; the simulated desks with their noise are in
// AssistSimulationTests.swift.

/// Two displays side by side, 1000 x 800 points each.
func assistScreens() -> ScreenLayout {
    ScreenLayout(screens: [
        ScreenInfo(id: "A", name: "Left", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800), isMain: true),
        ScreenInfo(id: "B", name: "Right", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
    ])
}

/// What the camera measures while the user looks at position (u, v) of a
/// display of `assistScreens`: yaw runs from -1.0 to -0.2 across A and from
/// 0.2 to 1.0 across B (the gap is the bezel), pitch from 0.3 at the top to
/// -0.3 at the bottom. One unit of noise is 0.02, so a display is 40 units
/// wide and 30 units high: large and clear for the camera.
func assistSeen(_ id: String, _ u: Double, _ v: Double) -> [Double] {
    [(id == "A" ? -1.0 : 0.2) + 0.8 * u, 0.3 - 0.6 * v, 0, 0, 0, 0]
}

/// A model for `assistScreens` from the given dots on each display.
func assistModel(
    offsets: [(u: Double, v: Double)],
    seen: (String, Double, Double) -> [Double] = assistSeen
) -> GazeModel {
    var targets: [TargetStats] = []
    for id in ["A", "B"] {
        for o in offsets {
            targets.append(TargetStats(
                screenID: id, u: o.u, v: o.v, mean: seen(id, o.u, o.v),
                variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20
            ))
        }
    }
    return GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!
}

func assistProfile(_ model: GazeModel, layout: ScreenLayout = assistScreens()) -> CalibrationProfile {
    CalibrationProfile(
        layoutSignature: layout.signature, cameraID: "cam", createdAt: Date(timeIntervalSince1970: 0),
        model: model, quality: CalibrationQuality(accuracy: 1, perScreen: [:], featureSet: "head")
    )
}

/// A calibration with nine dots per display.
func preciseProfile() -> CalibrationProfile { assistProfile(assistModel(offsets: CalibrationPlan.preciseOffsets)) }
/// A calibration with five dots per display.
func standardProfile() -> CalibrationProfile { assistProfile(assistModel(offsets: CalibrationPlan.standardOffsets)) }

/// A person in front of `assistScreens` with an assistant watching: where
/// they look, what their eyelids and hands do, and where the cursor is.
struct AssistBench {
    var assistant: LookLeapAssistant
    var layout = assistScreens()
    var cursor = ScreenPoint(x: 500, y: 400)
    var t = 0.0
    /// Measurements per second.
    var rate = 20.0
    /// Where the person looks; nil while the camera sees no face.
    var look: (id: String, u: Double, v: Double)? = ("A", 0.5, 0.5)
    /// Added to every measurement: the person sits differently than during calibration.
    var posture = [Double](repeating: 0, count: GazeFeature.count)
    /// If set, these measurements are used instead of `look`.
    var features: [Double]?
    /// What the analyzer reports for the eyes; nil when it cannot tell.
    var openness: Double? = 0.3
    var mouseMovedAt = -Double.infinity
    var keyPressedAt = -Double.infinity
    var buttonDown = false
    var seen: (String, Double, Double) -> [Double] = assistSeen

    init(settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = preciseProfile()) {
        assistant = LookLeapAssistant(settings: settings, profile: profile)
    }

    /// One measurement. With `moving`, the hand has moved the mouse since the
    /// previous one; with `typing`, a key was pressed.
    @discardableResult
    mutating func step(moving: Bool = false, typing: Bool = false) -> AssistOutput {
        t += 1 / rate
        if moving { mouseMovedAt = t - 0.01 }
        if typing { keyPressedAt = t - 0.01 }
        var sample: FaceSample?
        if let values = features {
            sample = FaceSample(time: t, features: values, eyeOpenness: openness)
        } else if let at = look {
            var values = seen(at.id, at.u, at.v)
            for i in values.indices { values[i] += posture[i] }
            sample = FaceSample(time: t, features: values, eyeOpenness: openness)
        }
        let activity = HandActivity(
            secondsSinceMouseMove: t - mouseMovedAt, secondsSinceKey: t - keyPressedAt, mouseButtonDown: buttonDown
        )
        let out = assistant.step(
            sample: sample, now: t, environment: EngineContext(layout: layout, cursor: cursor, activity: activity)
        )
        if let jump = out.engine.jump { cursor = jump.point }
        if let warp = out.warp { cursor = warp }
        return out
    }

    /// Measurements for `seconds`. Returns what the assistant said to each.
    @discardableResult
    mutating func run(_ seconds: Double, moving: Bool = false) -> [AssistOutput] {
        var outputs: [AssistOutput] = []
        let end = t + seconds - 1e-9
        while t < end { outputs.append(step(moving: moving)) }
        return outputs
    }

    /// One blink: the lids come down in 90 ms, stay down for `shut` seconds
    /// and come up in 190 ms. Shut eyes read a quarter of open ones.
    @discardableResult
    mutating func blink(shut: Double) -> [AssistOutput] {
        let lid = AssistSimulator.LidBlink(start: t, down: 0.09, shut: shut, up: 0.19, depth: 1)
        var outputs: [AssistOutput] = []
        while t < lid.end {
            openness = 0.3 * (0.25 + 0.75 * (1 - lid.closure(at: t + 1 / rate)))
            outputs.append(step())
        }
        openness = 0.3
        return outputs
    }

    /// Two deliberate blinks, then a moment with open eyes.
    @discardableResult
    mutating func doubleBlink(shut: Double = 0.3, pause: Double = 0.2) -> [AssistOutput] {
        var outputs = blink(shut: shut)
        outputs += run(pause)
        outputs += blink(shut: shut)
        outputs += run(0.4)
        return outputs
    }
}

/// Checks that a point is where it is expected, give or take a few points:
/// an estimate that has only just settled may be a point or two off.
func assertNear(
    _ point: ScreenPoint?, _ x: Double, _ y: Double, within: Double = 6, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let p = point else { return XCTFail("no point. \(message)", file: file, line: line) }
    XCTAssertLessThanOrEqual(
        p.distance(to: ScreenPoint(x: x, y: y)), within, "\(p) is not near (\(x), \(y)). \(message)",
        file: file, line: line
    )
}

// MARK: - Additions to existing types

final class AssistAdditionsTests: XCTestCase {
    func testLandingByLookFallsBackToTheLastPosition() {
        let layout = assistScreens()
        var memory = CursorMemory()
        XCTAssertEqual(memory.landingPoint(on: layout.screens[1], mode: .gaze), ScreenPoint(x: 1500, y: 400))
        memory.note(cursor: ScreenPoint(x: 1700, y: 100), in: layout)
        XCTAssertEqual(
            memory.landingPoint(on: layout.screens[1], mode: .gaze),
            memory.landingPoint(on: layout.screens[1], mode: .lastPosition)
        )
        XCTAssertEqual(memory.landingPoint(on: layout.screens[1], mode: .gaze), ScreenPoint(x: 1700, y: 100))
        XCTAssertEqual(JumpTarget.allCases, [.lastPosition, .center, .gaze])
    }

    func testEyeOpennessIsOptionalAndNotAFeature() {
        let plain = FaceSample(time: 1, features: [0, 0, 0, 0, 0, 0])
        XCTAssertNil(plain.eyeOpenness)
        let withEyes = FaceSample(time: 1, features: [0, 0, 0, 0, 0, 0], eyeOpenness: 0.31)
        XCTAssertEqual(withEyes.eyeOpenness, 0.31)
        XCTAssertNotEqual(plain, withEyes)
        XCTAssertEqual(withEyes.features.count, GazeFeature.count)
        XCTAssertEqual(GazeFeature.count, 6)
        // A reading that is not a number does not spoil the six features.
        XCTAssertTrue(FaceSample(time: 1, features: [0, 0, 0, 0, 0, 0], eyeOpenness: .nan).isFinite)
    }

    func testNewSwitchesAreOffByDefault() {
        let s = LookLeapSettings()
        XCTAssertFalse(s.warpOnTouch)
        XCTAssertFalse(s.blinkScroll)
        XCTAssertFalse(s.sendWindowHotkey)
        XCTAssertEqual(s.jumpTarget, .lastPosition)
        XCTAssertFalse(s.needsPreciseCalibration)
    }

    func testSettingsSavedBeforeTheSwitchesExistedStillLoad() throws {
        // Exactly what the previous version wrote.
        let old = """
        {"checkForUpdates":true,"enabled":true,"focusWindowAfterJump":false,"hotkeyEnabled":true,\
        "ignoreLookingAway":true,"jumpTarget":"center","learnFromMouse":true,"mouseGrace":1,\
        "pauseOnBattery":false,"responsiveness":"balanced","sensitivity":"careful","showJumpHighlight":true}
        """
        let s = try JSONDecoder().decode(LookLeapSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.jumpTarget, .center)
        XCTAssertEqual(s.responsiveness, .balanced)
        XCTAssertEqual(s.sensitivity, .careful)
        XCTAssertFalse(s.warpOnTouch)
        XCTAssertFalse(s.blinkScroll)
        XCTAssertFalse(s.sendWindowHotkey)
        var expected = LookLeapSettings()
        expected.jumpTarget = .center
        expected.responsiveness = .balanced
        expected.sensitivity = .careful
        XCTAssertEqual(s, expected)
    }

    func testNewSettingsSurviveJSON() throws {
        var s = LookLeapSettings()
        s.jumpTarget = .gaze
        s.warpOnTouch = true
        s.blinkScroll = true
        s.sendWindowHotkey = true
        let data = try JSONEncoder().encode(s)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"jumpTarget\":\"gaze\""), text)
        XCTAssertTrue(text.contains("\"warpOnTouch\":true"), text)
        XCTAssertTrue(text.contains("\"blinkScroll\":true"), text)
        XCTAssertTrue(text.contains("\"sendWindowHotkey\":true"), text)
        XCTAssertEqual(try JSONDecoder().decode(LookLeapSettings.self, from: data), s)
        // A value of the wrong kind falls back to "off", like every other setting.
        let odd = #"{"warpOnTouch": "yes", "blinkScroll": "on", "jumpTarget": "gaze"}"#
        let read = try JSONDecoder().decode(LookLeapSettings.self, from: Data(odd.utf8))
        XCTAssertFalse(read.warpOnTouch)
        XCTAssertFalse(read.blinkScroll)
        XCTAssertEqual(read.jumpTarget, .gaze)
    }

    func testWhichSwitchesNeedTheFinerCalibration() {
        var s = LookLeapSettings()
        s.jumpTarget = .gaze
        XCTAssertTrue(s.needsPreciseCalibration)
        s = LookLeapSettings()
        s.warpOnTouch = true
        XCTAssertTrue(s.needsPreciseCalibration)
        s = LookLeapSettings()
        s.blinkScroll = true
        XCTAssertTrue(s.needsPreciseCalibration)
        // Sending a window only needs to know which display is faced.
        s = LookLeapSettings()
        s.sendWindowHotkey = true
        XCTAssertFalse(s.needsPreciseCalibration)
        s.jumpTarget = .center
        XCTAssertFalse(s.needsPreciseCalibration)
    }

    func testThePrecisePlanIsAThreeByThreeGridWithTheCentreFirst() {
        let offsets = CalibrationPlan.preciseOffsets
        XCTAssertEqual(offsets.count, 9)
        XCTAssertEqual(offsets[0].u, 0.5)
        XCTAssertEqual(offsets[0].v, 0.5)
        var grid = Set<String>()
        for o in offsets { grid.insert("\(o.u),\(o.v)") }
        var wanted = Set<String>()
        for u in [0.15, 0.5, 0.85] { for v in [0.2, 0.5, 0.8] { wanted.insert("\(u),\(v)") } }
        XCTAssertEqual(grid, wanted)
        // The five standard dots come first, in their usual order.
        for (i, o) in CalibrationPlan.standardOffsets.enumerated() {
            XCTAssertEqual(offsets[i].u, o.u)
            XCTAssertEqual(offsets[i].v, o.v)
        }
    }

    func testPointsForEachLevelOfDetail() {
        let layout = assistScreens()
        XCTAssertEqual(CalibrationPlan.points(for: layout, detail: .standard), CalibrationPlan.points(for: layout))
        XCTAssertEqual(
            CalibrationPlan.points(for: layout, detail: .quick), CalibrationPlan.points(for: layout, quick: true)
        )
        let precise = CalibrationPlan.points(for: layout, detail: .precise)
        XCTAssertEqual(precise.count, 18)
        XCTAssertEqual(precise.prefix(9).map { $0.screenID }, Array(repeating: "A", count: 9))
        XCTAssertEqual(precise.suffix(9).map { $0.screenID }, Array(repeating: "B", count: 9))
        XCTAssertEqual(Set(precise).count, 18, "no dot is asked for twice")
        // Left to right, whatever order the system lists the displays in.
        let reversed = ScreenLayout(screens: layout.screens.reversed())
        XCTAssertEqual(CalibrationPlan.points(for: reversed, detail: .precise), precise)
    }

    func testAProfileIsPreciseWithNineCalibrationDotsOnEveryDisplay() {
        XCTAssertTrue(preciseProfile().isPrecise)
        XCTAssertFalse(standardProfile().isPrecise)

        // Learned dots do not count: five shown plus four learned is not nine shown.
        var model = assistModel(offsets: CalibrationPlan.standardOffsets)
        for (u, v) in [(0.5, 0.2), (0.85, 0.5), (0.5, 0.8), (0.15, 0.5)] {
            for id in ["A", "B"] {
                model = model.adding(learnedDot: assistSeen(id, u, v), screenID: id, u: u, v: v)!
            }
        }
        XCTAssertEqual(model.targets.count, 18)
        XCTAssertFalse(assistProfile(model).isPrecise)

        // Nine on one display and five on the other is not precise either.
        var mixed: [TargetStats] = []
        for o in CalibrationPlan.preciseOffsets {
            mixed.append(TargetStats(screenID: "A", u: o.u, v: o.v, mean: assistSeen("A", o.u, o.v),
                                     variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20))
        }
        for o in CalibrationPlan.standardOffsets {
            mixed.append(TargetStats(screenID: "B", u: o.u, v: o.v, mean: assistSeen("B", o.u, o.v),
                                     variance: [0.0004, 0.0004, 0, 0, 0, 0], count: 20))
        }
        XCTAssertFalse(assistProfile(GazeModel.fit(targets: mixed, featureSet: FeatureSet.candidates[0])!).isPrecise)

        // Learned dots on top of nine shown ones change nothing.
        let more = preciseProfile().model.adding(learnedDot: assistSeen("A", 0.3, 0.3), screenID: "A", u: 0.3, v: 0.3)!
        XCTAssertTrue(assistProfile(more).isPrecise)
    }

    func testAStateFileFromBeforeStillLoads() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lookleap-assist-\(UUID().uuidString)").appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var state = StoredState()
        state.save(standardProfile())
        try StateFile(url: url).save(state)
        // Take the new keys out again: this is the file the previous version wrote.
        var text = try String(contentsOf: url, encoding: .utf8)
        for key in ["warpOnTouch", "blinkScroll", "sendWindowHotkey"] {
            let before = text
            text = text.replacingOccurrences(
                of: "\\s*\"\(key)\" : false,?", with: "", options: .regularExpression
            )
            XCTAssertNotEqual(text, before, "\(key) is written to the file")
        }
        // Removing the last key of an object leaves a comma in front of the brace.
        text = text.replacingOccurrences(of: ",(\\s*\\})", with: "$1", options: .regularExpression)
        XCTAssertFalse(text.contains("warpOnTouch"))
        try Data(text.utf8).write(to: url)
        let loaded = StateFile(url: url).load()
        XCTAssertEqual(loaded, state)
        XCTAssertEqual(loaded.profiles.count, 1)
        XCTAssertEqual(loaded.profiles.values.first?.isPrecise, false)
    }

    func testAFiveDotCalibrationIsExactlyWhatItWas() {
        // The same frames, asked for through the old door and the new one,
        // give the same recording and so the same model.
        for desk in [Desk.twoSideBySide, .threeScreens, .laptopBelowMonitor, .cameraOffCentre] {
            var a = SeededRNG(seed: 2026)
            var b = SeededRNG(seed: 2026)
            let old = DeskSimulator.record(desk: desk, rng: &a)
            let new = AssistSimulator.record(desk: desk, rng: &b, detail: .standard)
            XCTAssertEqual(old.points, new.points, desk.name)
            XCTAssertEqual(old.samples, new.samples, desk.name)
            guard case .success(let first) = GazeModel.train(recorder: old),
                  case .success(let second) = GazeModel.train(recorder: new)
            else { return XCTFail("calibration failed for \(desk.name)") }
            XCTAssertEqual(first.model, second.model, desk.name)
            XCTAssertEqual(first.quality, second.quality, desk.name)
            XCTAssertEqual(first.model.targets.count, 5 * desk.screens.count)
        }
    }

    func testANineDotCalibrationTrainsWithTheExistingTrainer() {
        for desk in [Desk.twoSideBySide, .threeScreens, .laptopBelowMonitor, .cameraOffCentre] {
            var rng = SeededRNG(seed: 2026)
            let recorder = AssistSimulator.record(desk: desk, rng: &rng, detail: .precise)
            XCTAssertTrue(recorder.isComplete)
            guard case .success(let fit) = GazeModel.train(recorder: recorder) else {
                return XCTFail("nine dots did not train for \(desk.name)")
            }
            XCTAssertEqual(fit.model.targets.count, 9 * desk.screens.count)
            XCTAssertTrue(fit.model.regions.allSatisfy { $0.isPatch }, desk.name)
            XCTAssertGreaterThanOrEqual(fit.quality.accuracy, 0.97, desk.name)
            let profile = CalibrationProfile(
                layoutSignature: desk.layout.signature, cameraID: "sim", createdAt: Date(timeIntervalSince1970: 0),
                model: fit.model, quality: fit.quality
            )
            XCTAssertTrue(profile.isPrecise)

            // The patch through nine dots puts each dot where it was shown.
            for target in fit.model.targets {
                let region = fit.model.regions.first { $0.screenID == target.screenID }!
                let place = fit.model.distance(target.mean, to: region)
                XCTAssertEqual(place.u, target.u, accuracy: 0.08, "\(desk.name) \(target.screenID)")
                XCTAssertEqual(place.v, target.v, accuracy: 0.12, "\(desk.name) \(target.screenID)")
            }

            // And the same feature set is chosen as with five dots.
            var again = SeededRNG(seed: 2026)
            guard case .success(let five) = DeskSimulator.calibrate(desk: desk, rng: &again) else {
                return XCTFail("five dots did not train for \(desk.name)")
            }
            XCTAssertEqual(fit.quality.featureSet, five.quality.featureSet, desk.name)
        }
    }

    func testAssistStatsStartAtZeroAndSurviveJSON() throws {
        var stats = AssistStats()
        XCTAssertEqual(stats.gazeLandings, 0)
        XCTAssertEqual(stats.warps, 0)
        XCTAssertEqual(stats.scrollSessions, 0)
        stats.gazeLandings = 3
        stats.warps = 2
        stats.scrollSessions = 1
        let data = try JSONEncoder().encode(stats)
        XCTAssertEqual(try JSONDecoder().decode(AssistStats.self, from: data), stats)
    }
}

// MARK: - The look

final class AssistGazeTests: XCTestCase {
    func testTheEstimateIsWhereTheUserLooks() {
        var bench = AssistBench()
        bench.look = ("A", 0.7, 0.3)
        let outputs = bench.run(1.0)
        guard let gaze = outputs.last?.gaze else { return XCTFail("no estimate") }
        XCTAssertEqual(gaze.screenID, "A")
        XCTAssertEqual(gaze.u, 0.7, accuracy: 1e-6)
        XCTAssertEqual(gaze.v, 0.3, accuracy: 1e-6)
        XCTAssertEqual(gaze.point, ScreenPoint(x: 700, y: 240))
        XCTAssertTrue(gaze.steady)
        XCTAssertEqual(outputs.last?.facingScreenID, "A")
        // The first measurements of a look are not yet steady.
        XCTAssertEqual(outputs.first?.gaze?.steady, false)
        XCTAssertEqual(outputs[5].gaze?.steady, false, "0.3 s is too short")
        XCTAssertEqual(outputs[9].gaze?.steady, true, "half a second is enough")
    }

    func testTheEstimateStaysAFewPointsInsideTheDisplay() {
        var bench = AssistBench()
        bench.look = ("B", 1.0, 1.0)
        var gaze = bench.run(1.0).last?.gaze
        XCTAssertEqual(gaze?.point, ScreenPoint(x: 1993, y: 793))
        XCTAssertEqual(gaze?.u ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(gaze?.v ?? 0, 1, accuracy: 1e-9)
        // A little past the corner still counts as on the display, and is
        // placed at the corner.
        bench.features = [1.04, -0.33, 0, 0, 0, 0]
        gaze = bench.run(1.0).last?.gaze
        XCTAssertEqual(gaze?.point, ScreenPoint(x: 1993, y: 793))
        bench.features = nil
        bench.look = ("A", 0, 0)
        bench.run(0.3)  // the cursor follows to A
        gaze = bench.run(1.0).last?.gaze
        XCTAssertEqual(gaze?.point, ScreenPoint(x: 6, y: 6))
        XCTAssertEqual(gaze?.screenID, "A")
    }

    func testNoEstimateWithoutAFinerCalibration() {
        var bench = AssistBench(profile: standardProfile())
        bench.look = ("A", 0.7, 0.3)
        let out = bench.run(1.0).last
        XCTAssertNil(out?.gaze, "five dots are not trusted for a place on the display")
        XCTAssertEqual(out?.facingScreenID, "A", "but they do say which display is faced")
        XCTAssertEqual(out?.engine.status, .tracking)

        var none = AssistBench(profile: nil)
        let asked = none.run(0.5).last
        XCTAssertNil(asked?.gaze)
        XCTAssertNil(asked?.facingScreenID)
        XCTAssertEqual(asked?.engine.status, .needsCalibration)
    }

    func testNoEstimateForAnotherArrangementOfDisplays() {
        var bench = AssistBench()
        bench.layout.screens[1].frame.y = 300
        let out = bench.run(0.5).last
        XCTAssertEqual(out?.engine.status, .needsCalibration)
        XCTAssertNil(out?.gaze)
    }

    func testNoEstimateAtTheBorderBetweenTwoDisplays() {
        var bench = AssistBench()
        bench.run(1.0)
        // The bezel: as near to A as to B.
        bench.features = [0, 0, 0, 0, 0, 0]
        let outputs = bench.run(1.0)
        XCTAssertNotNil(outputs.first?.gaze, "the last estimate is kept for a moment, as for a blink")
        XCTAssertNil(outputs.last?.gaze)
        XCTAssertNil(outputs.last?.facingScreenID)
    }

    func testNoEstimateWhileLookingAway() {
        var bench = AssistBench()
        bench.run(1.0)
        // A phone on the desk.
        bench.features = [-0.6, -1.2, 0, 0, 0, 0]
        let first = bench.step()
        XCTAssertEqual(first.engine.status, .lookingAway)
        XCTAssertNil(first.gaze, "nothing is kept once the user has turned away")
        XCTAssertNil(first.facingScreenID)
    }

    func testABlinkOrALostFrameKeepsTheEstimateForAMoment() {
        var bench = AssistBench()
        bench.look = ("A", 0.7, 0.3)
        bench.run(1.0)
        bench.look = nil
        let gap = bench.run(0.2)
        XCTAssertEqual(gap.last?.gaze?.point, ScreenPoint(x: 700, y: 240))
        XCTAssertEqual(gap.last?.facingScreenID, "A")
        let longer = bench.run(0.3)
        XCTAssertNil(longer.last?.gaze)
        XCTAssertNil(longer.last?.facingScreenID)
    }

    func testOneStrayFrameDoesNotMoveASteadyLook() {
        var bench = AssistBench()
        bench.look = ("A", 0.3, 0.3)
        bench.run(1.0)
        bench.look = ("A", 0.8, 0.8)
        let stray = bench.step()
        XCTAssertEqual(stray.gaze?.steady, false, "an unexplained frame is not acted on")
        bench.look = ("A", 0.3, 0.3)
        let back = bench.run(0.3).last
        XCTAssertEqual(back?.gaze?.steady, true, "the stretch was not broken")
        XCTAssertEqual(back?.gaze?.u ?? 0, 0.3, accuracy: 0.05)
    }

    func testALookThatMovesStartsANewStretch() {
        var bench = AssistBench()
        bench.look = ("A", 0.3, 0.3)
        bench.run(1.0)
        bench.look = ("A", 0.8, 0.8)
        let outputs = bench.run(1.0)
        XCTAssertEqual(outputs[1].gaze?.steady, false)
        XCTAssertEqual(outputs.last?.gaze?.steady, true)
        XCTAssertEqual(outputs.last?.gaze?.u ?? 0, 0.8, accuracy: 0.01)
        XCTAssertEqual(outputs.last?.gaze?.v ?? 0, 0.8, accuracy: 0.01)
    }

    func testTheLearnedShiftIsTakenOffBeforeTheLookIsPlaced() {
        // The user sits 0.08 of yaw further round than during calibration and
        // the engine has learned it.
        var profile = preciseProfile()
        profile.learnedShift = [0.08, 0, 0, 0, 0, 0]
        var bench = AssistBench(profile: profile)
        bench.posture = [0.08, 0, 0, 0, 0, 0]
        bench.look = ("A", 0.4, 0.6)
        var gaze = bench.run(1.0).last?.gaze
        XCTAssertEqual(gaze?.u ?? 0, 0.4, accuracy: 1e-6)
        XCTAssertEqual(gaze?.point, ScreenPoint(x: 400, y: 480))

        // With learning switched off the engine ignores the shift, and so
        // does the estimate: the place is then off by a tenth of the width.
        var settings = LookLeapSettings()
        settings.learnFromMouse = false
        bench = AssistBench(settings: settings, profile: profile)
        bench.posture = [0.08, 0, 0, 0, 0, 0]
        bench.look = ("A", 0.4, 0.6)
        gaze = bench.run(1.0).last?.gaze
        XCTAssertEqual(gaze?.u ?? 0, 0.5, accuracy: 1e-6)
    }

    func testFreeHeightGoesBeyondTheEdges() {
        let model = preciseProfile().model
        let region = model.regions[0]
        XCTAssertEqual(model.freeHeight(assistSeen("A", 0.5, 0.25), on: region) ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(model.freeHeight(assistSeen("A", 0.5, 1.2), on: region) ?? 0, 1.2, accuracy: 1e-9)
        XCTAssertEqual(model.freeHeight(assistSeen("A", 0.5, -0.1), on: region) ?? 0, -0.1, accuracy: 1e-9)
        XCTAssertEqual(model.distance(assistSeen("A", 0.5, 1.2), to: region).v, 1, "the model itself stops at the edge")
        XCTAssertEqual(
            model.noiseUnits(between: (0.2, 0.5), and: (0.7, 0.5), on: region) ?? 0, 20, accuracy: 1e-9,
            "half of a display that is 40 noise units wide"
        )
    }
}

// MARK: - Switches off

final class AssistOffTests: XCTestCase {
    /// Runs a simulated session through the engine and writes down every
    /// step, then feeds the very same steps to an engine and to an assistant
    /// made with `profile` (the session's own calibration when nil) and
    /// compares what the two say, step for step.
    private func compare(
        _ desk: Desk, minutes: Double = 6, handAfter: Double? = nil, settings: LookLeapSettings = LookLeapSettings(),
        precise: Bool = false, minimumJumps: Int = 10, file: StaticString = #filePath, line: UInt = #line
    ) {
        var recorder: CalibrationRecorder?
        var steps: [(sample: FaceSample?, now: Double, context: EngineContext, output: EngineOutput, stats: JumpStats)] = []
        var observer = SimObserver()
        observer.calibrated = { recorder = $0 }
        observer.stepped = { sample, now, context, output, stats in
            steps.append((sample, now, context, output, stats))
        }
        _ = DeskSimulator.run(
            desk: desk, minutes: minutes, seed: 2026, settings: settings, handAfter: handAfter, observer: observer
        )
        XCTAssertGreaterThan(steps.count, 1000, file: file, line: line)

        var profile: CalibrationProfile?
        if precise {
            var rng = SeededRNG(seed: 77)
            profile = AssistSimulator.profile(desk: desk, rng: &rng, detail: .precise)
        } else if let recorded = recorder, case .success(let fit) = GazeModel.train(recorder: recorded) {
            profile = CalibrationProfile(
                layoutSignature: desk.layout.signature, cameraID: "sim", createdAt: Date(timeIntervalSince1970: 0),
                model: fit.model, quality: fit.quality
            )
        }
        guard let made = profile else { return XCTFail("no calibration", file: file, line: line) }
        XCTAssertEqual(made.isPrecise, precise, file: file, line: line)

        var engine = LookLeapEngine(settings: settings, profile: made)
        var assistant = LookLeapAssistant(settings: settings, profile: made)
        var jumps = 0
        var learned = 0
        var withGaze = 0
        for (index, step) in steps.enumerated() {
            let plain = engine.step(sample: step.sample, now: step.now, environment: step.context)
            let assisted = assistant.step(sample: step.sample, now: step.now, environment: step.context)
            if !precise, plain != step.output {
                return XCTFail("\(desk.name): the engine does not repeat its own session at step \(index)", file: file, line: line)
            }
            guard assisted.engine == plain, assisted.warp == nil, assisted.scrollLines == 0, !assisted.scrolling,
                  assisted.nextInterval == plain.nextInterval, assisted.allowStillFrameReuse,
                  assistant.stats == engine.stats, assistant.engine.profile == engine.profile
            else {
                return XCTFail("\(desk.name): step \(index) at \(step.now) s differs from the engine's", file: file, line: line)
            }
            if plain.jump != nil { jumps += 1 }
            if plain.learnedProfile != nil { learned += 1 }
            if assisted.gaze != nil { withGaze += 1 }
        }
        XCTAssertGreaterThanOrEqual(jumps, minimumJumps, "the session should contain jumps", file: file, line: line)
        XCTAssertEqual(assistant.assistStats, AssistStats(), file: file, line: line)
        // The estimate is there for the preview with a finer calibration, and only then.
        if precise {
            XCTAssertGreaterThan(withGaze, steps.count / 3, file: file, line: line)
        } else {
            XCTAssertEqual(withGaze, 0, file: file, line: line)
        }
        print("ASSIST off \(desk.name) precise=\(precise): \(steps.count) steps identical, \(jumps) jumps, \(learned) lessons")
    }

    func testSwitchesOffTheEngineAnswersStepForStep() {
        compare(.twoSideBySide)
        compare(.threeScreens)
        compare(.laptopBelowMonitor)
        compare(.cameraOffCentre)
    }

    func testSwitchesOffAlsoWithAFinerCalibration() {
        compare(.twoSideBySide, precise: true)
        compare(.threeScreens, precise: true)
        compare(.laptopBelowMonitor, precise: true)
        compare(.cameraOffCentre, precise: true)
    }

    func testSwitchesOffWhileTheEngineLearnsFromTheMouse() {
        // Frames without a face, a posture that changes, a hand that carries
        // the cursor across when it has not come: everything the engine does.
        var changed = Desk.twoSideBySide
        changed.name = "changed_posture"
        changed.dropout = 0.1
        changed.postureShift = (after: 20, azimuth: 9)
        compare(changed, minutes: 15, handAfter: 1.5, minimumJumps: 3)
        compare(changed, minutes: 15, handAfter: 1.5, precise: true, minimumJumps: 3)
    }

    func testSwitchesOffWithOtherSettings() {
        var settings = LookLeapSettings()
        settings.responsiveness = .relaxed
        settings.sensitivity = .careful
        settings.jumpTarget = .center
        settings.learnFromMouse = false
        // The one new switch that the assistant does not act on itself.
        settings.sendWindowHotkey = true
        compare(.threeScreens, settings: settings)
        compare(.threeScreens, settings: settings, precise: true)
    }

    func testResetAndLowPowerPassThrough() {
        var bench = AssistBench()
        XCTAssertFalse(bench.assistant.lowPower)
        bench.assistant.lowPower = true
        XCTAssertTrue(bench.assistant.engine.lowPower)
        XCTAssertEqual(bench.step().nextInterval, bench.assistant.engine.idleInterval)
        bench.assistant.lowPower = false

        bench.look = ("B", 0.5, 0.5)
        bench.run(1.0)
        XCTAssertEqual(bench.assistant.stats.jumps, 1)
        bench.assistant.resetStats()
        XCTAssertEqual(bench.assistant.stats, JumpStats())
        XCTAssertEqual(bench.assistant.assistStats, AssistStats())

        var settings = LookLeapSettings()
        settings.responsiveness = .relaxed
        bench.assistant.update(settings: settings)
        XCTAssertEqual(bench.assistant.engine.settings, settings)
        bench.assistant.update(profile: nil)
        XCTAssertNil(bench.assistant.engine.profile)
        XCTAssertEqual(bench.step().engine.status, .needsCalibration)
        bench.assistant.reset()
        XCTAssertEqual(bench.step().engine.status, .needsCalibration)
    }
}

// MARK: - Land where I look

final class AssistLandingTests: XCTestCase {
    private func settings() -> LookLeapSettings {
        var s = LookLeapSettings()
        s.jumpTarget = .gaze
        return s
    }

    func testTheJumpLandsWhereTheUserLooks() {
        var bench = AssistBench(settings: settings())
        bench.run(1.0)
        bench.look = ("B", 0.8, 0.25)
        let outputs = bench.run(1.0)
        let jumps = outputs.compactMap { $0.engine.jump }
        XCTAssertEqual(jumps.count, 1)
        XCTAssertEqual(jumps[0].screenID, "B")
        XCTAssertLessThan(jumps[0].point.distance(to: ScreenPoint(x: 1800, y: 200)), 30)
        let step = outputs.first { $0.engine.jump != nil }!
        XCTAssertEqual(step.gaze?.point, jumps[0].point, "the landing point is the estimate of that step")
        XCTAssertNil(step.warp)
        XCTAssertEqual(bench.assistant.assistStats.gazeLandings, 1)
        XCTAssertEqual(bench.assistant.stats.jumps, 1)

        // Back to A, to another place than the cursor was left at.
        bench.look = ("A", 0.2, 0.7)
        let back = bench.run(1.0).compactMap { $0.engine.jump }
        XCTAssertEqual(back.count, 1)
        XCTAssertLessThan(back[0].point.distance(to: ScreenPoint(x: 200, y: 560)), 30)
        XCTAssertEqual(bench.assistant.assistStats.gazeLandings, 2)
    }

    func testOtherLandingChoicesAreTheEngines() {
        for mode in [JumpTarget.lastPosition, .center] {
            var s = LookLeapSettings()
            s.jumpTarget = mode
            var bench = AssistBench(settings: s)
            bench.run(1.0)
            bench.look = ("B", 0.8, 0.25)
            let jumps = bench.run(1.0).compactMap { $0.engine.jump }
            XCTAssertEqual(jumps.count, 1)
            XCTAssertEqual(jumps[0].point, ScreenPoint(x: 1500, y: 400), "first visit: the centre")
            XCTAssertEqual(bench.assistant.assistStats.gazeLandings, 0)
        }
    }

    func testWithoutATrustedEstimateTheEnginesOwnPointStands() {
        // Five dots: the cursor lands as for "last spot".
        var bench = AssistBench(settings: settings(), profile: standardProfile())
        bench.cursor = ScreenPoint(x: 123, y: 456)
        bench.run(1.0)
        bench.look = ("B", 0.8, 0.25)
        var jumps = bench.run(1.0).compactMap { $0.engine.jump }
        XCTAssertEqual(jumps.map { $0.point }, [ScreenPoint(x: 1500, y: 400)], "first visit: the centre")
        bench.look = ("A", 0.9, 0.9)
        jumps = bench.run(1.0).compactMap { $0.engine.jump }
        XCTAssertEqual(jumps.map { $0.point }, [ScreenPoint(x: 123, y: 456)], "back where the cursor was left")
        XCTAssertEqual(bench.assistant.assistStats.gazeLandings, 0)
        XCTAssertEqual(bench.assistant.stats.jumps, 2)
    }

    func testTheEngineRemembersWhereTheCursorReallyLanded() {
        var bench = AssistBench(settings: settings())
        bench.run(1.0)
        bench.look = ("B", 0.8, 0.25)
        let landed = bench.run(1.0).compactMap { $0.engine.jump }[0].point
        XCTAssertEqual(bench.cursor, landed)
        // Switch to "last spot": a look away and back returns to that place.
        var s = LookLeapSettings()
        s.jumpTarget = .lastPosition
        bench.assistant.update(settings: s)
        bench.look = ("A", 0.5, 0.5)
        bench.run(1.5)
        bench.look = ("B", 0.2, 0.9)
        let again = bench.run(1.5).compactMap { $0.engine.jump }
        XCTAssertEqual(again.map { $0.point }, [landed])
    }
}

// MARK: - Touch to appear

final class AssistTouchTests: XCTestCase {
    private func settings() -> LookLeapSettings {
        var s = LookLeapSettings()
        s.warpOnTouch = true
        return s
    }

    /// The cursor at (100, 100) on A, the user looking steadily at (0.8, 0.7)
    /// of A, hands off the mouse.
    private func ready(_ settings: LookLeapSettings? = nil, profile: CalibrationProfile? = preciseProfile()) -> AssistBench {
        var bench = AssistBench(settings: settings ?? self.settings(), profile: profile)
        bench.cursor = ScreenPoint(x: 100, y: 100)
        bench.look = ("A", 0.8, 0.7)
        bench.run(1.0)
        return bench
    }

    func testTheCursorAppearsWhereTheUserLooksWhenTheHandReaches() {
        var bench = ready()
        XCTAssertTrue(bench.run(1.0).allSatisfy { $0.warp == nil }, "looking alone moves nothing")
        let out = bench.step(moving: true)
        XCTAssertEqual(out.warp, ScreenPoint(x: 800, y: 560))
        XCTAssertNil(out.engine.jump)
        XCTAssertEqual(bench.cursor, ScreenPoint(x: 800, y: 560))
        XCTAssertEqual(bench.assistant.assistStats.warps, 1)
        // The hand carries on from there: nothing more happens.
        XCTAssertTrue(bench.run(1.0, moving: true).allSatisfy { $0.warp == nil })
        XCTAssertEqual(bench.assistant.assistStats.warps, 1)
    }

    func testNothingAppearsWithTheSwitchOff() {
        var bench = ready(LookLeapSettings())
        XCTAssertNil(bench.step(moving: true).warp)
        XCTAssertEqual(bench.assistant.assistStats.warps, 0)
    }

    func testNothingAppearsWithoutAFinerCalibration() {
        var bench = ready(profile: standardProfile())
        XCTAssertNil(bench.step(moving: true).warp)
    }

    func testNoWarpDuringADrag() {
        var bench = ready()
        bench.buttonDown = true
        XCTAssertNil(bench.step(moving: true).warp)
        XCTAssertTrue(bench.run(0.5, moving: true).allSatisfy { $0.warp == nil })
        // Nor when the button is pressed in the very step the hand reaches.
        var other = ready()
        other.run(0.5)
        other.buttonDown = true
        XCTAssertNil(other.step(moving: true).warp)
        XCTAssertEqual(other.assistant.assistStats.warps, 0)
    }

    func testNoWarpWhenTheMouseDidNotRestFirst() {
        // The mouse is in use, pauses for 0.4 s and moves again.
        var bench = AssistBench(settings: settings())
        bench.cursor = ScreenPoint(x: 100, y: 100)
        bench.look = ("A", 0.8, 0.7)
        var outputs = bench.run(1.0, moving: true)
        outputs += bench.run(0.4)
        outputs.append(bench.step(moving: true))
        outputs += bench.run(0.5, moving: true)
        XCTAssertTrue(outputs.allSatisfy { $0.warp == nil })

        // After a rest of 0.7 s the same movement brings the cursor over,
        // once the look has moved away from where the hand last worked.
        bench.look = ("A", 0.2, 0.2)
        bench.cursor = ScreenPoint(x: 900, y: 700)
        bench.run(0.7)
        assertNear(bench.step(moving: true).warp, 200, 160)
    }

    func testNoWarpAcrossDisplays() {
        // The hand has just used the mouse on A, so the engine holds its
        // jump (the hand always wins). The user looks at B, rests the hand
        // for 0.7 s and moves the mouse again.
        var bench = AssistBench(settings: settings())
        bench.run(1.0)
        bench.run(0.3, moving: true)
        bench.look = ("B", 0.8, 0.7)
        let waiting = bench.run(0.7)
        XCTAssertEqual(waiting.last?.engine.hold, .mouseInUse)
        XCTAssertEqual(waiting.last?.gaze?.screenID, "B")
        XCTAssertEqual(waiting.last?.gaze?.steady, true)
        let out = bench.step(moving: true)
        XCTAssertNil(out.warp, "taking the cursor to another display is the engine's job")
        XCTAssertNil(out.engine.jump)
        XCTAssertTrue(bench.run(0.5, moving: true).allSatisfy { $0.warp == nil && $0.engine.jump == nil })
        XCTAssertEqual(bench.layout.screen(containing: bench.cursor)?.id, "A")
        // Once the hand lets go, the engine takes the cursor across.
        let later = bench.run(1.5)
        XCTAssertEqual(later.compactMap { $0.engine.jump?.screenID }, ["B"])
        XCTAssertTrue(later.allSatisfy { $0.warp == nil })
    }

    func testAJumpAndAWarpNeverComeInTheSameStep() {
        // With no grace period for the mouse, the engine jumps even in the
        // step in which the hand reaches for it.
        var s = settings()
        s.mouseGrace = 0
        var bench = AssistBench(settings: s)
        bench.cursor = ScreenPoint(x: 100, y: 100)
        bench.look = ("A", 0.8, 0.7)
        bench.run(1.0)
        bench.look = ("B", 0.8, 0.7)
        // How many steps until the engine jumps?
        var trial = bench
        var steps = 0
        while trial.step().engine.jump == nil, steps < 40 { steps += 1 }
        XCTAssertLessThan(steps, 40)
        for _ in 0..<steps { XCTAssertNil(bench.step().engine.jump) }
        let out = bench.step(moving: true)
        XCTAssertEqual(out.engine.jump?.screenID, "B")
        XCTAssertNil(out.warp)

        // And no warp for a second after the jump, even with the look far
        // from where the cursor landed.
        XCTAssertEqual(bench.cursor, ScreenPoint(x: 1500, y: 400))
        var soon = bench
        soon.run(0.7)
        XCTAssertNil(soon.step(moving: true).warp, "0.75 s after the jump")
        var later = bench
        later.run(1.1)
        assertNear(later.step(moving: true).warp, 1800, 560, "1.15 s after the jump")
    }

    func testNoSecondWarpWithinASecond() {
        var bench = ready()
        XCTAssertNotNil(bench.step(moving: true).warp)
        bench.run(0.1, moving: true)
        // The user looks somewhere else, rests the hand and reaches again.
        bench.look = ("A", 0.2, 0.2)
        var soon = bench
        soon.run(0.7)
        XCTAssertNil(soon.step(moving: true).warp, "0.85 s after the first")
        var later = bench
        later.run(1.0)
        assertNear(later.step(moving: true).warp, 200, 160, "1.15 s after the first")
        XCTAssertEqual(later.assistant.assistStats.warps, 2)
    }

    func testNoWarpWhenTheLookIsNearTheCursor() {
        // 0.2 of the width away: the hand is quicker.
        var bench = AssistBench(settings: settings())
        bench.cursor = ScreenPoint(x: 600, y: 560)
        bench.look = ("A", 0.8, 0.7)
        bench.run(1.5)
        XCTAssertNil(bench.step(moving: true).warp)
        // 0.3 of the width away.
        var far = AssistBench(settings: settings())
        far.cursor = ScreenPoint(x: 500, y: 560)
        far.look = ("A", 0.8, 0.7)
        far.run(1.5)
        XCTAssertEqual(far.step(moving: true).warp, ScreenPoint(x: 800, y: 560))
    }

    func testNoWarpUntilTheLookIsSteady() {
        var bench = ready()
        bench.look = ("A", 0.3, 0.9)
        bench.run(0.15)
        let out = bench.step(moving: true)
        XCTAssertEqual(out.gaze?.steady, false)
        XCTAssertNil(out.warp)
    }

    func testNoWarpWhileTheCameraSeesNoFaceOrTheUserLooksAway() {
        var bench = ready()
        bench.look = nil
        bench.run(0.15)
        XCTAssertNil(bench.step(moving: true).warp, "an estimate kept over a gap is not acted on")
        var away = ready()
        away.features = [-0.6, -1.2, 0, 0, 0, 0]
        away.run(0.15)
        XCTAssertNil(away.step(moving: true).warp)
    }

    func testNoWarpWhenTheUserLookedAtTheCursorAllAlong() {
        // The user sits differently than during calibration: every estimate
        // is 0.3 of the width to the right of where they really look.
        var bench = AssistBench(settings: settings())
        bench.posture = [0.24, 0, 0, 0, 0, 0]
        bench.cursor = ScreenPoint(x: 100, y: 400)
        bench.look = ("A", 0.1, 0.5)
        // The hand works at the cursor while the user looks at it.
        bench.run(1.0, moving: true)
        let resting = bench.run(1.5)
        XCTAssertEqual(resting.last?.gaze?.u ?? 0, 0.4, accuracy: 1e-6, "the estimate is off, and far from the cursor")
        // The hand reaches again. The look has not moved: nothing appears.
        XCTAssertNil(bench.step(moving: true).warp)
        XCTAssertTrue(bench.run(0.5, moving: true).allSatisfy { $0.warp == nil })
        XCTAssertEqual(bench.assistant.assistStats.warps, 0)

        // Now the user looks half a display further right and reaches.
        bench.look = ("A", 0.6, 0.5)
        bench.run(1.0)
        assertNear(bench.step(moving: true).warp, 900, 400, "at the estimate, such as it is")
    }

    func testNoWarpOnADisplayTheCameraSeesAsSmall() {
        // Here a display is only 6 noise units wide: half its width is 3.
        func small(_ id: String, _ u: Double, _ v: Double) -> [Double] {
            [(id == "A" ? -0.5 : 0.3) + 0.12 * u, 0.075 - 0.15 * v, 0, 0, 0, 0]
        }
        let profile = assistProfile(assistModel(offsets: CalibrationPlan.preciseOffsets, seen: small))
        XCTAssertTrue(profile.isPrecise)
        var bench = AssistBench(settings: settings(), profile: profile)
        bench.seen = small
        bench.cursor = ScreenPoint(x: 400, y: 400)
        bench.look = ("A", 0.9, 0.5)
        let waiting = bench.run(1.5)
        XCTAssertEqual(waiting.last?.gaze?.steady, true)
        XCTAssertEqual(waiting.last?.gaze?.point, ScreenPoint(x: 900, y: 400))
        XCTAssertNil(bench.step(moving: true).warp, "half the width, but only 3 units of noise")
        // 0.7 of the width is 4.2 units.
        var far = AssistBench(settings: settings(), profile: profile)
        far.seen = small
        far.cursor = ScreenPoint(x: 200, y: 400)
        far.look = ("A", 0.9, 0.5)
        far.run(1.5)
        XCTAssertEqual(far.step(moving: true).warp, ScreenPoint(x: 900, y: 400))
    }

    func testALongPauseBetweenStepsIsNotAReach() {
        // The camera was off for a while (the screen was locked). Whatever the
        // mouse did in between, the first step afterwards moves nothing.
        var bench = ready()
        bench.t += 30
        XCTAssertNil(bench.step(moving: true).warp)
    }

    func testTypingDoesNotBringTheCursor() {
        var bench = ready()
        XCTAssertNil(bench.step(typing: true).warp)
        XCTAssertTrue(bench.run(0.5).allSatisfy { $0.warp == nil })
    }
}

// MARK: - Blinks and scrolling

final class AssistScrollTests: XCTestCase {
    private func settings() -> LookLeapSettings {
        var s = LookLeapSettings()
        s.blinkScroll = true
        return s
    }

    /// The user reading at (0.5, 0.4) of A, hands off, at `rate` measurements a second.
    private func reading(rate: Double = 30, _ settings: LookLeapSettings? = nil,
                         profile: CalibrationProfile? = preciseProfile()) -> AssistBench {
        var bench = AssistBench(settings: settings ?? self.settings(), profile: profile)
        bench.rate = rate
        bench.look = ("A", 0.5, 0.4)
        bench.run(1.5)
        return bench
    }

    /// The same user with scroll mode on.
    private func scrolling(rate: Double = 30, _ settings: LookLeapSettings? = nil) -> AssistBench {
        var bench = reading(rate: rate, settings)
        bench.doubleBlink()
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
        return bench
    }

    func testADoubleBlinkStartsScrollModeAtTwentyAndThirtyASecond() {
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            let outputs = bench.doubleBlink()
            XCTAssertEqual(outputs.last?.scrolling, true, "at \(rate) a second")
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
            XCTAssertTrue(outputs.allSatisfy { $0.scrollLines == 0 }, "nothing moves while the look stays put")
            XCTAssertTrue(outputs.allSatisfy { $0.warp == nil && $0.engine.jump == nil })
            // It starts when the second blink ends, not before.
            let first = outputs.firstIndex { $0.scrolling }!
            XCTAssertGreaterThan(Double(first) / rate, 0.39 + 0.2 + 0.39, "at \(rate) a second")
        }
    }

    func testASingleBlinkNeverDoesAnything() {
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            var outputs: [AssistOutput] = []
            for shut in [0.03, 0.1, 0.2, 0.3, 0.45, 0.7, 1.5, 4.0] {
                outputs += bench.blink(shut: shut)
                outputs += bench.run(2.0)
            }
            XCTAssertTrue(outputs.allSatisfy { !$0.scrolling && $0.scrollLines == 0 && $0.warp == nil })
            XCTAssertEqual(bench.assistant.assistStats, AssistStats())
        }
    }

    func testTwoOrdinaryBlinksInARowDoNothing() {
        // A natural pair: eyes shut for 30 ms each time.
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            for pause in [0.1, 0.2, 0.4] {
                let outputs = bench.doubleBlink(shut: 0.03, pause: pause) + bench.run(1.0)
                XCTAssertTrue(outputs.allSatisfy { !$0.scrolling }, "pause \(pause) at \(rate) a second")
            }
            // One deliberate blink next to an ordinary one is not the signal either.
            var outputs = bench.blink(shut: 0.3) + bench.run(0.2) + bench.blink(shut: 0.03) + bench.run(1.0)
            outputs += bench.blink(shut: 0.03) + bench.run(0.2) + bench.blink(shut: 0.3) + bench.run(1.0)
            XCTAssertTrue(outputs.allSatisfy { !$0.scrolling })
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 0)
        }
    }

    func testTwoDeliberateBlinksFarApartDoNothing() {
        var bench = reading()
        let outputs = bench.doubleBlink(shut: 0.3, pause: 1.2) + bench.run(1.0)
        XCTAssertTrue(outputs.allSatisfy { !$0.scrolling })
    }

    func testLookingLowerScrollsDownAndHigherUpAndTheMiddleHolds() {
        var bench = scrolling()
        func linesPerSecond(_ v: Double) -> Double {
            bench.look = ("A", 0.5, v)
            bench.run(2.0)  // the look settles
            return bench.run(1.0).reduce(0) { $0 + $1.scrollLines }
        }
        XCTAssertEqual(linesPerSecond(0.4), 0, "where the eyes were at the start")
        XCTAssertEqual(linesPerSecond(0.47), 0, "inside the dead zone")
        XCTAssertEqual(linesPerSecond(0.33), 0, "inside the dead zone")
        let slow = linesPerSecond(0.6)
        let faster = linesPerSecond(0.75)
        let fastest = linesPerSecond(0.95)
        XCTAssertGreaterThan(slow, 0, "lower moves the page down")
        XCTAssertEqual(slow, ScrollController.linesPerSecond(offset: 0.2), accuracy: 0.3)
        XCTAssertGreaterThan(faster, 2 * slow, "further is faster")
        XCTAssertEqual(fastest, ScrollController.fastest, accuracy: 1.0)
        let up = linesPerSecond(0.1)
        XCTAssertLessThan(up, 0, "higher moves the page up")
        XCTAssertEqual(up, -ScrollController.linesPerSecond(offset: 0.3), accuracy: 0.3)
        XCTAssertEqual(linesPerSecond(0.4), 0, "back at the start")
        XCTAssertTrue(bench.step().scrolling)
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
    }

    func testTheUserCanScrollOnFromTheLastLine() {
        // Scroll mode starts while reading at the very bottom; looking lower
        // still, past the edge of the display, scrolls down.
        var bench = AssistBench(settings: settings())
        bench.rate = 30
        bench.look = ("A", 0.5, 0.97)
        bench.run(1.5)
        bench.doubleBlink()
        bench.features = assistSeen("A", 0.5, 1.15)
        bench.run(1.0)
        let lines = bench.run(1.0).reduce(0) { $0 + $1.scrollLines }
        XCTAssertGreaterThan(lines, 0)
        XCTAssertTrue(bench.step().scrolling)
    }

    func testTheSpeedCurve() {
        XCTAssertEqual(ScrollController.linesPerSecond(offset: 0), 0)
        XCTAssertEqual(ScrollController.linesPerSecond(offset: 0.1), 0)
        XCTAssertEqual(ScrollController.linesPerSecond(offset: -0.1), 0)
        XCTAssertGreaterThan(ScrollController.linesPerSecond(offset: 0.12), 0)
        XCTAssertLessThan(ScrollController.linesPerSecond(offset: 0.15), 1, "slow just outside the dead zone")
        XCTAssertEqual(ScrollController.linesPerSecond(offset: 0.45), ScrollController.fastest)
        XCTAssertEqual(ScrollController.linesPerSecond(offset: 2), ScrollController.fastest)
        XCTAssertEqual(ScrollController.linesPerSecond(offset: -0.3), -ScrollController.linesPerSecond(offset: 0.3))
        var last = 0.0
        for i in 0...60 {
            let speed = ScrollController.linesPerSecond(offset: Double(i) / 100)
            XCTAssertGreaterThanOrEqual(speed, last)
            last = speed
        }
    }

    func testAnotherDoubleBlinkStopsAndAThirdStartsAgain() {
        var bench = scrolling()
        bench.look = ("A", 0.5, 0.7)
        bench.run(1.0)
        XCTAssertGreaterThan(bench.step().scrollLines, 0)
        let stop = bench.doubleBlink()
        XCTAssertEqual(stop.last?.scrolling, false)
        let after = bench.run(1.5)
        XCTAssertTrue(after.allSatisfy { !$0.scrolling && $0.scrollLines == 0 }, "it does not start again by itself")
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
        bench.doubleBlink()
        XCTAssertTrue(bench.step().scrolling)
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 2)
        // The page now moves around the new starting point (0.7): nothing here.
        XCTAssertEqual(bench.run(1.0).reduce(0) { $0 + $1.scrollLines }, 0)
    }

    func testAnyTouchOfTheMouseOrTheKeyboardStops() {
        var mouse = scrolling()
        XCTAssertTrue(mouse.step().scrolling)
        let moved = mouse.step(moving: true)
        XCTAssertFalse(moved.scrolling)
        XCTAssertEqual(moved.scrollLines, 0)

        var key = scrolling()
        XCTAssertFalse(key.step(typing: true).scrolling)

        var button = scrolling()
        button.buttonDown = true
        XCTAssertFalse(button.step().scrolling)

        // Hands that were busy just before the double blink: it does not start.
        var busy = reading()
        busy.step(typing: true)
        busy.doubleBlink(shut: 0.3, pause: 0.1)
        XCTAssertEqual(busy.assistant.assistStats.scrollSessions, 1, "0.5 s of quiet hands is enough")
        var typing = reading()
        typing.blink(shut: 0.3)
        typing.run(0.2)
        // A key is pressed while the eyes are shut for the second time.
        let lid = AssistSimulator.LidBlink(start: typing.t, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
        var count = 0
        while typing.t < lid.end {
            count += 1
            typing.openness = 0.3 * (0.25 + 0.75 * (1 - lid.closure(at: typing.t + 1 / typing.rate)))
            typing.step(typing: count == 8)
        }
        typing.openness = 0.3
        typing.run(0.4)
        XCTAssertEqual(typing.assistant.assistStats.scrollSessions, 0, "a key during the signal")
    }

    func testTheTouchThatStopsScrollingDoesNotAlsoBringTheCursor() {
        var s = settings()
        s.warpOnTouch = true
        var bench = reading(s)
        bench.cursor = ScreenPoint(x: 950, y: 750)
        bench.doubleBlink()
        XCTAssertTrue(bench.step().scrolling)
        let out = bench.step(moving: true)
        XCTAssertFalse(out.scrolling)
        XCTAssertNil(out.warp, "one touch, one effect")
        XCTAssertTrue(bench.run(0.5, moving: true).allSatisfy { $0.warp == nil })
    }

    func testALostFaceStopsAfterAboutASecond() {
        var bench = scrolling()
        bench.look = ("A", 0.5, 0.7)
        bench.run(1.0)
        bench.look = nil
        let gone = bench.run(1.3)
        XCTAssertTrue(gone[Int(0.6 * 30)].scrolling, "0.6 s without a face: still on")
        XCTAssertGreaterThan(gone[2].scrollLines, 0, "over a short gap the page keeps moving")
        XCTAssertEqual(gone[Int(0.6 * 30)].scrollLines, 0, "then it waits")
        XCTAssertFalse(gone.last!.scrolling)
        bench.look = ("A", 0.5, 0.7)
        XCTAssertTrue(bench.run(1.0).allSatisfy { !$0.scrolling && $0.scrollLines == 0 }, "and stays off")
    }

    func testAShortGapDoesNotStop() {
        var bench = scrolling()
        bench.look = nil
        bench.run(0.5)
        bench.look = ("A", 0.5, 0.4)
        XCTAssertTrue(bench.run(1.0).allSatisfy { $0.scrolling })
    }

    func testLookingAwayStopsAfterAboutASecond() {
        var bench = scrolling()
        bench.features = [-0.6, -1.2, 0, 0, 0, 0]
        let away = bench.run(1.3)
        XCTAssertEqual(away[3].engine.status, .lookingAway)
        XCTAssertTrue(away[Int(0.6 * 30)].scrolling)
        XCTAssertTrue(away.allSatisfy { $0.scrollLines == 0 }, "a phone on the desk is not 'lower'")
        XCTAssertFalse(away.last!.scrolling)
    }

    func testTurningToAnotherDisplayStops() {
        var bench = scrolling()
        bench.look = ("B", 0.5, 0.4)
        let outputs = bench.run(1.0)
        let jump = outputs.firstIndex { $0.engine.jump != nil }
        XCTAssertNotNil(jump, "the engine takes the cursor to B as it always does")
        XCTAssertFalse(outputs[jump!].scrolling, "and scroll mode ends in that step")
        XCTAssertTrue(outputs.allSatisfy { $0.scrollLines == 0 })
        XCTAssertTrue(outputs[jump!...].allSatisfy { !$0.scrolling })
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
    }

    func testEyelidsThatLowerSlowlyAreNotABlink() {
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            var outputs: [AssistOutput] = []
            // Twice: the lids come down to 40% over 0.6 s, stay a little and
            // come up again over 0.6 s. Slow enough for eyes that follow a
            // page down, far too slow for a blink.
            for _ in 0..<2 {
                for (from, to, seconds) in [(1.0, 0.4, 0.6), (0.4, 0.4, 0.3), (0.4, 1.0, 0.6), (1.0, 1.0, 0.3)] {
                    let start = bench.t
                    while bench.t < start + seconds - 1e-9 {
                        let part = min((bench.t + 1 / rate - start) / seconds, 1)
                        bench.openness = 0.3 * (from + (to - from) * part)
                        outputs.append(bench.step())
                    }
                }
            }
            XCTAssertTrue(outputs.allSatisfy { !$0.scrolling }, "at \(rate) a second")
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 0)
            // The detector is none the worse for it: the signal still works.
            bench.openness = 0.3
            bench.run(2.0)
            bench.doubleBlink()
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1, "at \(rate) a second")
        }
    }

    func testEyesThatLookDownAndStayThereAreNotABlink() {
        var bench = reading()
        var outputs: [AssistOutput] = []
        // Down to the keyboard in a tenth of a second, three seconds there, up again; twice.
        for _ in 0..<2 {
            bench.openness = 0.3 * 0.45
            outputs += bench.run(3.0)
            bench.openness = 0.3
            outputs += bench.run(0.5)
        }
        XCTAssertTrue(outputs.allSatisfy { !$0.scrolling })
        // And a user who goes on with lowered lids can still give the signal.
        bench.openness = 0.3 * 0.45
        bench.run(6.0)
        let lowered = 0.3 * 0.45
        for _ in 0..<2 {
            let lid = AssistSimulator.LidBlink(start: bench.t, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
            while bench.t < lid.end {
                bench.openness = lowered * (0.25 + 0.75 * (1 - lid.closure(at: bench.t + 1 / bench.rate)))
                bench.step()
            }
            bench.openness = lowered
            bench.run(0.2)
        }
        XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1)
    }

    func testMissingEyeReadingsStartNothing() {
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            var outputs: [AssistOutput] = []
            // Glare on glasses: the reading comes and goes in the rhythm of a
            // double blink, and for longer stretches.
            for gap in [0.1, 0.3, 0.5, 2.0] {
                for _ in 0..<3 {
                    bench.openness = nil
                    outputs += bench.run(gap)
                    bench.openness = 0.3
                    outputs += bench.run(0.2)
                }
            }
            // Never any reading at all.
            bench.openness = nil
            outputs += bench.run(5.0)
            XCTAssertTrue(outputs.allSatisfy { !$0.scrolling && $0.scrollLines == 0 }, "at \(rate) a second")
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 0)

            // Readings that go missing while the eyes are shut hide the blink
            // instead of inventing one: two blinks of which nothing was seen
            // but a single shut frame each.
            bench.openness = 0.3
            bench.run(2.0)
            for _ in 0..<2 {
                bench.openness = 0.3 * 0.25
                outputs.append(bench.step())
                bench.openness = nil
                outputs += bench.run(0.3)
                bench.openness = 0.3
                outputs += bench.run(0.2)
            }
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 0, "at \(rate) a second")
        }
    }

    func testMissingEyeReadingsStopNothing() {
        var bench = scrolling()
        bench.look = ("A", 0.5, 0.7)
        bench.openness = nil
        let outputs = bench.run(4.0)
        XCTAssertTrue(outputs.allSatisfy { $0.scrolling })
        XCTAssertGreaterThan(outputs.reduce(0) { $0 + $1.scrollLines }, 10, "and the page goes on moving")
        // The reading comes back: still on, and the signal still stops it.
        bench.openness = 0.3
        XCTAssertTrue(bench.run(1.0).allSatisfy { $0.scrolling })
        bench.doubleBlink()
        XCTAssertFalse(bench.step().scrolling)
    }

    func testAFewMissingReadingsDoNotHideTheSignal() {
        // One reading in the middle of each blink is missing.
        for rate in [20.0, 30.0] {
            var bench = reading(rate: rate)
            for _ in 0..<2 {
                let lid = AssistSimulator.LidBlink(start: bench.t, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
                var count = 0
                while bench.t < lid.end {
                    count += 1
                    bench.openness = count == 5 ? nil : 0.3 * (0.25 + 0.75 * (1 - lid.closure(at: bench.t + 1 / rate)))
                    bench.step()
                }
                bench.openness = 0.3
                bench.run(0.2)
            }
            bench.run(0.3)
            XCTAssertEqual(bench.assistant.assistStats.scrollSessions, 1, "at \(rate) a second")
        }
    }

    func testNothingWithTheSwitchOffOrWithoutAFinerCalibration() {
        var off = reading(LookLeapSettings())
        XCTAssertTrue(off.doubleBlink().allSatisfy { !$0.scrolling })
        var coarse = reading(profile: standardProfile())
        XCTAssertTrue(coarse.doubleBlink().allSatisfy { !$0.scrolling })
        XCTAssertEqual(coarse.assistant.assistStats.scrollSessions, 0)
    }

    func testSwitchingOffStopsAtOnce() {
        var bench = scrolling()
        bench.look = ("A", 0.5, 0.8)
        bench.run(1.0)
        XCTAssertGreaterThan(bench.step().scrollLines, 0)
        bench.assistant.update(settings: LookLeapSettings())
        let out = bench.step()
        XCTAssertFalse(out.scrolling)
        XCTAssertEqual(out.scrollLines, 0)
        // A new calibration and a reset end it too.
        var again = scrolling()
        again.assistant.update(profile: preciseProfile())
        XCTAssertFalse(again.step().scrolling)
        var third = scrolling()
        third.assistant.reset()
        XCTAssertFalse(third.step().scrolling)
    }

    func testTheRhythmWhileBlinksMustBeSeen() {
        // Off: the engine's own rhythm, untouched.
        var off = reading(LookLeapSettings())
        var out = off.step()
        XCTAssertEqual(out.nextInterval, out.engine.nextInterval)
        XCTAssertEqual(out.nextInterval, off.assistant.engine.idleInterval)
        XCTAssertTrue(out.allowStillFrameReuse)

        // On: at least twenty analyses a second, and every frame analysed.
        var on = reading()
        out = on.step()
        XCTAssertEqual(out.engine.nextInterval, on.assistant.engine.idleInterval)
        XCTAssertEqual(out.nextInterval, 1.0 / 20.0)
        XCTAssertFalse(out.allowStillFrameReuse)
        // Never slower than the engine wants.
        on.look = ("B", 0.5, 0.5)
        out = on.step()
        XCTAssertLessThanOrEqual(out.nextInterval, out.engine.nextInterval)
        XCTAssertLessThanOrEqual(out.nextInterval, 1.0 / 20.0)

        // Scroll mode: thirty a second.
        var scroll = scrolling()
        out = scroll.step()
        XCTAssertTrue(out.scrolling)
        XCTAssertEqual(out.nextInterval, 1.0 / 30.0)
        XCTAssertFalse(out.allowStillFrameReuse)
        scroll.step(moving: true)
        XCTAssertEqual(scroll.step().nextInterval, 1.0 / 20.0)

        // On, but with a calibration that cannot place a look: blinks could
        // start nothing, so nothing is spent on watching them.
        var coarse = reading(profile: standardProfile())
        out = coarse.step()
        XCTAssertEqual(out.nextInterval, out.engine.nextInterval)
        XCTAssertTrue(out.allowStillFrameReuse)
    }
}

// MARK: - The blink detector by itself

final class BlinkDetectorTests: XCTestCase {
    /// Feeds the detector a lid that blinks as given, `rate` times a second.
    private func watch(_ blinks: [AssistSimulator.LidBlink], rate: Double, until end: Double, offset: Double = 0)
        -> (seen: [Blink], doubles: Int)
    {
        var plain = BlinkDetector()
        var double = DoubleBlinkDetector()
        var seen: [Blink] = []
        var doubles = 0
        var frame = 0
        while true {
            let t = offset + Double(frame) / rate
            frame += 1
            if t > end { break }
            let closure = blinks.map { $0.closure(at: t) }.max() ?? 0
            let reading = 0.3 * (0.25 + 0.75 * (1 - closure))
            if let blink = plain.note(openness: reading, at: t) { seen.append(blink) }
            if double.note(openness: reading, at: t) { doubles += 1 }
        }
        return (seen, doubles)
    }

    func testABlinkIsTimedToWithinAFrameAtTwentyAndThirtyASecond() {
        for rate in [20.0, 30.0] {
            for shut in [0.03, 0.15, 0.3, 0.5] {
                for offset in [0.0, 0.011, 0.023, 0.037] {
                    let lid = AssistSimulator.LidBlink(start: 2, down: 0.09, shut: shut, up: 0.19, depth: 1)
                    let result = watch([lid], rate: rate, until: 4, offset: offset)
                    XCTAssertEqual(result.seen.count, 1, "shut \(shut) at \(rate) a second")
                    guard let blink = result.seen.first else { continue }
                    // From 60% shut on the way down to 53% open on the way up:
                    // the last 39 ms of closing, the time shut, the first 60 ms of opening.
                    let expected = shut + 0.039 + 0.060
                    XCTAssertEqual(blink.duration, expected, accuracy: 1 / rate, "shut \(shut) at \(rate) a second")
                    XCTAssertEqual(result.doubles, 0)
                }
            }
        }
    }

    func testThePairIsRecognisedAtTwentyAndThirtyASecond() {
        for rate in [20.0, 30.0] {
            for offset in [0.0, 0.013, 0.029] {
                let first = AssistSimulator.LidBlink(start: 2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
                let second = AssistSimulator.LidBlink(start: first.end + 0.2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
                let result = watch([first, second], rate: rate, until: 5, offset: offset)
                XCTAssertEqual(result.seen.count, 2)
                XCTAssertEqual(result.doubles, 1, "at \(rate) a second")

                // Three in a row are one signal, not two.
                let third = AssistSimulator.LidBlink(start: second.end + 0.2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
                XCTAssertEqual(watch([first, second, third], rate: rate, until: 6, offset: offset).doubles, 1)
                // Four are two.
                let fourth = AssistSimulator.LidBlink(start: third.end + 0.2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
                XCTAssertEqual(watch([first, second, third, fourth], rate: rate, until: 7, offset: offset).doubles, 2)
            }
        }
    }

    func testALidThatComesDownSlowlyIsNoBlink() {
        // Down to 40% over 0.6 s, a moment there, up again over 0.6 s.
        for rate in [20.0, 30.0] {
            func openness(_ t: Double, down: Double) -> Double {
                let x = t - 2
                if x < 0 { return 1 }
                if x < down { return 1 - 0.6 * x / down }
                if x < down + 0.3 { return 0.4 }
                if x < down + 0.3 + 0.6 { return 0.4 + 0.6 * (x - down - 0.3) / 0.6 }
                return 1
            }
            for (down, blinks) in [(0.6, 0), (0.08, 1)] {
                var detector = BlinkDetector()
                var seen = 0
                var frame = 0
                while Double(frame) / rate < 5 {
                    let t = Double(frame) / rate
                    if detector.note(openness: 0.3 * openness(t, down: down), at: t) != nil { seen += 1 }
                    frame += 1
                }
                XCTAssertEqual(seen, blinks, "down in \(down) s at \(rate) a second")
            }
        }
    }

    func testAHalfClosedLidIsNoBlink() {
        let half = AssistSimulator.LidBlink(start: 2, down: 0.09, shut: 0.3, up: 0.19, depth: 0.5)
        XCTAssertEqual(watch([half], rate: 30, until: 4).seen.count, 0)
    }

    func testOpennessIsRelativeToThePerson() {
        // Narrow eyes and wide eyes blink alike.
        for open in [0.12, 0.3, 0.55] {
            var detector = DoubleBlinkDetector()
            var doubles = 0
            let first = AssistSimulator.LidBlink(start: 2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
            let second = AssistSimulator.LidBlink(start: first.end + 0.2, down: 0.09, shut: 0.3, up: 0.19, depth: 1)
            var t = 0.0
            while t < 5 {
                let closure = max(first.closure(at: t), second.closure(at: t))
                if detector.note(openness: open * (0.25 + 0.75 * (1 - closure)), at: t) { doubles += 1 }
                t += 1.0 / 30
            }
            XCTAssertEqual(doubles, 1, "open eyes read \(open)")
        }
    }

    func testReadingsThatAreNotNumbersAreIgnored() {
        var detector = BlinkDetector()
        XCTAssertNil(detector.note(openness: 0.3, at: 0))
        XCTAssertNil(detector.note(openness: .nan, at: 0.05))
        XCTAssertNil(detector.note(openness: -1, at: 0.1))
        XCTAssertNil(detector.note(openness: .infinity, at: 0.15))
        XCTAssertNil(detector.note(openness: 0.3, at: 0.2))
        XCTAssertFalse(detector.isBlinking(at: 0.2))
        // A reading from the past changes nothing either.
        XCTAssertNil(detector.note(openness: 0.01, at: 0.1))
        XCTAssertFalse(detector.isBlinking(at: 0.2))
    }
}

// MARK: - Follow inside a display

final class FollowInsideTests: XCTestCase {
    private func bench(_ change: (inout LookLeapSettings) -> Void = { _ in }, profile: CalibrationProfile? = preciseProfile()) -> AssistBench {
        var s = LookLeapSettings()
        s.followInside = true
        change(&s)
        var bench = AssistBench(settings: s, profile: profile)
        bench.look = ("A", 0.5, 0.5)
        bench.run(1.5)
        return bench
    }

    func testTheCursorFollowsTheLookFromOnePlaceToAnother() {
        var b = bench()
        XCTAssertEqual(b.cursor, ScreenPoint(x: 500, y: 400), "already there: nothing moves")
        for place in [(0.2, 0.2), (0.8, 0.3), (0.5, 0.8)] {
            b.look = ("A", place.0, place.1)
            let moves = b.run(1.2).compactMap { $0.warp }
            XCTAssertEqual(moves.count, 1, "one move for one look")
            XCTAssertLessThan(b.cursor.distance(to: ScreenPoint(x: 1000 * place.0, y: 800 * place.1)), 40)
        }
        XCTAssertEqual(b.assistant.assistStats.follows, 3)
        XCTAssertEqual(b.assistant.assistStats.warps, 0)
    }

    func testItMovesOnlyOnceTheLookHasComeToRest() {
        var b = bench()
        b.look = ("A", 0.2, 0.2)
        XCTAssertTrue(b.run(0.3).allSatisfy { $0.warp == nil }, "a glance is not a look")
        b.look = ("A", 0.5, 0.5)
        XCTAssertTrue(b.run(1.5).allSatisfy { $0.warp == nil })
    }

    func testSmallMovementsOfReadingMoveNothing() {
        var b = bench()
        for u in stride(from: 0.44, through: 0.56, by: 0.02) {
            b.look = ("A", u, 0.52)
            XCTAssertTrue(b.run(0.5).allSatisfy { $0.warp == nil })
        }
    }

    func testTheHandAlwaysWins() {
        var b = bench()
        b.look = ("A", 0.2, 0.2)
        XCTAssertTrue(b.run(2.0, moving: true).allSatisfy { $0.warp == nil }, "never while the mouse moves")
        // The hand leaves the cursor somewhere else while the user looks at (0.2, 0.2).
        b.cursor = ScreenPoint(x: 700, y: 600)
        XCTAssertTrue(b.run(3.0).allSatisfy { $0.warp == nil }, "the hand's choice stands while the look rests")
        b.look = ("A", 0.7, 0.2)
        XCTAssertEqual(b.run(1.5).compactMap { $0.warp }.count, 1, "a new look is followed again")
    }

    func testNotWhileTypingOrDragging() {
        var b = bench()
        b.look = ("A", 0.2, 0.2)
        for _ in 0..<60 { XCTAssertNil(b.step(typing: true).warp) }
        var d = bench()
        d.buttonDown = true
        d.look = ("A", 0.2, 0.2)
        XCTAssertTrue(d.run(2).allSatisfy { $0.warp == nil })
    }

    func testAPostureThatIsOffDoesNotPullTheCursorAway() {
        // Everything reads a quarter of the display further right than it is.
        var b = bench()
        b.run(0.2, moving: true)
        b.posture[0] = 0.02
        XCTAssertTrue(b.run(3).allSatisfy { $0.warp == nil })
    }

    func testOffByDefaultAndNeedsNineDots() {
        XCTAssertFalse(LookLeapSettings().followInside)
        var off = AssistBench()
        off.run(1.5)
        off.look = ("A", 0.1, 0.1)
        XCTAssertTrue(off.run(2).allSatisfy { $0.warp == nil })
        var five = bench(profile: standardProfile())
        five.look = ("A", 0.1, 0.1)
        XCTAssertTrue(five.run(2).allSatisfy { $0.warp == nil })
        XCTAssertTrue(five.assistant.isHeldBackByCalibration)
        XCTAssertFalse(bench().assistant.isHeldBackByCalibration)
        XCTAssertFalse(AssistBench(profile: standardProfile()).assistant.isHeldBackByCalibration, "no switch on: nothing held back")
    }

    func testAJumpToAnotherDisplayIsThenCorrectedToTheLook() {
        var b = bench()
        b.look = ("B", 0.8, 0.2)
        b.run(2.5)
        XCTAssertLessThan(b.cursor.distance(to: ScreenPoint(x: 1800, y: 160)), 40)
    }

    func testNeverInScrollMode() {
        var b = bench { $0.blinkScroll = true }
        b.assistant.toggleScroll()
        b.run(0.5)
        b.look = ("A", 0.5, 0.9)
        let out = b.run(2)
        XCTAssertTrue(out.allSatisfy { $0.warp == nil && $0.scrolling })
        XCTAssertGreaterThan(out.reduce(0) { $0 + $1.scrollLines }, 5)
    }
}

// MARK: - The scroll shortcut

final class ScrollShortcutTests: XCTestCase {
    private func bench() -> AssistBench {
        var s = LookLeapSettings()
        s.blinkScroll = true
        var b = AssistBench(settings: s)
        b.rate = 30
        b.look = ("A", 0.5, 0.4)
        b.run(1.5)
        return b
    }

    func testTheShortcutStartsAndEndsScrollMode() {
        var b = bench()
        b.assistant.toggleScroll()
        XCTAssertTrue(b.step(typing: true).scrolling, "the key press of the shortcut itself does not stand in the way")
        XCTAssertEqual(b.run(1).last?.scrolling, true)
        b.look = ("A", 0.5, 0.8)
        XCTAssertGreaterThan(b.run(1.5).reduce(0) { $0 + $1.scrollLines }, 5)
        b.assistant.toggleScroll()
        XCTAssertFalse(b.step(typing: true).scrolling)
        XCTAssertEqual(b.assistant.assistStats.scrollSessions, 1)
    }

    func testAKeyAfterwardsStillEndsIt() {
        var b = bench()
        b.assistant.toggleScroll()
        b.step(typing: true)
        b.run(1.2)
        XCTAssertFalse(b.step(typing: true).scrolling)
    }

    func testItWorksWhenTheEyesCannotBeRead() {
        var b = bench()
        b.openness = nil
        b.assistant.toggleScroll()
        XCTAssertTrue(b.step().scrolling)
    }

    func testNothingWithTheSwitchOff() {
        var b = AssistBench()
        b.run(1)
        b.assistant.toggleScroll()
        XCTAssertTrue(b.run(1).allSatisfy { !$0.scrolling })
    }

    func testTheDeadZoneGrowsWithTheCamerasNoise() {
        var sure = ScrollController(), unsure = ScrollController()
        sure.start(on: "A", height: 0.4, noiseUnits: 30, now: 0)
        unsure.start(on: "A", height: 0.4, noiseUnits: 5, now: 0)
        func reading(_ h: Double) -> GazeReading {
            GazeReading(estimate: GazeEstimate(screenID: "A", point: ScreenPoint(x: 0, y: 0), u: 0.5, v: h, steady: true), fresh: true, height: h)
        }
        for i in 1...20 { _ = sure.step(reading: reading(0.4), now: 0.05 * Double(i)); _ = unsure.step(reading: reading(0.4), now: 0.05 * Double(i)) }
        XCTAssertGreaterThan(sure.step(reading: reading(0.58), now: 1.05), 0)
        XCTAssertEqual(unsure.step(reading: reading(0.58), now: 1.05), 0)
        XCTAssertGreaterThan(unsure.step(reading: reading(0.75), now: 1.1), 0)
    }
}

// MARK: - Where on a display: head alone, or head and eyes

final class PlaceModelTests: XCTestCase {
    private func model(eyes: (Double, Double, Int) -> (Double, Double)) -> GazeModel {
        var targets: [TargetStats] = []
        for (s, id) in ["A", "B"].enumerated() {
            for (n, o) in CalibrationPlan.preciseOffsets.enumerated() {
                let e = eyes(o.u, o.v, n)
                // The head does little of the look and does it unevenly.
                let off = [0.05, -0.04, 0.02, -0.05, 0.04, -0.02, 0.05, -0.03, 0.01][n]
                targets.append(TargetStats(
                    screenID: id, u: o.u, v: o.v,
                    mean: [Double(s) - 0.5 + 0.3 * o.u + off, 0.2 - 0.3 * o.v + off, 0, 0, e.0, e.1],
                    variance: [Double](repeating: 0.0001, count: 6), count: 20
                ))
            }
        }
        return GazeModel.fit(targets: targets, featureSet: FeatureSet.candidates[0])!
    }

    func testTheEyesTakePartWhenTheyHelp() {
        let places = PlaceModel(model { u, v, _ in (0.4 * u, 0.4 * v) })
        XCTAssertTrue(places.usesEyes(on: "A"))
    }

    func testTheEyesStayOutWhenTheyDoNotHelp() {
        let noise = [0.1, -0.2, 0.15, 0.05, -0.1, 0.2, -0.15, 0.0, -0.05]
        let places = PlaceModel(model { _, _, n in (noise[n], -noise[n]) })
        XCTAssertFalse(places.usesEyes(on: "A"))
        XCTAssertNotNil(places.model(for: "A"))
        XCTAssertNil(places.model(for: "nowhere"))
    }
}
