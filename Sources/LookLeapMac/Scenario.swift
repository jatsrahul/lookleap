import Foundation
import LookLeapCore

/// The script that goes with the recorded footage in `Fixtures/clips`
/// (`scenario.json`): which stretch of which clip stands for "looking at
/// screen 1 / screen 2" during calibration, and an ordered list of steps with
/// what the cursor must do in each.
///
/// The automated end-to-end run (`--autotest`) and the unit test
/// `ScenarioTests` both read the script through this type, so the two can
/// never disagree about which frames a step plays or what counts as a pass.
/// Nothing in here touches the screen, the camera or the cursor.
public struct Scenario {
    /// Frames `from`...`to` of one clip, optionally followed by `repeatLast`
    /// extra frames.
    public struct Stretch: Equatable {
        public var clip: String
        public var from: Int
        public var to: Int
        public var repeatLast: Int

        public init(clip: String, from: Int, to: Int, repeatLast: Int = 0) {
            self.clip = clip
            self.from = from
            self.to = to
            self.repeatLast = repeatLast
        }
    }

    /// What the cursor must do during a step.
    public enum Expectation: Equatable {
        /// By the end of the step the cursor is on this screen (1 = leftmost),
        /// and every jump during the step went there.
        case screen(Int)
        /// No jump during the step.
        case stay
        /// Anything goes; the step is only reported.
        case any

        /// The way the expectation is written in reports: "1", "2", "stay", "any".
        public var text: String {
            switch self {
            case .screen(let number): return String(number)
            case .stay: return "stay"
            case .any: return "any"
            }
        }

        public var isJudged: Bool {
            self != .any
        }
    }

    public struct Step: Equatable {
        public var name: String
        public var stretch: Stretch
        public var expect: Expectation

        public init(name: String, stretch: Stretch, expect: Expectation) {
            self.name = name
            self.stretch = stretch
            self.expect = expect
        }
    }

    /// One cursor jump during a step.
    public struct Jump: Equatable {
        /// Seconds from the first frame of the step to the jump.
        public var seconds: Double
        /// The screen the cursor was sent to (1 = leftmost; 0 when unknown).
        public var screen: Int

        public init(seconds: Double, screen: Int) {
            self.seconds = seconds
            self.screen = screen
        }
    }

    public struct LoadError: Error, CustomStringConvertible {
        public var description: String

        public init(_ description: String) {
            self.description = description
        }
    }

    public var framesPerSecond: Double
    /// Calibration footage by screen number (1 = leftmost display).
    public var calibration: [Int: Stretch]
    public var steps: [Step]

    public init(framesPerSecond: Double, calibration: [Int: Stretch], steps: [Step]) {
        self.framesPerSecond = framesPerSecond
        self.calibration = calibration
        self.steps = steps
    }

    // MARK: Reading scenario.json

    public static func load(from url: URL) throws -> Scenario {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw LoadError("\(url.path) could not be read: \(error.localizedDescription)")
        }
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> Scenario {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any]
        else { throw LoadError("scenario.json is not a JSON object") }

        var calibration: [Int: Stretch] = [:]
        for (key, value) in (json["calibration"] as? [String: Any]) ?? [:] {
            guard let number = Int(key), let entry = value as? [String: Any],
                  let stretch = stretch(from: entry)
            else { throw LoadError("scenario.json: the calibration entry \"\(key)\" cannot be read") }
            calibration[number] = stretch
        }

        var steps: [Step] = []
        for (index, value) in ((json["steps"] as? [Any]) ?? []).enumerated() {
            guard let entry = value as? [String: Any], let stretch = stretch(from: entry),
                  let expect = expectation(from: entry["expect"])
            else { throw LoadError("scenario.json: step \(index + 1) cannot be read") }
            let name = (entry["name"] as? String) ?? "step \(index + 1)"
            steps.append(Step(name: name, stretch: stretch, expect: expect))
        }
        guard !steps.isEmpty else { throw LoadError("scenario.json has no steps") }

        let rate = asDouble(json["framesPerSecond"]) ?? 10
        return Scenario(
            framesPerSecond: rate > 0 ? rate : 10, calibration: calibration, steps: steps
        )
    }

    /// A JSON number as a Double, whichever numeric type the parser chose for it.
    private static func asDouble(_ value: Any?) -> Double? {
        if let exact = value as? Double { return exact }
        if let whole = value as? Int { return Double(whole) }
        if let boxed = value as? NSNumber { return boxed.doubleValue }
        return nil
    }

    private static func asInt(_ value: Any?) -> Int? {
        if let exact = value as? Int { return exact }
        if let fraction = asDouble(value), fraction == fraction.rounded(), abs(fraction) < 1_000_000 {
            return Int(fraction)
        }
        return nil
    }

    private static func stretch(from entry: [String: Any]) -> Stretch? {
        guard let clip = entry["clip"] as? String, !clip.isEmpty,
              let from = asInt(entry["from"]), let to = asInt(entry["to"]),
              from >= 1, to >= from
        else { return nil }
        let extra = asInt(entry["repeatLast"]) ?? 0
        return Stretch(clip: clip, from: from, to: to, repeatLast: max(extra, 0))
    }

    private static func expectation(from value: Any?) -> Expectation? {
        if let word = value as? String {
            switch word {
            case "stay": return .stay
            case "any": return .any
            default:
                if let number = Int(word), number >= 1 { return .screen(number) }
                return nil
            }
        }
        if let number = asInt(value), number >= 1 { return .screen(number) }
        return nil
    }

    // MARK: Frames

    /// How many of the last frames of a range are cycled for `repeatLast`.
    public static let repeatWindow = 6

    /// The frame numbers a stretch plays, in order: `from`...`to`, then
    /// `repeatLast` more made by going round the last six frames of the range
    /// (or the whole range when it is shorter than six).
    public static func frameNumbers(of stretch: Stretch) -> [Int] {
        guard stretch.to >= stretch.from else { return [] }
        var numbers = Array(stretch.from...stretch.to)
        let tail = Array(numbers.suffix(repeatWindow))
        if stretch.repeatLast > 0, !tail.isEmpty {
            for extra in 0..<stretch.repeatLast {
                numbers.append(tail[extra % tail.count])
            }
        }
        return numbers
    }

    /// `<folder>/<clip>/fNNN.jpg`
    public static func frameURL(in folder: URL, clip: String, number: Int) -> URL {
        folder
            .appendingPathComponent(clip)
            .appendingPathComponent(String(format: "f%03d.jpg", number))
    }

    public static func frameURLs(of stretch: Stretch, in folder: URL) -> [URL] {
        frameNumbers(of: stretch).map { frameURL(in: folder, clip: stretch.clip, number: $0) }
    }

    /// Splits `count` things into `parts` consecutive shares of as equal a
    /// size as possible; returns the indices in each share. Used to hand a
    /// calibration stretch out evenly among the dots of one screen.
    public static func shares(of count: Int, among parts: Int) -> [[Int]] {
        guard parts > 0 else { return [] }
        var result: [[Int]] = []
        for part in 0..<parts {
            let start = part * count / parts
            let end = (part + 1) * count / parts
            result.append(start < end ? Array(start..<end) : [])
        }
        return result
    }

    // MARK: Screens

    /// The scenario numbers screens from 1, left to right (then top to
    /// bottom): the same order in which calibration walks across the desk.
    public static func screenIDs(in layout: ScreenLayout) -> [String] {
        layout.screens
            .sorted { ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y) }
            .map { $0.id }
    }

    /// The scenario's number for a screen, or nil when the screen is unknown.
    public static func screenNumber(of id: String?, in layout: ScreenLayout) -> Int? {
        guard let id = id, let index = screenIDs(in: layout).firstIndex(of: id) else { return nil }
        return index + 1
    }

    // MARK: Judging

    /// Whether a step went as the scenario says. `jumps` are the screens the
    /// cursor was sent to during the step, in order; `endScreen` is where the
    /// cursor was when the step ended.
    public static func passes(_ expect: Expectation, jumps: [Int], endScreen: Int?) -> Bool {
        switch expect {
        case .any:
            return true
        case .stay:
            return jumps.isEmpty
        case .screen(let wanted):
            return endScreen == wanted && jumps.allSatisfy { $0 == wanted }
        }
    }

    /// One line per step, the same in the unit test's output and in the
    /// end-to-end run's summary:
    /// `SCENARIO <step name>: expect=<...> jumps=<list> end=<screen> PASS|FAIL`
    public static func line(
        name: String, expect: Expectation, jumps: [Jump], endScreen: Int?, passed: Bool
    ) -> String {
        let list = jumps
            .map { String(format: "%d@%.1fs", $0.screen, $0.seconds) }
            .joined(separator: ", ")
        let end = endScreen.map { String($0) } ?? "?"
        return "SCENARIO \(name): expect=\(expect.text) jumps=[\(list)] end=\(end) "
            + (passed ? "PASS" : "FAIL")
    }
}
