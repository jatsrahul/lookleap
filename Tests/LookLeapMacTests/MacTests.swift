import CoreGraphics
import CoreVideo
import ImageIO
@testable import LookLeapCore
import Vision
import XCTest
@testable import LookLeapMac

// These tests need macOS: they run Apple's Vision framework on still images,
// read the real display arrangement and move the real cursor. They cannot see
// through a camera; a person in front of a real camera is tested by hand.

private func fixture(_ name: String) throws -> CGImage {
    let url = try XCTUnwrap(
        Bundle.module.url(forResource: name, withExtension: "jpg", subdirectory: "Fixtures"),
        "missing fixture \(name).jpg"
    )
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func describe(_ name: String, _ s: FaceSample) -> String {
    String(
        format: "VISION %@ yaw=%+.3f pitch=%+.3f noseX=%+.3f noseY=%+.3f eyeX=%+.3f eyeY=%+.3f quality=%.2f faces=%d",
        name, s[.yaw], s[.pitch], s[.noseX], s[.noseY], s[.eyeX], s[.eyeY], s.quality, s.faceCount
    )
}

final class FaceAnalyzerTests: XCTestCase {
    private let analyzer = FaceAnalyzer()

    private func measure(_ name: String) throws -> FaceSample {
        let image = try fixture(name)
        let sample = try XCTUnwrap(analyzer.analyze(cgImage: image, time: 0), "no face found in \(name)")
        print(describe(name, sample))
        return sample
    }

    func testFindsTheFaceInEveryFixture() throws {
        for name in ["face-image-left", "face-centre", "face-image-right"] {
            let s = try measure(name)
            XCTAssertTrue(s.isFinite, name)
            XCTAssertEqual(s.faceCount, 1, name)
            XCTAssertGreaterThan(s.quality, 0.3, name)
        }
    }

    func testAnEmptyFrameHasNoFace() throws {
        let blank = try XCTUnwrap(SelfTest.blankImage())
        XCTAssertNil(analyzer.analyze(cgImage: blank, time: 0))
    }

    /// The landmark measurement of head turn must move one way for a head
    /// turned to one side and the other way for the other side.
    func testNoseOffsetFollowsTheHeadTurn() throws {
        let left = try measure("face-image-left")
        let centre = try measure("face-centre")
        let right = try measure("face-image-right")
        let toLeft = left[.noseX] - centre[.noseX]
        let toRight = right[.noseX] - centre[.noseX]
        XCTAssertLessThan(toLeft * toRight, 0, "left and right must lie on opposite sides of straight ahead")
        XCTAssertGreaterThan(abs(left[.noseX] - right[.noseX]), 0.15)
    }

    /// Vision's own head angle must be a continuous value that follows the
    /// turn, not a constant or a coarse step.
    func testVisionYawFollowsTheHeadTurn() throws {
        let left = try measure("face-image-left")
        let centre = try measure("face-centre")
        let right = try measure("face-image-right")
        let toLeft = left[.yaw] - centre[.yaw]
        let toRight = right[.yaw] - centre[.yaw]
        XCTAssertLessThan(toLeft * toRight, 0, "left and right must lie on opposite sides of straight ahead")
        XCTAssertGreaterThan(abs(left[.yaw] - right[.yaw]), 0.5, "about 60 degrees of turn between the two")
        XCTAssertLessThan(abs(centre[.yaw]), 0.25, "the straight-ahead face is roughly straight ahead")
    }

    /// The whole path from pixels to a decision: treat the left-turned face as
    /// "looking at screen A" and the right-turned one as "looking at screen B".
    func testStillImagesCalibrateAndClassify() throws {
        let left = try measure("face-image-left")
        let right = try measure("face-image-right")
        let layout = ScreenLayout(screens: [
            ScreenInfo(id: "A", name: "A", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800)),
            ScreenInfo(id: "B", name: "B", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
        ])
        var recorder = CalibrationRecorder(points: CalibrationPlan.points(for: layout, quick: true))
        for i in 0..<12 {
            // A still image has no jitter of its own; give it a little.
            let wobble = 0.004 * Double(i % 4 - 2)
            recorder.add(FaceSample(time: Double(i), features: left.features.map { $0 + wobble }), toPoint: 0)
            recorder.add(FaceSample(time: Double(i), features: right.features.map { $0 - wobble }), toPoint: 1)
        }
        guard case .success(let fit) = GazeModel.train(recorder: recorder) else {
            return XCTFail("calibration from still images failed")
        }
        XCTAssertEqual(fit.model.classify(left.features)?.best, "A")
        XCTAssertEqual(fit.model.classify(right.features)?.best, "B")
        print("VISION model features=\(fit.model.activeFeatures) set=\(fit.quality.featureSet)")
    }

    func testAnalysisIsFastEnough() throws {
        let image = try fixture("face-centre")
        _ = analyzer.analyze(cgImage: image, time: 0)  // first call loads the models
        let started = DispatchTime.now().uptimeNanoseconds
        let runs = 20
        for _ in 0..<runs { _ = analyzer.analyze(cgImage: image, time: 0) }
        let each = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000 / Double(runs)
        print(String(format: "VISION milliseconds per frame=%.2f", each))
        XCTAssertLessThan(each, 100, "one frame must be analysed well within the fastest analysis interval")
    }
}

final class VisionCostTests: XCTestCase {
    private func milliseconds(runs: Int = 10, _ body: () throws -> Void) rethrows -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<runs { try body() }
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000 / Double(runs)
    }

    /// Not a pass/fail test of speed: it records where the time of one frame
    /// goes, and whether the landmark request alone already reports the head
    /// angles, so that the analysis can be made cheaper with evidence.
    func testWhereTheTimeOfOneFrameGoes() throws {
        let image = try fixture("face-image-left")
        func handler() -> VNImageRequestHandler {
            VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        }
        let find = VNDetectFaceRectanglesRequest()
        find.revision = VNDetectFaceRectanglesRequestRevision3
        try handler().perform([find])
        let face = try XCTUnwrap(find.results?.first)
        let findTime = try milliseconds { try handler().perform([find]) }

        let marks = VNDetectFaceLandmarksRequest()
        marks.inputFaceObservations = [face]
        try handler().perform([marks])
        let marksTime = try milliseconds { try handler().perform([marks]) }
        let given = try XCTUnwrap(marks.results?.first)

        let alone = VNDetectFaceLandmarksRequest()
        try handler().perform([alone])
        let aloneTime = try milliseconds { try handler().perform([alone]) }
        let unaided = try XCTUnwrap(alone.results?.first)

        func angles(_ o: VNFaceObservation) -> String {
            String(format: "yaw=%@ pitch=%@",
                   o.yaw.map { String(format: "%+.3f", $0.doubleValue) } ?? "nil",
                   o.pitch.map { String(format: "%+.3f", $0.doubleValue) } ?? "nil")
        }
        print(String(format: "COST find-face=%.1fms landmarks-given-face=%.1fms landmarks-alone=%.1fms", findTime, marksTime, aloneTime))
        print("COST angles find-face: \(angles(face))")
        print("COST angles landmarks-given-face: \(angles(given))")
        print("COST angles landmarks-alone: \(angles(unaided))  revision=\(alone.revision)")
        print("COST find-face revision=\(find.revision) supported=\(Array(VNDetectFaceRectanglesRequest.supportedRevisions))")
    }
}

final class FrameGateTests: XCTestCase {
    /// A BGRA frame holding `image`, optionally shifted sideways and with noise added.
    private func frame(_ image: CGImage, shift: Int = 0, noise: Int = 0) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, 640, 480, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: 640, height: 480, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ))
        context.draw(image, in: CGRect(x: shift, y: 0, width: 640, height: 480))
        if noise > 0, let base = CVPixelBufferGetBaseAddress(buffer) {
            var rng = SystemRandomNumberGenerator()
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let count = CVPixelBufferGetBytesPerRow(buffer) * 480
            for i in 0..<count {
                let value = Int(bytes[i]) + Int.random(in: -noise...noise, using: &rng)
                bytes[i] = UInt8(min(max(value, 0), 255))
            }
        }
        return buffer
    }

    private let faceBox = CGRect(x: 0.33, y: 0.3, width: 0.34, height: 0.5)

    func testTheSameSceneIsNotAnalysedTwice() throws {
        let gate = FrameGate()
        let centre = try fixture("face-centre")
        gate.remember(try frame(centre), faceBox: faceBox, at: 10)
        XCTAssertTrue(gate.isUnchanged(try frame(centre), at: 10.1))
        XCTAssertTrue(gate.isUnchanged(try frame(centre, noise: 3), at: 10.2), "camera noise is not movement")
    }

    func testAnyRealMovementIsAnalysed() throws {
        let gate = FrameGate()
        let centre = try fixture("face-centre")
        gate.remember(try frame(centre), faceBox: faceBox, at: 10)
        XCTAssertFalse(gate.isUnchanged(try frame(try fixture("face-image-left")), at: 10.1), "a head turn")
        XCTAssertFalse(gate.isUnchanged(try frame(centre, shift: 6), at: 10.1), "a small shift of the head")
    }

    func testAnOldReferenceIsNotTrusted() throws {
        let gate = FrameGate()
        let centre = try fixture("face-centre")
        XCTAssertFalse(gate.isUnchanged(try frame(centre), at: 1), "nothing remembered yet")
        gate.remember(try frame(centre), faceBox: nil, at: 10)
        XCTAssertTrue(gate.isUnchanged(try frame(centre), at: 10.9))
        XCTAssertFalse(gate.isUnchanged(try frame(centre), at: 11.2), "older than a second")
        gate.reset()
        XCTAssertFalse(gate.isUnchanged(try frame(centre), at: 11.3))
    }

    func testGridComparison() {
        let a = [UInt8](repeating: 100, count: 200)
        var b = a
        XCTAssertFalse(FrameGate.differs(a, b, meanLimit: 1.5, bigStep: 8, bigCountLimit: 2))
        b[0] = 160; b[1] = 160; b[2] = 160
        XCTAssertTrue(FrameGate.differs(a, b, meanLimit: 1.5, bigStep: 8, bigCountLimit: 2), "three cells changed a lot")
        let brighter = [UInt8](repeating: 103, count: 200)
        XCTAssertTrue(FrameGate.differs(a, brighter, meanLimit: 1.5, bigStep: 8, bigCountLimit: 2), "the whole picture changed")
        XCTAssertTrue(FrameGate.differs(a, [1, 2, 3], meanLimit: 1.5, bigStep: 8, bigCountLimit: 2), "different sizes")
    }
}

final class DisplayAndCursorTests: XCTestCase {
    private func layoutOrSkip() throws -> ScreenLayout {
        let layout = ScreenProvider.currentLayout()
        if layout.screens.isEmpty { throw XCTSkip("no display attached") }
        return layout
    }

    func testReadsTheDisplayArrangement() throws {
        let layout = try layoutOrSkip()
        for screen in layout.screens {
            print("DISPLAY \(screen.name) \(screen.frame) main=\(screen.isMain) id=\(screen.id)")
            XCTAssertGreaterThan(screen.frame.width, 0)
            XCTAssertGreaterThan(screen.frame.height, 0)
            XCTAssertFalse(screen.id.isEmpty)
        }
        let main = try XCTUnwrap(layout.screens.first { $0.isMain })
        XCTAssertEqual(main.frame.x, 0)
        XCTAssertEqual(main.frame.y, 0)
        XCTAssertFalse(layout.signature.isEmpty)
        XCTAssertNotNil(ScreenProvider.nsScreen(withID: main.id))
    }

    func testMovesTheCursorAndReadsItBack() throws {
        let layout = try layoutOrSkip()
        let main = try XCTUnwrap(layout.screens.first { $0.isMain } ?? layout.screens.first)
        let original = CursorController.location()
        defer { CursorController.warp(to: original) }
        for offset in [(-120.0, -80.0), (150.0, 60.0)] {
            let target = ScreenPoint(x: (main.frame.center.x + offset.0).rounded(),
                                     y: (main.frame.center.y + offset.1).rounded())
            XCTAssertTrue(CursorController.warp(to: target))
            usleep(60_000)
            let landed = CursorController.location()
            print("CURSOR sent=\(target) landed=\(landed)")
            XCTAssertLessThanOrEqual(landed.distance(to: target), 2)
        }
    }

    func testCoordinateConversionForThePrimaryDisplay() throws {
        let layout = try layoutOrSkip()
        let main = try XCTUnwrap(layout.screens.first { $0.isMain })
        // The top-left corner in global coordinates is the top-left in AppKit's too.
        let corner = ScreenProvider.appKitPoint(fromGlobal: ScreenPoint(x: 0, y: 0))
        XCTAssertEqual(Double(corner.x), 0)
        XCTAssertEqual(Double(corner.y), main.frame.height)
    }

    func testHandActivityCountersAreReadable() {
        let activity = CursorController.activity()
        XCTAssertGreaterThanOrEqual(activity.secondsSinceMouseMove, 0)
        XCTAssertGreaterThanOrEqual(activity.secondsSinceKey, 0)
        XCTAssertGreaterThanOrEqual(CursorController.secondsSinceAnyInput(), 0)
    }
}

final class PlatformTests: XCTestCase {
    func testSettingsLinksAreWellFormed() {
        for list in [PermissionCenter.cameraSettingsURLs, PermissionCenter.windowControlSettingsURLs] {
            XCTAssertEqual(list.count, 3)
            for text in list {
                XCTAssertNotNil(URL(string: text), text)
                XCTAssertTrue(text.hasPrefix("x-apple.systempreferences:"), text)
            }
            // The last resort is the Privacy & Security page itself.
            XCTAssertFalse(list[2].contains("?"))
        }
        XCTAssertTrue(PermissionCenter.cameraSettingsURLs[0].hasSuffix("?Privacy_Camera"))
    }

    func testPermissionAndPowerStateCanBeRead() {
        print("PLATFORM camera=\(PermissionCenter.camera.rawValue) accessibility=\(PermissionCenter.accessibilityGranted) "
            + "battery=\(PowerMonitor.onBattery) lowPower=\(PowerMonitor.lowPowerMode)")
        print("PLATFORM cameras=\(CameraManager.devices().map { $0.name })")
    }

    func testChecksum() {
        XCTAssertEqual(
            Updater.sha256Hex(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    private func fakeApp(identifier: String, version: String, withExecutable: Bool = true) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lookleap-\(UUID().uuidString)")
        let app = root.appendingPathComponent("LookLeap.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: NSDictionary = [
            "CFBundleIdentifier": identifier,
            "CFBundleShortVersionString": version,
            "CFBundleExecutable": "LookLeap",
        ]
        XCTAssertTrue(info.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true))
        if withExecutable {
            let binary = macOS.appendingPathComponent("LookLeap")
            try Data("#!/bin/sh\n".utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        return app
    }

    func testAnUpdateMustBeThisAppAtTheClaimedVersion() throws {
        let version = try XCTUnwrap(SemanticVersion("1.2.0"))
        let good = try fakeApp(identifier: AppInfo.bundleID, version: "1.2.0")
        XCTAssertNil(Updater.validateBundle(at: good, version: version))
        let stranger = try fakeApp(identifier: "com.example.other", version: "1.2.0")
        XCTAssertNotNil(Updater.validateBundle(at: stranger, version: version))
        let wrongVersion = try fakeApp(identifier: AppInfo.bundleID, version: "9.9.9")
        XCTAssertNotNil(Updater.validateBundle(at: wrongVersion, version: version))
        let hollow = try fakeApp(identifier: AppInfo.bundleID, version: "1.2.0", withExecutable: false)
        XCTAssertNotNil(Updater.validateBundle(at: hollow, version: version))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nothing-\(UUID().uuidString).app")
        XCTAssertNotNil(Updater.validateBundle(at: missing, version: version))
    }

    func testSelfTestPasses() {
        XCTAssertEqual(SelfTest.run(), 0)
    }

    func testSlowAnalysisMeansFewerFramesNotMoreProcessor() {
        // Fast Mac: 10 ms a frame. The wanted rate stands.
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: 0.010, urgent: false), 0.09, accuracy: 1e-9)
        XCTAssertEqual(CameraManager.spacing(interval: 0.05, cost: 0.010, urgent: true), 0.045, accuracy: 1e-9)
        // Slow Mac: 80 ms a frame. At rest no more than a fifth of a core, so 0.4 s apart.
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: 0.030, urgent: false), 0.15, accuracy: 1e-9)
        // A very slow machine is not slowed below five looks a second at rest...
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: 0.080, urgent: false), 0.2, accuracy: 1e-9)
        // While a look is being confirmed, up to half a core, so 0.16 s apart.
        XCTAssertEqual(CameraManager.spacing(interval: 0.05, cost: 0.040, urgent: true), 0.08, accuracy: 1e-9)
        // ...nor below ten a second while a look is being confirmed.
        XCTAssertEqual(CameraManager.spacing(interval: 0.05, cost: 0.080, urgent: true), 0.1, accuracy: 1e-9)
        // Before anything was measured the wanted rate stands.
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: 0, urgent: false), 0.09, accuracy: 1e-9)
    }

    /// The first analyses after the camera starts load the vision models and
    /// take far longer than the rest. Counting them would stretch the time
    /// between analyses for seconds, exactly when the user has just sat down.
    func testASlowStartDoesNotHoldAnalysisBack() {
        var cost: TimeInterval = 0
        // Two slow warm-up analyses, then normal ones.
        for (index, took) in [0.400, 0.150, 0.010, 0.010, 0.010].enumerated() {
            cost = CameraManager.updatedCost(cost, took: took, analysedBefore: index)
        }
        XCTAssertEqual(cost, 0.010, accuracy: 1e-9)
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: cost, urgent: false), 0.09, accuracy: 1e-9)
    }

    /// One hiccup in the middle counts for little and is forgotten quickly.
    func testOneSlowFrameIsForgottenQuickly() {
        var cost: TimeInterval = 0.010
        cost = CameraManager.updatedCost(cost, took: 0.500, analysedBefore: 50)
        XCTAssertLessThan(cost, 0.020, "a single slow frame must not double the measured cost")
        for n in 0..<4 { cost = CameraManager.updatedCost(cost, took: 0.010, analysedBefore: 51 + n) }
        XCTAssertLessThan(cost, 0.011)
    }

    /// A Mac that really is slow is still throttled: the cost climbs to the truth.
    func testALastinglySlowMacIsStillThrottled() {
        var cost: TimeInterval = 0.010
        for n in 0..<40 { cost = CameraManager.updatedCost(cost, took: 0.080, analysedBefore: 10 + n) }
        XCTAssertEqual(cost, 0.080, accuracy: 0.004)
        XCTAssertEqual(CameraManager.spacing(interval: 0.1, cost: cost, urgent: false), 0.2, accuracy: 1e-9)
    }

    func testTheBuiltInSamplePictureCanBeRead() throws {
        let image = try XCTUnwrap(SampleFace.image())
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 240)
        XCTAssertNotNil(FaceAnalyzer().analyze(cgImage: image, time: 0))
    }
}


final class CalibrationSavingTests: XCTestCase {
    /// Walks a real calibration with its own clock and made-up readings.
    private func walk() -> (controller: CalibrationController, time: Box, saved: Box2) {
        let layout = ScreenLayout(screens: [
            ScreenInfo(id: "A", name: "A", frame: ScreenRect(x: 0, y: 0, width: 1000, height: 800), isMain: true),
            ScreenInfo(id: "B", name: "B", frame: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)),
        ])
        let controller = CalibrationController(layout: layout, cameraID: "cam")
        let time = Box(), saved = Box2()
        controller.clock = { time.value }
        controller.onFinish = { saved.calls += 1; saved.profile = $0 }
        XCTAssertEqual(controller.dotCount, 18, "nine dots per display without being asked")
        controller.simulateKey(49)
        var n = 0.0
        while controller.status.stage == .settling || controller.status.stage == .collecting {
            time.value += 0.05
            n += 1
            if let dot = controller.currentDot {
                let x = (dot.screenID == "A" ? -1.0 : 0.2) + 0.8 * dot.u
                let wobble = 0.005 * (n.truncatingRemainder(dividingBy: 3) - 1)
                controller.handle(sample: FaceSample(
                    time: time.value, features: [x + wobble, 0.3 - 0.6 * dot.v + wobble, 0.4 * x + wobble, wobble, wobble, wobble]
                ))
            }
            controller.tick()
            if n > 5000 { break }
        }
        XCTAssertEqual(controller.status.stage, .result)
        return (controller, time, saved)
    }

    final class Box { var value = 0.0 }
    final class Box2 { var calls = 0; var profile: CalibrationProfile? }

    func testAGoodResultSavesItself() {
        let (controller, time, saved) = walk()
        time.value += 5
        controller.tick()
        XCTAssertEqual(saved.calls, 0, "there is time to choose otherwise")
        time.value += 6
        controller.tick()
        XCTAssertEqual(saved.calls, 1)
        XCTAssertEqual(saved.profile?.isPrecise, true)
    }

    func testSpaceSavesAndEscThrowsAway() {
        let a = walk()
        a.controller.simulateKey(49)
        XCTAssertNotNil(a.saved.profile)
        let b = walk()
        b.controller.simulateKey(53)
        XCTAssertEqual(b.saved.calls, 1)
        XCTAssertNil(b.saved.profile)
    }
}

/// Apple's face analysis on the blink footage, with the blink detector behind
/// it. The scripted run can only judge this on a fast Mac; here the speed of
/// the machine does not matter, because the clock is the footage's own.
final class BlinkVisionTests: XCTestCase {
    private func footage() throws -> BlinkFootage {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try BlinkFootage.load(from: folder.appendingPathComponent("blink"))
    }

    func testClosedEyesReadFarBelowOpenOnes() throws {
        let blink = try footage()
        let analyzer = FaceAnalyzer()
        for name in ["plain", "glasses"] {
            let clip = try XCTUnwrap(blink.clips[name])
            var open: [Double] = [], shut: [Double] = []
            for frame in clip.frames where clip.isOpen(frame) || clip.isClosed(frame) {
                let image = try XCTUnwrap(ReplayFrames.image(at: blink.frameURL(clip: name, number: frame)))
                guard let value = analyzer.analyze(cgImage: image, time: Double(frame))?.eyeOpenness else { continue }
                if clip.isOpen(frame) { open.append(value) } else { shut.append(value) }
            }
            XCTAssertGreaterThan(open.count, 8)
            XCTAssertGreaterThan(shut.count, 6)
            let usual = median(open)
            print("BLINK \(name): open \(usual), shut at most \(shut.max() ?? 0)")
            // Shut eyes read as shut; and none of the frames, the last ones
            // with the lids already rising included, reads as open again.
            XCTAssertLessThan(median(shut), BlinkDetector.closedLevel * usual, name)
            XCTAssertLessThan(try XCTUnwrap(shut.max()), BlinkDetector.reopenedLevel * usual, name)
        }
    }

    func testTheClipHeldLongerStartsScrollMode() throws {
        let blink = try footage()
        let clip = try XCTUnwrap(blink.clips["plain"])
        let analyzer = FaceAnalyzer()
        var detector = DoubleBlinkDetector()
        var seen = 0
        var time = 0.0
        for frame in clip.frames {
            let image = try XCTUnwrap(ReplayFrames.image(at: blink.frameURL(clip: "plain", number: frame)))
            let value = analyzer.analyze(cgImage: image, time: time)?.eyeOpenness
            for _ in 0..<BlinkFootage.deliberateHold {
                time += 1 / 24.0
                if detector.note(openness: value, at: time) { seen += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(seen, 1)
    }
}
