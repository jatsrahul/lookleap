import CoreGraphics
import CoreVideo
import Foundation
import LookLeapCore
import XCTest
@testable import LookLeapMac

// The recorded footage in Fixtures/clips and its script, scenario.json, are
// what the app's own end-to-end run (`--autotest`) plays. These tests run the
// same script without any window or the real cursor: Apple's face analysis on
// every frame, the engine, and a made-up cursor that goes where the engine
// sends it. A change in the vision code or the engine that breaks the
// journey shows up here within seconds.

/// The clips folder inside the test bundle, and the script that goes with it.
private func footage() throws -> (scenario: Scenario, folder: URL) {
    let file = try XCTUnwrap(
        Bundle.module.url(forResource: "scenario", withExtension: "json", subdirectory: "Fixtures/clips"),
        "missing Fixtures/clips/scenario.json"
    )
    let scenario = try Scenario.load(from: file)
    return (scenario, file.deletingLastPathComponent())
}

final class ScenarioTests: XCTestCase {
    private let analyzer = FaceAnalyzer()
    // A picture always measures the same, and the script shows many frames
    // more than once, so each frame is analysed only the first time.
    private var measuredFrames: [String: FaceSample] = [:]
    private var facelessFrames = Set<String>()

    /// What the camera would have measured in one frame of footage; nil when
    /// no face is found in it (the engine is then told "no face").
    private func reading(_ folder: URL, _ clip: String, _ number: Int, at time: TimeInterval) throws -> FaceSample? {
        let key = "\(clip)/\(number)"
        if facelessFrames.contains(key) { return nil }
        if var known = measuredFrames[key] {
            known.time = time
            return known
        }
        let url = Scenario.frameURL(in: folder, clip: clip, number: number)
        let image = try XCTUnwrap(ReplayFrames.image(at: url), "frame \(number) of clip \(clip) cannot be read")
        guard let sample = analyzer.analyze(cgImage: image, time: time) else {
            facelessFrames.insert(key)
            return nil
        }
        measuredFrames[key] = sample
        return sample
    }

    /// Two displays side by side, like the two halves the app is given.
    private let layout = TestLayout.halves(of: ScreenRect(x: 0, y: 0, width: 1920, height: 1080))

    /// Calibrates from the footage: each screen's stretch is handed out
    /// evenly among that screen's five dots.
    private func calibrate(_ scenario: Scenario, _ folder: URL) throws -> CalibrationProfile {
        let points = CalibrationPlan.points(for: layout)
        var recorder = CalibrationRecorder(points: points)
        let screens = Scenario.screenIDs(in: layout)
        for (offset, screenID) in screens.enumerated() {
            let stretch = try XCTUnwrap(
                scenario.calibration[offset + 1], "scenario.json has no calibration footage for screen \(offset + 1)"
            )
            var dots: [Int] = []
            for index in points.indices where points[index].screenID == screenID {
                dots.append(index)
            }
            XCTAssertEqual(dots.count, 5, "five dots per screen")

            var measured: [FaceSample?] = []
            for (position, number) in Scenario.frameNumbers(of: stretch).enumerated() {
                measured.append(try reading(folder, stretch.clip, number, at: Double(position) * 0.1))
            }
            let found = measured.filter { $0 != nil }.count
            print("SCENARIO calibration screen \(offset + 1): clip \(stretch.clip) \(stretch.from)-\(stretch.to), "
                + "\(measured.count) frames, a face in \(found)")

            // First each dot gets its own fifth of the stretch. A short
            // stretch leaves a dot with fewer readings than calibration asks
            // for (13 frames are 2 or 3 per dot; it wants 6), so the dots then
            // also take the fifth of the dot before them, and so on, until
            // every dot has enough or has seen the whole stretch.
            let shares = Scenario.shares(of: measured.count, among: dots.count)
            var round = 0
            while round < dots.count {
                for (slot, share) in shares.enumerated() {
                    let dot = dots[(slot + round) % dots.count]
                    for index in share {
                        if let sample = measured[index] { recorder.add(sample, toPoint: dot) }
                    }
                }
                round += 1
                var enough = true
                for dot in dots where !recorder.hasEnough(forPoint: dot) { enough = false }
                if enough { break }
            }
        }

        switch GazeModel.train(recorder: recorder) {
        case .success(let fit):
            print(String(
                format: "SCENARIO calibration: grade=%@ accuracy=%.3f features=%@",
                fit.quality.grade.rawValue, fit.quality.accuracy, fit.quality.featureSet
            ))
            return CalibrationProfile(
                layoutSignature: layout.signature, cameraID: "footage", createdAt: Date(),
                model: fit.model, quality: fit.quality
            )
        case .failure(let error):
            XCTFail("calibration from the footage failed: \(error.description)")
            throw error
        }
    }

    func testTheFootageDrivesTheEngineThroughTheScenario() throws {
        let (scenario, folder) = try footage()
        let profile = try calibrate(scenario, folder)
        var engine = LookLeapEngine(settings: LookLeapSettings(), profile: profile)
        let screens = Scenario.screenIDs(in: layout)
        // The app's own run starts with the cursor in the middle of the right half.
        var cursor = try XCTUnwrap(layout.screen(withID: screens[1])).frame.center

        var failed: [String] = []
        var frame = 0
        for step in scenario.steps {
            var jumps: [Scenario.Jump] = []
            let began = Double(frame) * 0.1
            for number in Scenario.frameNumbers(of: step.stretch) {
                // One frame every tenth of a second, as the footage was recorded.
                let now = Double(frame) * 0.1
                frame += 1
                let sample = try reading(folder, step.stretch.clip, number, at: now)
                let output = engine.step(
                    sample: sample, now: now, environment: EngineContext(layout: layout, cursor: cursor)
                )
                if let jump = output.jump {
                    cursor = jump.point
                    jumps.append(Scenario.Jump(
                        seconds: now - began,
                        screen: Scenario.screenNumber(of: jump.screenID, in: layout) ?? 0
                    ))
                }
            }
            let end = Scenario.screenNumber(of: layout.screen(containing: cursor)?.id, in: layout)
            let passed = Scenario.passes(step.expect, jumps: jumps.map { $0.screen }, endScreen: end)
            print(Scenario.line(name: step.name, expect: step.expect, jumps: jumps, endScreen: end, passed: passed))
            if !passed { failed.append(step.name) }
        }
        XCTAssertTrue(failed.isEmpty, "steps that did not go as scenario.json says: \(failed)")
    }

    func testTheScriptIsReadAsWritten() throws {
        let (scenario, folder) = try footage()
        XCTAssertEqual(scenario.framesPerSecond, 10)
        XCTAssertEqual(scenario.calibration[1], Scenario.Stretch(clip: "A", from: 11, to: 47))
        XCTAssertEqual(scenario.calibration[2], Scenario.Stretch(clip: "B", from: 61, to: 73))
        XCTAssertEqual(scenario.steps.count, 12)
        XCTAssertEqual(scenario.steps[0].expect, .screen(1))
        XCTAssertEqual(scenario.steps[3].expect, .stay)
        XCTAssertEqual(scenario.steps[8].expect, .any)
        XCTAssertEqual(scenario.steps[1].stretch, Scenario.Stretch(clip: "B", from: 59, to: 73, repeatLast: 10))
        // Every frame the script names is in the bundle.
        var stretches = scenario.steps.map { $0.stretch }
        stretches.append(contentsOf: scenario.calibration.values)
        for stretch in stretches {
            for url in Scenario.frameURLs(of: stretch, in: folder) {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path)
            }
        }
    }

    func testRepeatLastGoesRoundTheLastSixFrames() {
        let plain = Scenario.Stretch(clip: "A", from: 3, to: 6)
        XCTAssertEqual(Scenario.frameNumbers(of: plain), [3, 4, 5, 6])
        let held = Scenario.Stretch(clip: "B", from: 17, to: 33, repeatLast: 10)
        XCTAssertEqual(
            Scenario.frameNumbers(of: held),
            Array(17...33) + [28, 29, 30, 31, 32, 33, 28, 29, 30, 31]
        )
        // A range shorter than six frames is gone round as a whole.
        let short = Scenario.Stretch(clip: "C", from: 66, to: 67, repeatLast: 3)
        XCTAssertEqual(Scenario.frameNumbers(of: short), [66, 67, 66, 67, 66])
        XCTAssertEqual(
            Scenario.frameURL(in: URL(fileURLWithPath: "/clips"), clip: "A", number: 7).path, "/clips/A/f007.jpg"
        )
    }

    func testSharesCoverEverythingOnce() {
        XCTAssertEqual(Scenario.shares(of: 20, among: 5), [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9, 10, 11], [12, 13, 14, 15], [16, 17, 18, 19]])
        let uneven = Scenario.shares(of: 41, among: 5)
        XCTAssertEqual(uneven.map { $0.count }, [8, 8, 8, 8, 9])
        XCTAssertEqual(uneven.flatMap { $0 }, Array(0..<41))
        XCTAssertEqual(Scenario.shares(of: 3, among: 5).flatMap { $0 }, [0, 1, 2])
    }

    func testJudging() {
        // A numbered screen: the cursor ends there and never jumped anywhere else.
        XCTAssertTrue(Scenario.passes(.screen(1), jumps: [1], endScreen: 1))
        XCTAssertTrue(Scenario.passes(.screen(1), jumps: [], endScreen: 1), "already there counts")
        XCTAssertFalse(Scenario.passes(.screen(1), jumps: [2, 1], endScreen: 1), "a detour does not")
        XCTAssertFalse(Scenario.passes(.screen(2), jumps: [], endScreen: 1))
        XCTAssertFalse(Scenario.passes(.screen(2), jumps: [2], endScreen: nil))
        // Stay: no jump at all.
        XCTAssertTrue(Scenario.passes(.stay, jumps: [], endScreen: 2))
        XCTAssertFalse(Scenario.passes(.stay, jumps: [2], endScreen: 2))
        // Any: reported, never judged.
        XCTAssertTrue(Scenario.passes(.any, jumps: [1, 2, 1], endScreen: nil))
        XCTAssertFalse(Scenario.Expectation.any.isJudged)
        XCTAssertEqual(
            Scenario.line(
                name: "turn", expect: .screen(2), jumps: [Scenario.Jump(seconds: 0.52, screen: 2)],
                endScreen: 2, passed: true
            ),
            "SCENARIO turn: expect=2 jumps=[2@0.5s] end=2 PASS"
        )
    }

    func testAScriptWithMistakesIsRefused() {
        XCTAssertThrowsError(try Scenario.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try Scenario.parse(Data("{\"steps\": []}".utf8)))
        let backwards = "{\"steps\": [{\"name\": \"x\", \"clip\": \"A\", \"from\": 9, \"to\": 3, \"expect\": 1}]}"
        XCTAssertThrowsError(try Scenario.parse(Data(backwards.utf8)))
        let unknown = "{\"steps\": [{\"name\": \"x\", \"clip\": \"A\", \"from\": 1, \"to\": 3, \"expect\": \"jump\"}]}"
        XCTAssertThrowsError(try Scenario.parse(Data(unknown.utf8)))
    }
}

final class ReplayTests: XCTestCase {
    /// A frame of footage in which the person faces a screen: the middle of
    /// the first screen's calibration stretch.
    private func frame() throws -> CGImage {
        let (scenario, folder) = try footage()
        let stretch = try XCTUnwrap(scenario.calibration[1])
        let url = Scenario.frameURL(in: folder, clip: stretch.clip, number: (stretch.from + stretch.to) / 2)
        return try XCTUnwrap(ReplayFrames.image(at: url))
    }

    /// A replayed frame reaches the analyzer the way a camera frame does, as
    /// a pixel buffer, and the analyzer makes the same of it as of the picture.
    func testAReplayedFrameIsAPixelBufferTheAnalyzerCanRead() throws {
        let image = try frame()
        let buffer = try XCTUnwrap(ReplayFrames.pixelBuffer(from: image))
        XCTAssertEqual(CVPixelBufferGetWidth(buffer), image.width)
        XCTAssertEqual(CVPixelBufferGetHeight(buffer), image.height)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(buffer), kCVPixelFormatType_32BGRA)
        XCTAssertNotNil(FrameGate.grids(of: buffer, faceBox: nil), "the still-frame gate can read it too")

        let analyzer = FaceAnalyzer()
        let fromPicture = try XCTUnwrap(analyzer.analyze(cgImage: image, time: 0), "no face in the footage")
        let fromBuffer = try XCTUnwrap(analyzer.analyze(pixelBuffer: buffer, time: 0), "no face in the pixel buffer")
        print(String(format: "REPLAY yaw picture=%+.3f buffer=%+.3f  noseX picture=%+.3f buffer=%+.3f",
                     fromPicture[.yaw], fromBuffer[.yaw], fromPicture[.noseX], fromBuffer[.noseX]))
        XCTAssertEqual(fromBuffer[.yaw], fromPicture[.yaw], accuracy: 0.15)
        XCTAssertEqual(fromBuffer[.noseX], fromPicture[.noseX], accuracy: 0.1)
    }

    /// Replayed frames go down the camera manager's own frame path: analysed
    /// the first time, and answered from the still-frame gate when the same
    /// picture comes again while reuse is allowed.
    func testReplayedFramesTakeTheCameraPath() throws {
        let image = try frame()
        // The first analysis in a process loads the vision models and is slow.
        _ = FaceAnalyzer().analyze(cgImage: image, time: 0)

        let camera = CameraManager()
        var readings: [FaceSample?] = []
        camera.onReading = { sample, _ in readings.append(sample) }
        camera.startReplay(deviceID: ReplaySource.cameraID)
        XCTAssertTrue(camera.isRunning)
        XCTAssertEqual(camera.activeDeviceID, ReplaySource.cameraID)

        let firstBuffer = try XCTUnwrap(ReplayFrames.pixelBuffer(from: image))
        let secondBuffer = try XCTUnwrap(ReplayFrames.pixelBuffer(from: image))
        let began = AppInfo.now
        let first = expectation(description: "the first frame has been dealt with")
        camera.submit(replayFrame: firstBuffer) { first.fulfill() }
        wait(for: [first], timeout: 20)
        let took = AppInfo.now - began
        XCTAssertEqual(readings.count, 1)
        XCTAssertNotNil(readings.first ?? nil, "a face was found in the replayed frame")
        XCTAssertEqual(camera.frameCounts.analysed, 1)
        XCTAssertEqual(camera.frameCounts.reused, 0)

        // The same picture again, a moment later, with reuse allowed. The
        // gate trusts its memory for one second, so on a machine where the
        // first analysis took most of that the rest cannot be checked.
        if took > 0.6 {
            camera.stop()
            throw XCTSkip(String(format: "the first analysis took %.2f s, too long to test the still-frame gate", took))
        }
        camera.setStillFrameReuse(true)
        let pause = expectation(description: "the rate limit lets the next frame through")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { pause.fulfill() }
        wait(for: [pause], timeout: 5)
        let second = expectation(description: "the second frame has been dealt with")
        camera.submit(replayFrame: secondBuffer) { second.fulfill() }
        wait(for: [second], timeout: 20)
        XCTAssertEqual(readings.count, 2)
        XCTAssertEqual(camera.frameCounts.analysed, 1, "nothing moved, so nothing was analysed again")
        XCTAssertEqual(camera.frameCounts.reused, 1)
        camera.stop()
    }
}

final class DeveloperSwitchTests: XCTestCase {
    func testSwitchesAreReadFromTheCommandLine() {
        let none = LaunchOptions.parse(["LookLeap"])
        XCTAssertFalse(none.isActive)
        XCTAssertTrue(none.problems.isEmpty)

        let panel = LaunchOptions.parse(["LookLeap", "--show-panel"])
        XCTAssertTrue(panel.showPanel)
        XCTAssertTrue(panel.isActive)
        XCTAssertTrue(panel.problems.isEmpty)

        let all = LaunchOptions.parse([
            "LookLeap", "--test-layout", "split", "--replay", "clips", "--autotest", "out", "-NSSomething", "YES",
        ])
        XCTAssertTrue(all.splitLayout)
        XCTAssertEqual(all.replayFolder, "clips")
        XCTAssertEqual(all.autotestFolder, "out")
        XCTAssertFalse(all.showPanel)
        XCTAssertTrue(all.problems.isEmpty)
    }

    func testAWrongCommandLineIsNamed() {
        XCTAssertFalse(LaunchOptions.parse(["LookLeap", "--test-layout", "triple"]).problems.isEmpty)
        XCTAssertFalse(LaunchOptions.parse(["LookLeap", "--replay"]).problems.isEmpty)
        XCTAssertFalse(LaunchOptions.parse(["LookLeap", "--replay", "--show-panel"]).problems.isEmpty)
        // The scripted run needs both stand-ins: two displays and footage.
        XCTAssertFalse(LaunchOptions.parse(["LookLeap", "--autotest", "out"]).problems.isEmpty)
        XCTAssertFalse(LaunchOptions.parse(["LookLeap", "--autotest", "out", "--replay", "clips"]).problems.isEmpty)
    }

    func testASplitLayoutIsTwoHalvesSideBySide() {
        let layout = TestLayout.halves(of: ScreenRect(x: 0, y: 0, width: 1025, height: 768))
        XCTAssertEqual(layout.screens.count, 2)
        let left = layout.screens[0]
        let right = layout.screens[1]
        XCTAssertEqual(left.id, "test-left")
        XCTAssertEqual(left.name, "Left half")
        XCTAssertEqual(right.id, "test-right")
        XCTAssertEqual(right.name, "Right half")
        XCTAssertEqual(left.frame, ScreenRect(x: 0, y: 0, width: 512, height: 768))
        XCTAssertEqual(right.frame, ScreenRect(x: 512, y: 0, width: 513, height: 768))
        // Every point of the display is on exactly one half.
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 511, y: 10))?.id, "test-left")
        XCTAssertEqual(layout.screen(containing: ScreenPoint(x: 512, y: 10))?.id, "test-right")
        // The scenario's screen 1 is the left half, screen 2 the right half.
        XCTAssertEqual(Scenario.screenIDs(in: layout), ["test-left", "test-right"])
        XCTAssertEqual(Scenario.screenNumber(of: "test-right", in: layout), 2)
        XCTAssertNil(Scenario.screenNumber(of: "elsewhere", in: layout))
        XCTAssertTrue(TestLayout.isTestScreen(left.id))
        XCTAssertFalse(TestLayout.isTestScreen("9A93001A-4172-4A7B-AAA6-0AC58F69B272"))
    }
}

final class PanelTextTests: XCTestCase {
    func testTheWordsOfTheControlPanel() {
        let quality = CalibrationQuality(accuracy: 0.991, perScreen: [:], featureSet: "head")
        XCTAssertEqual(PanelText.calibration(quality), "Calibration: Excellent, 99%")
        XCTAssertEqual(PanelText.level(of: .excellent), .good)
        XCTAssertEqual(PanelText.level(of: .good), .good)
        XCTAssertEqual(PanelText.level(of: .fair), .fair)
        XCTAssertEqual(PanelText.level(of: .poor), .bad)

        XCTAssertEqual(PanelText.speedCaption(.instant), "A look must last 0.1 s before the cursor follows.")
        XCTAssertEqual(PanelText.speedCaption(.fast), "A look must last 0.2 s before the cursor follows.")
        XCTAssertEqual(PanelText.speedCaption(.balanced), "A look must last 0.35 s before the cursor follows.")
        XCTAssertEqual(PanelText.speedCaption(.relaxed), "A look must last 0.6 s before the cursor follows.")
        XCTAssertEqual(Responsiveness.allCases.map { PanelText.title(of: $0) }, ["Instant", "Fast", "Balanced", "Relaxed"])

        XCTAssertEqual(PanelText.stats(jumps: 0, undone: 0), "No jumps yet")
        XCTAssertEqual(PanelText.stats(jumps: 1, undone: 0), "1 jump · 0 undone")
        XCTAssertEqual(PanelText.stats(jumps: 12, undone: 1), "12 jumps · 1 undone")
    }

    func testTheWordsOfTheEyesCard() {
        XCTAssertTrue(CalibrationText.intro(detail: .precise).contains("Nine dots per screen"))
        XCTAssertTrue(PanelText.blinkScrollCaption(shortcut: "X", taken: false).contains("or press X"))
        XCTAssertTrue(PanelText.blinkScrollCaption(shortcut: "X", taken: true).contains("in use by another app"))
        XCTAssertNil(PanelText.sendWindow(.moved))
        for outcome in [WindowMover.Outcome.notAllowed, .noWindow, .alreadyThere, .refused] {
            XCTAssertNotNil(PanelText.sendWindow(outcome), "a shortcut that does nothing says why")
        }
        var settings = LookLeapSettings()
        XCTAssertFalse(PanelText.asksForWindowControl(settings: settings, allowed: false))
        settings.focusWindowAfterJump = true
        XCTAssertTrue(PanelText.asksForWindowControl(settings: settings, allowed: false))
        XCTAssertFalse(PanelText.asksForWindowControl(settings: settings, allowed: true))
    }

    func testEveryShortcutIsItsOwn() {
        let all: [HotKey.Shortcut] = [.toggle, .sendWindow, .scroll]
        XCTAssertEqual(Set(all.map { $0.identifier }).count, 3)
        XCTAssertEqual(Set(all.map { $0.keyCode }).count, 3)
        XCTAssertEqual(Set(all.map { $0.displayName }).count, 3)
    }

    func testAnUnchangedPanelIsNotRedrawn() {
        // The controller publishes a new state only when it differs.
        var a = PanelState()
        let b = PanelState()
        XCTAssertEqual(a, b)
        a.statsLine = PanelText.stats(jumps: 3, undone: 0)
        XCTAssertNotEqual(a, b)
    }
}
