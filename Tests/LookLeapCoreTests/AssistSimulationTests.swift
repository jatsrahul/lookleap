import XCTest
@testable import LookLeapCore

/// How well the "Assist" features work, measured on simulated people.
///
/// Every number printed here (lines that begin with ASSIST) comes from a
/// simulation and says how the rules behave under the simulation's
/// assumptions, not how they behave on a real face:
///
/// - The simulated head does a fixed share of every look (seven tenths
///   sideways, six tenths up and down), in calibration and afterwards, for a
///   look across the room and for a look to the next line alike. Real people
///   move mostly their eyes for small changes of look and bring the head
///   along for large ones, and not by the same amount every time. Where the
///   chosen measurements are those of the head, as they are on every
///   simulated desk, "where I look" is really "where my head points", and
///   the simulation is kind to that. A second run in which the head's share
///   changes from look to look shows how much depends on it.
/// - The simulated measurements change in a straight line across a display,
///   which is exactly what the model assumes. So five dots describe a
///   simulated display as well as nine do, and the simulation cannot show
///   what nine dots gain on a real face.
/// - The blinks nobody meant are drawn from published timings; the blinks
///   somebody meant are an assumption about how firmly people will blink
///   when they are asked to.
///
/// In an ordinary test run the samples are small, so that the tests stay
/// quick, and only loose limits are checked. For the full study:
///
///     LOOKLEAP_ASSIST_STUDY=1 swift test --filter AssistSimulationTests
final class AssistSimulationTests: XCTestCase {
    private static let full = ProcessInfo.processInfo.environment["LOOKLEAP_ASSIST_STUDY"] != nil
    private static let desks: [Desk] = [.twoSideBySide, .threeScreens, .laptopBelowMonitor, .cameraOffCentre]
    /// The head's share of a look, as a multiple of the share it had during
    /// calibration, in the run where it changes from look to look.
    private static let unevenHead = 0.5...1.25

    private func percent(_ part: Int, _ whole: Int) -> Double {
        whole == 0 ? 0 : 100 * Double(part) / Double(whole)
    }

    // MARK: Land where I look

    private struct Landing {
        var looks = 0, jumps = 0, byLook = 0
        var errors: [Double] = []
        var settled: [Double] = []
    }

    private func landing(detail: CalibrationDetail, headShare: ClosedRange<Double>?) -> Landing {
        let seeds: UInt64 = AssistSimulationTests.full ? 10 : 2
        let looks = AssistSimulationTests.full ? 250 : 120
        var total = Landing()
        for desk in AssistSimulationTests.desks {
            var one = Landing()
            for seed in 1...seeds {
                let r = AssistSimulator.landing(desk: desk, detail: detail, seed: seed, looks: looks, headShare: headShare)
                one.looks += r.looks
                one.jumps += r.jumps
                one.byLook += r.landedByLook
                one.errors += r.errors
                one.settled += r.settledErrors
            }
            report(one, desk.name, detail: detail, headShare: headShare)
            total.looks += one.looks
            total.jumps += one.jumps
            total.byLook += one.byLook
            total.errors += one.errors
            total.settled += one.settled
        }
        report(total, "ALL DESKS", detail: detail, headShare: headShare)
        return total
    }

    private func report(_ r: Landing, _ name: String, detail: CalibrationDetail, headShare: ClosedRange<Double>?) {
        let p50 = AssistSimulator.percentile(r.errors, 0.5), p90 = AssistSimulator.percentile(r.errors, 0.9)
        let s50 = AssistSimulator.percentile(r.settled, 0.5), s90 = AssistSimulator.percentile(r.settled, 0.9)
        print(String(
            format: "ASSIST landing %@ dots, head %@ %-21@ looks=%d followed=%.1f%% | at the jump: median %.3f of the width (%.1f cm on 60 cm), 90th pct %.3f (%.1f cm) | 1.5 s later: median %.3f (%.1f cm), 90th pct %.3f (%.1f cm)",
            (detail == .precise ? "nine" : "five") as NSString, (headShare == nil ? "steady" : "uneven") as NSString,
            name as NSString, r.looks, percent(r.jumps, r.looks),
            p50, 60 * p50, p90, 60 * p90, s50, 60 * s50, s90, 60 * s90
        ))
    }

    /// Many looks at random places on another display. The distance between
    /// where the cursor lands and where the simulated person looked.
    func testLandingErrorOfLandWhereILook() {
        let five = landing(detail: .standard, headShare: nil)
        let nine = landing(detail: .precise, headShare: nil)
        // With nine dots (the calibration the app asks for) every jump has an
        // estimate to land at.
        XCTAssertEqual(nine.byLook, nine.jumps)
        XCTAssertGreaterThanOrEqual(percent(nine.jumps, nine.looks), 95, "looks the cursor followed")
        // Loose limits: they catch a regression, they are not the promise.
        XCTAssertLessThan(AssistSimulator.percentile(nine.errors, 0.5), 0.15)
        XCTAssertLessThan(AssistSimulator.percentile(nine.errors, 0.9), 0.30)
        XCTAssertLessThan(AssistSimulator.percentile(nine.settled, 0.5), 0.08)
        // Five dots are no worse here; see the note at the top for why that
        // says nothing about real faces.
        XCTAssertLessThan(AssistSimulator.percentile(five.errors, 0.5), 0.15)

        // The same with a head that does not do the same share of every look.
        let uneven = landing(detail: .precise, headShare: AssistSimulationTests.unevenHead)
        XCTAssertGreaterThan(
            AssistSimulator.percentile(uneven.errors, 0.9), AssistSimulator.percentile(nine.errors, 0.9),
            "an uneven head must cost accuracy, or the simulation is not doing what it says"
        )
        if AssistSimulationTests.full { _ = landing(detail: .standard, headShare: AssistSimulationTests.unevenHead) }
    }

    // MARK: Blinks

    /// Ten simulated hours of blinking without meaning anything by it, at 17
    /// blinks a minute: how often would scroll mode start by accident? And how
    /// often is a deliberate double blink recognised?
    func testAccidentalAndDeliberateDoubleBlinks() {
        for rate in [20.0, 30.0] {
            let hours = 10.0
            let count = AssistSimulator.spontaneous(hours: hours, rate: rate, seed: 11)
            let durations = count.seen.map { $0.duration }
            print(String(
                format: "ASSIST blinks at %.0f a second: %.0f h, %d blinks (%.1f a minute), %d timed; eyes shut for a median of %.0f ms, 95th pct %.0f ms; scroll mode would have started %d times = %.2f an hour",
                rate, hours, count.blinks, Double(count.blinks) / (hours * 60), count.seen.count,
                1000 * AssistSimulator.percentile(durations, 0.5), 1000 * AssistSimulator.percentile(durations, 0.95),
                count.doubleBlinks, Double(count.doubleBlinks) / hours
            ))
            XCTAssertEqual(Double(count.blinks) / (hours * 60), 17, accuracy: 0.5, "blinks a minute")
            XCTAssertLessThan(Double(count.doubleBlinks) / hours, 1, "accidental starts an hour at \(rate) a second")

            // A tired person: one blink in ten is a long one instead of one in fifty.
            let tired = AssistSimulator.spontaneous(hours: hours, rate: rate, seed: 13, longShare: 0.10)
            print(String(
                format: "ASSIST blinks at %.0f a second, tired (one blink in ten is long): %d accidental starts in %.0f h = %.2f an hour",
                rate, tired.doubleBlinks, hours, Double(tired.doubleBlinks) / hours
            ))
            XCTAssertLessThan(Double(tired.doubleBlinks) / hours, 3)

            if AssistSimulationTests.full {
                let long = AssistSimulator.spontaneous(hours: 100, rate: rate, seed: 12)
                print(String(
                    format: "ASSIST blinks at %.0f a second, 100 h: %d accidental starts = %.2f an hour",
                    rate, long.doubleBlinks, Double(long.doubleBlinks) / 100
                ))
            }

            // Deliberate double blinks, by how long the eyes are held shut.
            let attempts = AssistSimulationTests.full ? 2000 : 400
            for (hold, spread) in [(0.04, 0.02), (0.20, 0.05), (0.25, 0.06), (0.30, 0.07), (0.35, 0.08), (0.45, 0.08)] {
                let recognised = AssistSimulator.deliberate(
                    attempts: attempts, rate: rate, seed: 5, hold: hold, spread: spread, least: 0.01
                )
                print(String(
                    format: "ASSIST blinks at %.0f a second: deliberate pair, eyes held shut %.2f s (+/- %.2f): recognised %d of %d = %.1f%%",
                    rate, hold, spread, recognised, attempts, percent(recognised, attempts)
                ))
                if hold >= 0.295 {
                    XCTAssertGreaterThanOrEqual(
                        percent(recognised, attempts), 90, "eyes held shut \(hold) s at \(rate) a second"
                    )
                }
                if hold < 0.05 {
                    XCTAssertLessThan(percent(recognised, attempts), 1, "a quick pair is an ordinary pair")
                }
            }
        }
    }

    // MARK: Touch to appear

    private func touch(headShare: ClosedRange<Double>?) -> AssistSimulator.TouchResult {
        let seeds: UInt64 = AssistSimulationTests.full ? 10 : 2
        let trials = AssistSimulationTests.full ? 250 : 120
        var total = AssistSimulator.TouchResult()
        func add(_ r: AssistSimulator.TouchResult, to sum: inout AssistSimulator.TouchResult) {
            sum.far += r.far
            sum.farAppeared += r.farAppeared
            sum.farAppearedNear += r.farAppearedNear
            sum.errors += r.errors
            sum.near += r.near
            sum.nearAppeared += r.nearAppeared
            sum.untouched += r.untouched
            sum.spoiltByJump += r.spoiltByJump
            sum.jumpAndWarpTogether += r.jumpAndWarpTogether
        }
        func report(_ r: AssistSimulator.TouchResult, _ name: String) {
            print(String(
                format: "ASSIST touch, head %@ %-21@ look far from the cursor: %d reaches, cursor appeared %d (%.1f%%), within a quarter of the width of the look %d (%.1f%%), median %.3f, 90th pct %.3f of the width | looking at the cursor all along: %d reaches, appeared %d | appeared without a touch: %d | not counted (a jump came in between): %d",
                (headShare == nil ? "steady" : "uneven") as NSString, name as NSString,
                r.far, r.farAppeared, percent(r.farAppeared, r.far), r.farAppearedNear, percent(r.farAppearedNear, r.far),
                AssistSimulator.percentile(r.errors, 0.5), AssistSimulator.percentile(r.errors, 0.9),
                r.near, r.nearAppeared, r.untouched, r.spoiltByJump
            ))
        }
        for desk in AssistSimulationTests.desks {
            var one = AssistSimulator.TouchResult()
            for seed in 1...seeds {
                add(AssistSimulator.touch(desk: desk, seed: seed, trials: trials, headShare: headShare), to: &one)
            }
            report(one, desk.name)
            add(one, to: &total)
        }
        report(total, "ALL DESKS")
        return total
    }

    /// Someone who looks at a place far from the cursor and reaches for the
    /// mouse, and someone who looks at the cursor and reaches for the mouse.
    func testTouchToAppear() {
        let steady = touch(headShare: nil)
        XCTAssertGreaterThan(steady.far, 400)
        XCTAssertGreaterThan(steady.near, 400)
        XCTAssertEqual(steady.nearAppeared, 0, "the cursor moved although the person was looking at it all along")
        XCTAssertEqual(steady.untouched, 0, "the cursor moved although nobody touched the mouse")
        XCTAssertEqual(steady.jumpAndWarpTogether, 0)
        XCTAssertEqual(steady.farAppearedNear, steady.farAppeared, "it appeared, but not near the look")
        XCTAssertGreaterThanOrEqual(percent(steady.farAppearedNear, steady.far), 75)

        // With an uneven head the camera sees the look move when only the
        // head did. Reported, not promised.
        let uneven = touch(headShare: AssistSimulationTests.unevenHead)
        XCTAssertEqual(uneven.untouched, 0)
        XCTAssertEqual(uneven.jumpAndWarpTogether, 0)
    }

    // MARK: Follow inside a display

    /// Someone who looks at one place for a while and then at another on the
    /// same display, hands off. How often does the cursor follow, how near
    /// does it land, and how often does it move although the look rested?
    func testFollowInside() {
        for (name, share) in [("steady", nil), ("uneven", AssistSimulationTests.unevenHead)] as [(String, ClosedRange<Double>?)] {
            var looks = 0, followed = 0, stray = 0
            var errors: [Double] = []
            var resting = 0.0
            for desk in AssistSimulationTests.desks {
                var rng = SeededRNG(seed: 21)
                guard let profile = AssistSimulator.profile(desk: desk, rng: &rng, detail: .precise) else { return XCTFail() }
                var s = LookLeapSettings()
                s.followInside = true
                var assistant = LookLeapAssistant(settings: s, profile: profile)
                var person = AssistSimulator.Person(desk: desk, headShare: share)
                let frame = desk.screens[0].info.frame
                var cursor = frame.center
                var t = 0.0
                var at = (u: 0.5, v: 0.5)
                person.look(screen: 0, u: 0.5, v: 0.5, rng: &rng)
                for trial in 0..<60 {
                    var next = at
                    while abs(next.u - at.u) < 0.3 { next = (rng.uniform(0.08, 0.92), rng.uniform(0.1, 0.9)) }
                    if trial > 0 { at = next; looks += 1 }
                    person.look(screen: 0, u: at.u, v: at.v, rng: &rng)
                    let start = t
                    var moves = 0
                    while t < start + 12 {
                        let out = assistant.step(
                            sample: FaceSample(time: t, features: person.frame(at: t, rng: &rng)), now: t,
                            environment: EngineContext(layout: desk.layout, cursor: cursor)
                        )
                        if let jump = out.engine.jump { cursor = jump.point }
                        if let warp = out.warp {
                            cursor = warp
                            if t - start < 2.5 { moves += 1 } else { stray += 1 }
                        }
                        t += out.nextInterval
                    }
                    resting += 9.5
                    if trial > 0, moves > 0 {
                        followed += 1
                        errors.append(cursor.distance(to: frame.point(u: at.u, v: at.v)) / frame.width)
                    }
                }
            }
            let perHour = Double(stray) / (resting / 3600)
            print(String(
                format: "ASSIST follow, head %@: %d looks, followed %.1f%%, median %.3f of the width off, 90th pct %.3f; moved while the look rested: %.1f an hour",
                name as NSString, looks, 100 * Double(followed) / Double(looks),
                AssistSimulator.percentile(errors, 0.5), AssistSimulator.percentile(errors, 0.9), perHour
            ))
            if share == nil {
                XCTAssertGreaterThan(Double(followed) / Double(looks), 0.9)
                XCTAssertLessThan(perHour, 6)
                XCTAssertLessThan(AssistSimulator.percentile(errors, 0.5), 0.1)
            }
        }
    }
}
