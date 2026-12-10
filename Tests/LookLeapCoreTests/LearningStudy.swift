import XCTest
@testable import LookLeapCore

// The measuring tool behind the numbers quoted in LearningSimulationTests:
// learning from the mouse on versus off, over many seeds, on every desk and
// under every kind of change the simulation knows. It prints one line per
// condition and asserts nothing. It does nothing in an ordinary test run:
//
//     LOOKLEAP_STUDY=40 swift test -c release -Xswiftc -enable-testing --filter LearningStudy
//
// (the number is the number of seeds; LOOKLEAP_STUDY_ONLY=on or =off runs
// one side only, LOOKLEAP_STUDY_CASES=basic or =hard one half of the table).
final class LearningStudy: XCTestCase {
    func testManySeeds() {
        let env = ProcessInfo.processInfo.environment
        guard let text = env["LOOKLEAP_STUDY"], let seeds = UInt64(text), seeds > 0 else { return }
        let only = env["LOOKLEAP_STUDY_ONLY"]
        let cases = env["LOOKLEAP_STUDY_CASES"]
        var conditions: [LearningCondition] = []
        if cases != "hard" { conditions += LearningCondition.basic }
        if cases != "basic" { conditions += LearningCondition.hard }
        for condition in conditions {
            for desk in LearningCondition.desks {
                var line = String(format: "STUDY %-12@ %-21@", condition.name as NSString, desk.name as NSString)
                for learning in [false, true] {
                    if let only = only, (only == "on") != learning { continue }
                    let t = LearningCondition.tally(condition, desk: desk, learning: learning, seeds: seeds)
                    line += " | " + (learning ? "ON " : "OFF") + ": " + t.text
                }
                print(line)
            }
        }
    }
}
