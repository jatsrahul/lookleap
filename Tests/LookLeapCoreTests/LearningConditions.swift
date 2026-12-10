import Foundation
@testable import LookLeapCore

/// One way a half-hour session can go wrong for the calibration, as the
/// learning study and the learning tests run it. Every condition is run on
/// every desk, with learning from the mouse on and off, and in every one the
/// person moves the cursor across by hand when it has not followed a look
/// within a second and a half.
struct LearningCondition {
    var name: String
    /// Changes the desk: when and how the posture changes.
    var prepare: (inout Desk) -> Void = { _ in }
    var habits = MouseHabits()

    static let minutes = 30.0
    private static let half = minutes * 60 / 2

    static let desks: [Desk] = [.twoSideBySide, .threeScreens, .laptopBelowMonitor, .cameraOffCentre]

    /// Posture unchanged, and a change of 4, 9 and -9 degrees half-way through.
    static let basic: [LearningCondition] = [
        LearningCondition(name: "shift=0"),
        LearningCondition(name: "shift=4") { $0.postureShift = (half, 4) },
        LearningCondition(name: "shift=9") { $0.postureShift = (half, 9) },
        LearningCondition(name: "shift=-9") { $0.postureShift = (half, -9) },
    ]

    /// The harder cases.
    static let hard: [LearningCondition] = [
        // Nine degrees round after a quarter of the session, and back to the
        // posture of the calibration at half-time. What was learned in
        // between is then wrong and has to be given up again.
        LearningCondition(name: "there+back") {
            $0.postureShift = (minutes * 60 / 4, 9)
            $0.postureShiftEnds = half
        },
        // The same nine degrees, creeping in between minute 5 and minute 20.
        LearningCondition(name: "slow drift") { $0.postureRamp = (5 * 60, 20 * 60, 9) },
        // Posture unchanged, but at every seventh longer look the hand takes
        // the cursor to another display while the eyes stay where they are.
        LearningCondition(name: "blind", habits: MouseHabits(blindCrossings: 0.15)),
        // Both at once: there is something to learn, and something that must not be learned.
        LearningCondition(name: "blind+9", prepare: { $0.postureShift = (half, 9) },
                          habits: MouseHabits(blindCrossings: 0.15)),
        // The change of posture, and a hand that puts the cursor down some
        // way from where the eyes are.
        LearningCondition(name: "aim+9", prepare: { $0.postureShift = (half, 9) },
                          habits: MouseHabits(aimSpread: 0.15)),
    ]

    /// What came of one condition on one desk, summed over the seeds.
    struct Tally {
        var followed = 0, looks = 0, lateFollowed = 0, lateLooks = 0
        var stray = 0, byHand = 0, lessons = 0, blind = 0
        var hours = 0.0

        /// Share of looks followed in the last third of the session, in percent.
        var late: Double { lateLooks == 0 ? 100 : 100 * Double(lateFollowed) / Double(lateLooks) }
        var all: Double { looks == 0 ? 100 : 100 * Double(followed) / Double(looks) }
        var wrongPerHour: Double { hours > 0 ? Double(stray) / hours : 0 }

        var text: String {
            String(
                format: "all %.1f%% late %.1f%% (%d/%d) wrong/h %.2f byHand %d learned %d",
                all, late, lateFollowed, lateLooks, wrongPerHour, byHand, lessons
            )
        }
    }

    static func tally(_ condition: LearningCondition, desk base: Desk, learning: Bool, seeds: UInt64) -> Tally {
        var tally = Tally()
        var settings = LookLeapSettings()
        settings.learnFromMouse = learning
        for seed in 1...seeds {
            var desk = base
            condition.prepare(&desk)
            let r = DeskSimulator.run(
                desk: desk, minutes: minutes, seed: seed, settings: settings,
                handAfter: 1.5, habits: condition.habits
            )
            let late = r.followed(from: minutes * 60 * 2 / 3)
            tally.followed += r.followed
            tally.looks += r.opportunities
            tally.lateFollowed += late.followed
            tally.lateLooks += late.opportunities
            tally.stray += r.strayJumps
            tally.byHand += r.handMoves
            tally.lessons += r.lessons
            tally.blind += r.blindCrossings
            tally.hours += r.hours
        }
        return tally
    }
}
