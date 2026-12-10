import XCTest
@testable import LookLeapCore

/// Whole-engine runs against the simulated desks. Thirty simulated minutes per
/// desk; the seed is fixed, so a failure is reproducible.
final class SimulationTests: XCTestCase {
    private func check(
        _ desk: Desk, minutes: Double = 30, seed: UInt64 = 2026, settings: LookLeapSettings = LookLeapSettings(),
        minAccuracy: Double = 0.97, maxStrayPerHour: Double = 2, maxP95: Double = 0.9,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let r = DeskSimulator.run(desk: desk, minutes: minutes, seed: seed, settings: settings)
        print(String(
            format: "SIM %-26@ grade=%-9@ set=%-14@ followed=%d/%d (%.1f%%) stray/h=%.1f transit=%d glanceJumps=%d p50=%.0fms p95=%.0fms",
            desk.name as NSString, r.grade.rawValue as NSString, r.featureSet as NSString,
            r.followed, r.opportunities, r.accuracy * 100, r.strayPerHour, r.transitHops, r.glanceJumps,
            r.percentile(0.5) * 1000, r.percentile(0.95) * 1000
        ))
        XCTAssertGreaterThan(r.opportunities, 20, "the script should contain real work", file: file, line: line)
        XCTAssertGreaterThanOrEqual(r.accuracy, minAccuracy, "looks that the cursor followed", file: file, line: line)
        XCTAssertLessThanOrEqual(r.strayPerHour, maxStrayPerHour, "jumps nobody asked for, per hour", file: file, line: line)
        XCTAssertLessThanOrEqual(r.percentile(0.95), maxP95, "95th percentile look-to-jump time", file: file, line: line)
    }

    func testTwoSideBySide() { check(.twoSideBySide) }

    // A head turning from the left screen to the right one sweeps across the
    // middle one, so three screens are a little slower and miss a little more.
    func testThreeScreens() { check(.threeScreens, minAccuracy: 0.95, maxP95: 1.1) }

    func testLaptopBelowMonitor() { check(.laptopBelowMonitor) }

    func testCameraOffCentre() { check(.cameraOffCentre) }

    func testNoisyEyesBehindGlasses() {
        var desk = Desk.twoSideBySide
        desk.name = "glasses_noisy_eyes"
        desk.noise.eyeX = 0.25
        desk.noise.eyeY = 0.25
        check(desk)
    }

    func testPoseInCoarseSteps() {
        var desk = Desk.threeScreens
        desk.name = "pose_in_steps"
        desk.poseStep = 0.6
        // Degraded mode: the stepped pose is left out and only the two
        // landmark features remain. It must stay usable, not perfect.
        check(desk, minAccuracy: 0.93, maxStrayPerHour: 20, maxP95: 1.2)
    }

    func testOneFrameInFiveLost() {
        var desk = Desk.twoSideBySide
        desk.name = "frames_lost_20pct"
        desk.dropout = 0.2
        check(desk, maxP95: 1.1)
    }

    func testPersonWhoMovesMostlyTheirEyes() {
        var desk = Desk.twoSideBySide
        desk.name = "eyes_do_most"
        desk.headShareX = 0.35
        desk.headShareY = 0.3
        // The head carries a third of the look, so looks that land close to
        // the border between the screens are missed more often.
        check(desk, minAccuracy: 0.90, maxP95: 1.3)
    }

    func testRelaxedSettingIsSlowerButNotWorse() {
        var settings = LookLeapSettings()
        settings.responsiveness = .relaxed
        var desk = Desk.twoSideBySide
        desk.name = "relaxed_setting"
        check(desk, settings: settings, maxP95: 1.4)
    }

    func testDifferentSeedsAgree() {
        for seed in [1, 2, 3] as [UInt64] {
            var desk = Desk.threeScreens
            desk.name = "three_screens_seed\(seed)"
            check(desk, minutes: 15, seed: seed, minAccuracy: 0.95, maxP95: 1.1)
        }
    }
}
