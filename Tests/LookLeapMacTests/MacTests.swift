import CoreGraphics
import LookLeapCore
import ImageIO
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
        XCTAssertNotNil(URL(string: PermissionCenter.cameraSettingsURL))
        XCTAssertNotNil(URL(string: PermissionCenter.accessibilitySettingsURL))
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
}
