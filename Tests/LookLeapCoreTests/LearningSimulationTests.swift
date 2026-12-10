import XCTest
@testable import LookLeapCore

/// Does learning from the mouse earn its keep? Simulated half-hour sessions
/// at each of the four desks, the same sessions with learning on and with
/// learning off. Whenever the cursor has not followed a look within a second
/// and a half, the person moves it across by hand, as people do; that is what
/// the engine learns from. "Late" is the share of looks followed in the last
/// ten minutes: by then learning has had its chance.
///
/// What is true now (forty sessions per desk and condition; the table is
/// printed by `LearningStudy`, and the Windows tests assert all of it with
/// ten sessions each):
///
/// - Posture unchanged, the everyday case: learning changes nothing at all.
///   The camera measures what the calibration expects, so a look that was
///   missed was missed for another reason and teaches nothing.
/// - Posture changed by 9 degrees half-way through: late rises by 11 to 20
///   points on every desk (two side by side 85.4 -> 96.4 percent, three
///   displays 79.8 -> 91.4, laptop below monitor 88.0 -> 98.8, camera off
///   centre 76.9 -> 97.3); wrong jumps per hour fall to a third or less and
///   the person reaches for the mouse less than half as often. The same for
///   9 degrees the other way. At 4 degrees: nothing lost, a little gained.
/// - A slow drift instead of a step, a hand that puts the cursor down some
///   way from the eyes, and a person who now and then carries the cursor
///   across WITHOUT looking there: better than no learning with a change of
///   posture, identical to no learning without one.
/// - The person returns to the posture of the calibration: over the whole
///   session learning is ahead on every desk; in the last ten minutes it is
///   level (within 0.2 points either way, which is one to four looks in
///   1,800). Unlearning costs a missed look now and then, and that is the
///   one place where learning is not strictly ahead.
///
/// Why it works where the earlier method did not. The earlier method added a
/// learned dot to the one display the hand went to and refitted that display.
/// Its neighbour kept its old place, the two overlapped, and a look into the
/// overlap belonged to neither. But a change of posture moves what the camera
/// measures for EVERY display by about the same amount, so now one shift is
/// learned for the whole desk and the displays keep their places relative to
/// each other (see "Learning from the mouse" in Engine.swift).
///
/// This is a simulation. The simulated person changes posture sideways and
/// all at once or steadily; real people also move nearer, tilt the head and
/// turn the chair, and a real camera's noise is not a bell curve. The engine
/// is therefore built to do nothing when in doubt, and these numbers say
/// that the idea is sound, not how large the gain will be on a real desk.
final class LearningSimulationTests: XCTestCase {
    private func tally(_ condition: LearningCondition, _ desk: Desk, learning: Bool, seeds: UInt64) -> LearningCondition.Tally {
        let t = LearningCondition.tally(condition, desk: desk, learning: learning, seeds: seeds)
        print(String(
            format: "SIM %-10@ %-21@ learning %@: %@",
            condition.name as NSString, desk.name as NSString, (learning ? "on " : "off") as NSString, t.text as NSString
        ))
        return t
    }

    /// The key claim: after a change of posture learning is a clear win on
    /// every desk, by the measure the product is judged by. Two sessions per
    /// desk here, so that the test stays quick; the thresholds are the ones
    /// asked of forty.
    func testLearningFromTheMouseFollowsAChangeOfPostureOnEveryDesk() {
        let condition = LearningCondition.basic.first { $0.name == "shift=9" }!
        for desk in LearningCondition.desks {
            let on = tally(condition, desk, learning: true, seeds: 2)
            let off = tally(condition, desk, learning: false, seeds: 2)
            XCTAssertGreaterThan(on.lateLooks, 40, "the last third should contain real work")
            XCTAssertGreaterThan(on.lessons, 0, "the session should give something to learn from")
            XCTAssertEqual(off.lessons, 0)
            XCTAssertGreaterThanOrEqual(on.late, off.late + 5, "\(desk.name): looks followed in the last third")
            XCTAssertGreaterThanOrEqual(on.late, 90, "\(desk.name): looks followed in the last third, with learning")
            // Strictly fewer with forty sessions; two sessions on the stacked
            // desk contain a single such jump either way.
            XCTAssertLessThanOrEqual(on.wrongPerHour, off.wrongPerHour, "\(desk.name): jumps nobody asked for")
            XCTAssertLessThan(on.byHand, off.byHand, "\(desk.name): times the person reached for the mouse")
        }
    }

    /// The everyday case, and the reason the earlier method could not stay
    /// switched on: with the posture unchanged, learning must not cost
    /// anything. It costs nothing because it does nothing.
    func testLearningFromTheMouseChangesNothingWhileThePostureIsUnchanged() {
        let condition = LearningCondition.basic.first { $0.name == "shift=0" }!
        for desk in LearningCondition.desks {
            let on = tally(condition, desk, learning: true, seeds: 1)
            let off = tally(condition, desk, learning: false, seeds: 1)
            XCTAssertEqual(on.lessons, 0, "\(desk.name): nothing to learn")
            XCTAssertEqual(on.followed, off.followed, desk.name)
            XCTAssertEqual(on.looks, off.looks, desk.name)
            XCTAssertEqual(on.stray, off.stray, desk.name)
            XCTAssertEqual(on.byHand, off.byHand, desk.name)
        }
    }
}
