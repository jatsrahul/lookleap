import XCTest
@testable import LookLeapCore

// One scripted session in which every "Assist" feature is used: a jump that
// lands where the person looks, a cursor that appears when the hand reaches
// for the mouse, a drag that brings nothing, and scroll mode started by a
// double blink and ended in each of the ways it can end.
//
// The session is run here as a test, and it is also what the Windows engine
// (C#) is checked against: with LOOKLEAP_GOLDEN_OUT set, the whole session
// is written to `assist_session.json` (the calibration frames, every step
// that went into the assistant and everything that came out), and the C#
// test AssistGoldenReplayTests replays it and must answer the same, number
// for number.
//
//     LOOKLEAP_GOLDEN_OUT=../lookleap-windows/tests/LookLeap.Core.Tests/Golden swift test --filter AssistGoldenExport

/// One step of the session: what went into the assistant and what came out.
struct AssistGoldenStep {
    var time: Double
    var features: [Double]?
    var openness: Double?
    var cursor: ScreenPoint
    var hand: HandActivity
    var output: AssistOutput
}

enum AssistSession {
    static let seed: UInt64 = 2026
    static let name = "assist_session"

    /// Two displays side by side, calibrated with nine dots.
    static var desk: Desk { .twoSideBySide }

    /// The three switches on; everything else as it comes.
    static var settings: LookLeapSettings {
        var s = LookLeapSettings()
        s.jumpTarget = .gaze
        s.warpOnTouch = true
        s.blinkScroll = true
        return s
    }

    /// Where the person looks, from `from` seconds on: a place on a display,
    /// or (display nil) away from every display at the angles `u`, `v`.
    private static let looks: [(from: Double, display: Int?, u: Double, v: Double)] = [
        (0, 0, 0.5, 0.5),
        (2, 1, 0.75, 0.3),      // across to the right display: a jump that lands by the look
        (5, 1, 0.25, 0.75),     // elsewhere on it; the hand reaches at 6.5
        (7.5, 1, 0.8, 0.8),     // elsewhere again; a drag starts at 9
        (9.7, 1, 0.5, 0.35),    // the hand brings the cursor here; reading starts
        (13.6, 1, 0.5, 0.7),    // scroll mode is on: lower
        (15.5, 1, 0.5, 0.1),    // higher
        (17, 1, 0.5, 0.35),     // back to the start
        (25, 0, 0.3, 0.4),      // across to the left display, in scroll mode
        (32, nil, -5, -55),     // a phone on the desk
        (33.2, 0, 0.7, 0.6),
    ]
    /// The hand moves the mouse during these seconds…
    private static let moving: [ClosedRange<Double>] = [6.5...6.9, 9.0...9.5, 10.0...10.4]
    /// …holds its button during these…
    private static let button: [ClosedRange<Double>] = [9.0...9.5]
    /// …at these moments it has brought the cursor to where the person looks…
    private static let carried: [Double] = [10.2]
    /// …and at these it presses a key.
    private static let keys: [Double] = [22.3]
    /// The camera sees no face during these seconds.
    private static let noFace: [ClosedRange<Double>] = [28.5...30.2]
    /// The analyzer cannot read the eyes during these (glare).
    private static let noEyes: [ClosedRange<Double>] = [19.6...20.2]
    /// A blink nobody meant…
    private static let ordinaryBlinks: [Double] = [3.5, 8.2, 31.0]
    /// …and the deliberate pairs: on, off, on (a key ends it), on (a turn to
    /// the other display ends it), on (the face is lost).
    private static let doubleBlinks: [Double] = [12.0, 18.0, 20.5, 23.0, 26.5]
    static let end = 34.5

    /// The same with the cursor following the look inside a display, and scrolling off.
    static let followName = "follow_session"
    static var followSettings: LookLeapSettings {
        var s = LookLeapSettings()
        s.jumpTarget = .gaze
        s.warpOnTouch = true
        s.followInside = true
        return s
    }

    /// Runs the session. Returns the camera frames of the calibration and every step.
    static func run(_ settings: LookLeapSettings = AssistSession.settings) -> (recorder: CalibrationRecorder, profile: CalibrationProfile, steps: [AssistGoldenStep], assistant: LookLeapAssistant)? {
        var rng = SeededRNG(seed: seed)
        let desk = self.desk
        let recorder = AssistSimulator.record(desk: desk, rng: &rng, detail: .precise)
        guard case .success(let fit) = GazeModel.train(recorder: recorder) else { return nil }
        let layout = desk.layout
        let profile = CalibrationProfile(
            layoutSignature: layout.signature, cameraID: "sim", createdAt: Date(timeIntervalSince1970: 0),
            model: fit.model, quality: fit.quality
        )
        var assistant = LookLeapAssistant(settings: settings, profile: profile)

        var lids: [AssistSimulator.LidBlink] = []
        for start in ordinaryBlinks {
            lids.append(AssistSimulator.LidBlink(start: start, down: 0.09, shut: 0.03, up: 0.24, depth: 1))
        }
        for start in doubleBlinks {
            let first = AssistSimulator.LidBlink(start: start, down: 0.09, shut: 0.32, up: 0.19, depth: 1)
            lids.append(first)
            lids.append(AssistSimulator.LidBlink(start: first.end + 0.2, down: 0.09, shut: 0.32, up: 0.19, depth: 1))
        }

        var person = AssistSimulator.Person(desk: desk)
        var steps: [AssistGoldenStep] = []
        var cursor = desk.screens[0].info.frame.center
        var t = 0.0
        var looking = -1
        var mouseMovedAt = -Double.infinity
        var keyPressedAt = -Double.infinity
        var carriedDone = 0
        var keysDone = 0

        while t < end {
            // Where the person looks now.
            while looking + 1 < looks.count, looks[looking + 1].from <= t {
                looking += 1
                let look = looks[looking]
                if let display = look.display {
                    person.look(screen: display, u: look.u, v: look.v, rng: &rng)
                } else {
                    person.user.look(az: look.u, el: look.v)
                }
            }
            // What the hand does.
            if moving.contains(where: { $0.contains(t) }) {
                mouseMovedAt = t - 0.004
                if let screen = layout.screen(containing: cursor) {
                    cursor = screen.frame.clamped(ScreenPoint(x: cursor.x + 4, y: cursor.y + 2), inset: 6)
                }
            }
            if carriedDone < carried.count, carried[carriedDone] <= t {
                carriedDone += 1
                let look = looks[looking]
                if let display = look.display {
                    let exact = desk.screens[display].info.frame.point(u: look.u, v: look.v)
                    cursor = ScreenPoint(x: exact.x.rounded(), y: exact.y.rounded())
                }
            }
            if keysDone < keys.count, keys[keysDone] <= t {
                keyPressedAt = keys[keysDone]
                keysDone += 1
            }
            let hand = HandActivity(
                secondsSinceMouseMove: t - mouseMovedAt, secondsSinceKey: t - keyPressedAt,
                mouseButtonDown: button.contains { $0.contains(t) }
            )
            // What the camera sees.
            let measured = person.frame(at: t, rng: &rng)
            let closure = lids.map { $0.closure(at: t) }.max() ?? 0
            let reading = 0.3 * (0.25 + 0.75 * (1 - closure)) * (1 + 0.03 * rng.normal())
            let features: [Double]? = noFace.contains { $0.contains(t) } ? nil : measured
            let openness: Double? = noEyes.contains { $0.contains(t) } ? nil : reading

            let out = assistant.step(
                sample: features.map { FaceSample(time: t, features: $0, eyeOpenness: openness) }, now: t,
                environment: EngineContext(layout: layout, cursor: cursor, activity: hand)
            )
            steps.append(AssistGoldenStep(
                time: t, features: features, openness: features == nil ? nil : openness,
                cursor: cursor, hand: hand, output: out
            ))
            if let jump = out.engine.jump { cursor = jump.point }
            if let warp = out.warp { cursor = warp }
            t += out.nextInterval
        }
        return (recorder, profile, steps, assistant)
    }
}

// MARK: The file

/// One step as it stands in the file: a row of fifteen values in the order of
/// `AssistGoldenFile.columns`. Rows instead of named values keep the session
/// under the size limit.
struct AssistGoldenRow: Codable {
    var time: Double
    var features: [Double]?
    var openness: Double?
    var cursor: ScreenPoint
    var hand: HandActivity
    var jump: (screenID: String, point: ScreenPoint)?
    var hold: String?
    var status: String
    var warp: ScreenPoint?
    var scrollLines: Double
    var scrolling: Bool
    var gaze: GazeEstimate?
    var facing: String?
    var nextInterval: Double
    var allowStillFrameReuse: Bool

    init(_ step: AssistGoldenStep) {
        self.init(time: step.time, features: step.features, openness: step.openness, cursor: step.cursor,
                  hand: step.hand, output: step.output)
    }

    init(time: Double, features: [Double]?, openness: Double?, cursor: ScreenPoint, hand: HandActivity,
         output: AssistOutput) {
        self.time = time
        self.features = features
        self.openness = openness
        self.cursor = cursor
        self.hand = hand
        jump = output.engine.jump
        hold = output.engine.hold?.rawValue
        status = output.engine.status.rawValue
        warp = output.warp
        scrollLines = output.scrollLines
        scrolling = output.scrolling
        gaze = output.gaze
        facing = output.facingScreenID
        nextInterval = output.nextInterval
        allowStillFrameReuse = output.allowStillFrameReuse
    }

    /// True when `output` is what this row says came out of the step, number for number.
    func matches(_ output: AssistOutput) -> Bool {
        let other = AssistGoldenRow(
            time: time, features: features, openness: openness, cursor: cursor, hand: hand, output: output
        )
        return other.jump?.screenID == jump?.screenID && other.jump?.point == jump?.point
            && other.hold == hold && other.status == status && other.warp == warp
            && other.scrollLines == scrollLines && other.scrolling == scrolling && other.gaze == gaze
            && other.facing == facing && other.nextInterval == nextInterval
            && other.allowStillFrameReuse == allowStillFrameReuse
    }

    /// A time in seconds, or nil for "never" (JSON has no infinity).
    private static func seconds(_ value: Double) -> Double? { value.isFinite ? value : nil }

    func encode(to encoder: Encoder) throws {
        var row = encoder.unkeyedContainer()
        try row.encode(time)
        try row.encode(features)
        try row.encode(openness)
        try row.encode([cursor.x, cursor.y])
        if hand == .idle {
            try row.encodeNil()
        } else {
            var h = row.nestedUnkeyedContainer()
            try h.encode(AssistGoldenRow.seconds(hand.secondsSinceMouseMove))
            try h.encode(AssistGoldenRow.seconds(hand.secondsSinceKey))
            try h.encode(hand.mouseButtonDown)
        }
        if let jump = jump {
            var j = row.nestedUnkeyedContainer()
            try j.encode(jump.screenID)
            try j.encode(jump.point.x)
            try j.encode(jump.point.y)
        } else {
            try row.encodeNil()
        }
        try row.encode(hold)
        try row.encode(status)
        try row.encode(warp.map { [$0.x, $0.y] })
        try row.encode(scrollLines)
        try row.encode(scrolling)
        if let gaze = gaze {
            var g = row.nestedUnkeyedContainer()
            try g.encode(gaze.screenID)
            try g.encode(gaze.point.x)
            try g.encode(gaze.point.y)
            try g.encode(gaze.u)
            try g.encode(gaze.v)
            try g.encode(gaze.steady)
        } else {
            try row.encodeNil()
        }
        try row.encode(facing)
        try row.encode(nextInterval)
        try row.encode(allowStillFrameReuse)
    }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        time = try row.decode(Double.self)
        features = try row.decode([Double]?.self)
        openness = try row.decode(Double?.self)
        let c = try row.decode([Double].self)
        cursor = ScreenPoint(x: c[0], y: c[1])
        if try row.decodeNil() {
            hand = .idle
        } else {
            var h = try row.nestedUnkeyedContainer()
            let mouse = try h.decode(Double?.self) ?? .infinity
            let key = try h.decode(Double?.self) ?? .infinity
            hand = HandActivity(secondsSinceMouseMove: mouse, secondsSinceKey: key, mouseButtonDown: try h.decode(Bool.self))
        }
        if try row.decodeNil() {
            jump = nil
        } else {
            var j = try row.nestedUnkeyedContainer()
            let id = try j.decode(String.self)
            jump = (id, ScreenPoint(x: try j.decode(Double.self), y: try j.decode(Double.self)))
        }
        hold = try row.decode(String?.self)
        status = try row.decode(String.self)
        warp = try row.decode([Double]?.self).map { ScreenPoint(x: $0[0], y: $0[1]) }
        scrollLines = try row.decode(Double.self)
        scrolling = try row.decode(Bool.self)
        if try row.decodeNil() {
            gaze = nil
        } else {
            var g = try row.nestedUnkeyedContainer()
            let id = try g.decode(String.self)
            let point = ScreenPoint(x: try g.decode(Double.self), y: try g.decode(Double.self))
            let u = try g.decode(Double.self)
            let v = try g.decode(Double.self)
            gaze = GazeEstimate(screenID: id, point: point, u: u, v: v, steady: try g.decode(Bool.self))
        }
        facing = try row.decode(String?.self)
        nextInterval = try row.decode(Double.self)
        allowStillFrameReuse = try row.decode(Bool.self)
    }
}

private struct AssistGoldenCalibration: Codable {
    var points: [CalibrationPoint]
    /// For every point, the frames recorded while the person looked at it;
    /// every frame is six measurements.
    var samples: [[[Double]]]
}

private struct AssistGoldenEnd: Codable {
    var stats: JumpStats
    var assist: AssistStats
}

private struct AssistGoldenFile: Codable {
    var about: String
    var desk: String
    var seed: UInt64
    /// Simulated seconds covered by `steps`.
    var seconds: Double
    var settings: LookLeapSettings
    var cameraID: String
    var layout: [ScreenInfo]
    var calibration: AssistGoldenCalibration
    var columns: [String]
    var steps: [AssistGoldenRow]
    var end: AssistGoldenEnd

    static let about = "A recorded LookLeap session with the Assist features on. Train a model from `calibration`, "
        + "make a profile for `layout` and `cameraID`, start an assistant with `settings` and feed it `steps` in "
        + "order: sample time and step time are both `time`. It must answer as recorded, number for number. "
        + "Each step is a row; `columns` names its values."

    static let columns = [
        "time", "features (null: no face)", "eye openness (null: unknown)", "cursor [x, y]",
        "hand [seconds since mouse move, seconds since key, button down] (null: idle; a null inside: never)",
        "jump [display, x, y] (null: none)", "hold reason (null: jumped)", "status",
        "warp [x, y] (null: none)", "lines to scroll", "scroll mode on",
        "gaze [display, x, y, u, v, steady] (null: none)", "display faced (null: none)",
        "next interval", "still frames may be reused",
    ]

    /// The file as text: one value per line at the top, one step per line.
    func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func line<T: Encodable>(_ key: String, _ value: T) throws -> String {
            "\"\(key)\": " + String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        var lines = [
            try line("about", about),
            try line("desk", desk),
            try line("seed", seed),
            try line("seconds", seconds),
            try line("settings", settings),
            try line("cameraID", cameraID),
            try line("layout", layout),
            try line("calibration", calibration),
            try line("columns", columns),
        ]
        let rows = try steps.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        lines.append("\"steps\": [\n" + rows.joined(separator: ",\n") + "\n]")
        lines.append(try line("end", end))
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }
}

final class AssistGoldenExport: XCTestCase {
    /// The file is kept under this many bytes.
    private static let sizeLimit = 400_000

    /// The session does what it was written to show. This runs in every test
    /// run; it is also the first thing to look at when the C# replay fails.
    func testTheSessionUsesEveryFeature() throws {
        guard let session = AssistSession.run() else { return XCTFail("the calibration did not train") }
        let steps = session.steps
        XCTAssertTrue(session.profile.isPrecise)
        func during(_ range: ClosedRange<Double>) -> [AssistGoldenStep] { steps.filter { range.contains($0.time) } }
        func scrolling(at time: Double) -> Bool { steps.last { $0.time <= time }?.output.scrolling ?? false }

        // 2 s: the look goes to the right display and the cursor lands by it.
        let jumps = steps.filter { $0.output.engine.jump != nil }
        XCTAssertEqual(jumps.map { $0.output.engine.jump!.screenID }, ["R", "L"])
        XCTAssertEqual(jumps[0].time, 2.3, accuracy: 0.25)
        let first = jumps[0].output.engine.jump!.point
        let frame = AssistSession.desk.screens[1].info.frame
        XCTAssertLessThan(first.distance(to: frame.point(u: 0.75, v: 0.3)), 0.25 * frame.width)
        XCTAssertEqual(jumps[0].output.gaze?.point, first)
        XCTAssertEqual(session.assistant.assistStats.gazeLandings, 2)

        // 6.5 s: the hand reaches for the mouse and the cursor appears at the look.
        let warps = steps.filter { $0.output.warp != nil }
        XCTAssertEqual(warps.count, 1)
        XCTAssertEqual(warps.first?.time ?? 0, 6.5, accuracy: 0.06)
        XCTAssertLessThan(warps[0].output.warp!.distance(to: frame.point(u: 0.25, v: 0.75)), 0.15 * frame.width)
        XCTAssertTrue(steps.allSatisfy { $0.output.warp == nil || $0.output.engine.jump == nil })
        // 9 s: a drag brings nothing, although the look is far from the cursor.
        XCTAssertTrue(during(9.0...9.6).contains { $0.hand.mouseButtonDown })
        XCTAssertEqual(session.assistant.assistStats.warps, 1)

        // Single blinks at 3.5, 8.2 and 31 s: nothing.
        XCTAssertTrue(during(0...12.9).allSatisfy { !$0.output.scrolling && $0.output.scrollLines == 0 })
        // 12 s: a double blink; scroll mode is on a good second later.
        XCTAssertFalse(scrolling(at: 13.1))
        XCTAssertTrue(scrolling(at: 13.5))
        XCTAssertGreaterThan(during(13.6...15.5).reduce(0) { $0 + $1.output.scrollLines }, 5, "lower: down")
        XCTAssertLessThan(during(15.5...17.0).reduce(0) { $0 + $1.output.scrollLines }, -2, "higher: up")
        XCTAssertEqual(during(17.85...18.0).reduce(0) { $0 + $1.output.scrollLines }, 0, "back at the start: still")
        // 18 s: another double blink ends it. Unreadable eyes at 19.6 s start nothing.
        XCTAssertTrue(scrolling(at: 19.0))
        XCTAssertFalse(scrolling(at: 19.5))
        XCTAssertFalse(scrolling(at: 20.4))
        // 20.5 s: on again; the key at 22.3 s ends it.
        XCTAssertTrue(scrolling(at: 22.25))
        XCTAssertFalse(scrolling(at: 22.4))
        // 23 s: on again; turning to the left display at 25 s ends it.
        XCTAssertTrue(scrolling(at: 24.9))
        XCTAssertEqual(jumps[1].time, 25.3, accuracy: 0.25)
        XCTAssertFalse(jumps[1].output.scrolling)
        // 26.5 s: on again; the face is lost at 28.5 s, and a second later it ends.
        XCTAssertTrue(scrolling(at: 28.4))
        XCTAssertTrue(scrolling(at: 29.2))
        XCTAssertFalse(scrolling(at: 29.8))
        XCTAssertFalse(scrolling(at: AssistSession.end))
        XCTAssertEqual(session.assistant.assistStats.scrollSessions, 4)
        XCTAssertTrue(during(32.3...33.0).allSatisfy { $0.output.engine.status == .lookingAway && $0.output.gaze == nil })

        // The rhythm: twenty a second, thirty in scroll mode, and no reuse of still frames.
        XCTAssertTrue(steps.allSatisfy { !$0.output.allowStillFrameReuse })
        XCTAssertTrue(steps.allSatisfy { $0.output.nextInterval == ($0.output.scrolling ? 1.0 / 30 : 1.0 / 20) })
        // Nothing in this session is learned from the mouse: the hand never
        // carries the cursor to another display.
        XCTAssertTrue(steps.allSatisfy { $0.output.engine.learnedProfile == nil })
        XCTAssertEqual(session.assistant.stats.manualCrossings, 0)
    }

    func testWriteAssistGoldenFile() throws {
        guard let path = ProcessInfo.processInfo.environment["LOOKLEAP_GOLDEN_OUT"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(AssistSession.name, AssistSession.settings, to: directory)
        try write(AssistSession.followName, AssistSession.followSettings, to: directory)
    }

    func testTheFollowSessionFollows() throws {
        guard let session = AssistSession.run(AssistSession.followSettings) else { return XCTFail("the calibration did not train") }
        XCTAssertGreaterThanOrEqual(session.assistant.assistStats.follows, 2)
        XCTAssertEqual(session.assistant.assistStats.scrollSessions, 0)
    }

    private func write(_ name: String, _ settings: LookLeapSettings, to directory: URL) throws {
        guard let session = AssistSession.run(settings) else { return XCTFail("the calibration did not train") }

        let file = AssistGoldenFile(
            about: AssistGoldenFile.about, desk: name, seed: AssistSession.seed,
            seconds: session.steps.last?.time ?? 0, settings: settings,
            cameraID: session.profile.cameraID, layout: AssistSession.desk.layout.screens,
            calibration: AssistGoldenCalibration(points: session.recorder.points, samples: session.recorder.samples),
            columns: AssistGoldenFile.columns, steps: session.steps.map(AssistGoldenRow.init),
            end: AssistGoldenEnd(stats: session.assistant.stats, assist: session.assistant.assistStats)
        )
        let text = try file.text()
        XCTAssertLessThan(text.utf8.count, AssistGoldenExport.sizeLimit, "the session has to be made shorter")
        let url = directory.appendingPathComponent("\(name).json")
        try Data(text.utf8).write(to: url, options: .atomic)

        // Read the file back and replay it here first. If this engine cannot
        // reproduce its own record, the fault is in the file, not in the port.
        let back = try JSONDecoder().decode(AssistGoldenFile.self, from: Data(contentsOf: url))
        replay(back)
        print("GOLDEN \(url.lastPathComponent): \(back.steps.count) steps, \(back.seconds) s, \(text.utf8.count) bytes, "
            + "jumps=\(back.end.stats.jumps) landings by look=\(back.end.assist.gazeLandings) "
            + "warps=\(back.end.assist.warps) scroll sessions=\(back.end.assist.scrollSessions)")
    }

    private func replay(_ file: AssistGoldenFile) {
        var recorder = CalibrationRecorder(points: file.calibration.points)
        for (index, frames) in file.calibration.samples.enumerated() {
            for frame in frames { recorder.add(FaceSample(time: 0, features: frame), toPoint: index) }
        }
        guard case .success(let fit) = GazeModel.train(recorder: recorder) else {
            return XCTFail("the recorded calibration no longer trains")
        }
        let layout = ScreenLayout(screens: file.layout)
        var assistant = LookLeapAssistant(settings: file.settings, profile: CalibrationProfile(
            layoutSignature: layout.signature, cameraID: file.cameraID,
            createdAt: Date(timeIntervalSince1970: 0), model: fit.model, quality: fit.quality
        ))
        for (index, row) in file.steps.enumerated() {
            let out = assistant.step(
                sample: row.features.map { FaceSample(time: row.time, features: $0, eyeOpenness: row.openness) },
                now: row.time, environment: EngineContext(layout: layout, cursor: row.cursor, activity: row.hand)
            )
            if !row.matches(out) { return XCTFail("step \(index) at \(row.time) s does not replay") }
        }
        XCTAssertEqual(assistant.stats, file.end.stats)
        XCTAssertEqual(assistant.assistStats, file.end.assist)
    }
}
