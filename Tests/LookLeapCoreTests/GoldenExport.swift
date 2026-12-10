import XCTest
@testable import LookLeapCore

// Writes the "golden files": complete records of short simulated sessions,
// with everything that went into the engine and everything that came out.
// The Windows engine (C#) reads the same files, trains from the recorded
// calibration frames, replays every step and must give the same answers.
// That replay is what "the two engines behave the same" means.
//
// This file does nothing in an ordinary test run. To write the files:
//
//     LOOKLEAP_GOLDEN_OUT=/some/directory swift test --filter GoldenExport

/// One engine step, written as a row of twelve values in the order of
/// `GoldenFile.columns`. Rows instead of named values keep two minutes of
/// steps under the size limit.
private struct GoldenStep: Codable {
    var time: Double
    /// The six measurements of the frame; nil when the camera saw no face.
    var features: [Double]?
    var cursor: ScreenPoint
    /// Nil while the hands are idle.
    var hand: HandActivity?
    var jump: (screenID: String, point: ScreenPoint)?
    var hold: String?
    var status: String
    var best: String?
    var bestDistance: Double?
    var separation: Double?
    /// The number of dots in the model after something was learned in this
    /// step. Learning no longer adds dots, so this is the number the
    /// calibration made; it is kept to show that the model is left alone.
    var learnedDots: Int?
    /// The learned shift after something was learned in this step: six
    /// values, or an empty list when the step dropped the shift.
    var learnedShift: [Double]?
    /// The engine's statistics after the step. Not written per step: the last
    /// kept step's count goes to the end of the file.
    var stats = JumpStats()

    init(sample: FaceSample?, now: Double, context: EngineContext, output: EngineOutput, stats: JumpStats) {
        time = now
        features = sample?.features
        cursor = context.cursor
        hand = context.activity == .idle ? nil : context.activity
        jump = output.jump
        hold = output.hold?.rawValue
        status = output.status.rawValue
        best = output.classification?.best
        bestDistance = output.classification?.bestDistance
        separation = output.classification?.separation
        learnedDots = output.learnedProfile?.model.targets.count
        learnedShift = output.learnedProfile.map { $0.learnedShift ?? [] }
        self.stats = stats
    }

    /// A time in seconds, or nil for "never" (JSON has no infinity).
    private static func seconds(_ value: Double) -> Double? { value.isFinite ? value : nil }

    func encode(to encoder: Encoder) throws {
        var row = encoder.unkeyedContainer()
        try row.encode(time)
        try row.encode(features)
        try row.encode([cursor.x, cursor.y])
        if let hand = hand {
            var h = row.nestedUnkeyedContainer()
            try h.encode(GoldenStep.seconds(hand.secondsSinceMouseMove))
            try h.encode(GoldenStep.seconds(hand.secondsSinceKey))
            try h.encode(hand.mouseButtonDown)
        } else {
            try row.encodeNil()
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
        try row.encode(best)
        try row.encode(bestDistance.flatMap(GoldenStep.seconds))
        try row.encode(separation.flatMap(GoldenStep.seconds))
        try row.encode(learnedDots)
        try row.encode(learnedShift)
    }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        time = try row.decode(Double.self)
        features = try row.decode([Double]?.self)
        let c = try row.decode([Double].self)
        cursor = ScreenPoint(x: c[0], y: c[1])
        if try row.decodeNil() {
            hand = nil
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
        best = try row.decode(String?.self)
        bestDistance = try row.decode(Double?.self)
        separation = try row.decode(Double?.self)
        learnedDots = try row.decode(Int?.self)
        learnedShift = try row.decode([Double]?.self)
    }
}

/// What the calibration came to, so the other engine can check its own
/// training before it replays anything.
private struct GoldenTraining: Codable {
    var featureSet: String
    var accuracy: Double
    var grade: String
    var activeFeatures: [Int]
    var scale: [Double]
    var typicalSpan: Double
    var dots: Int
}

private struct GoldenCalibration: Codable {
    var points: [CalibrationPoint]
    /// For every point, the frames recorded while the user looked at it;
    /// every frame is six measurements.
    var samples: [[[Double]]]
}

private struct GoldenEnd: Codable {
    var stats: JumpStats
    /// Dots in the model when the session ended.
    var dots: Int
    /// The learned shift when the session ended; left out when there was none.
    var shift: [Double]?
    /// How often something was learned during the session.
    var lessons: Int
}

private struct GoldenFile: Codable {
    var about: String
    var desk: String
    var seed: UInt64
    /// Simulated seconds covered by `steps`.
    var seconds: Double
    var settings: LookLeapSettings
    var cameraID: String
    var layout: [ScreenInfo]
    var calibration: GoldenCalibration
    var training: GoldenTraining
    var columns: [String]
    var steps: [GoldenStep]
    var end: GoldenEnd

    static let columns = [
        "time", "features (null: no face)", "cursor [x, y]",
        "hand [seconds since mouse move, seconds since key, button down] (null: idle; a null inside: never)",
        "jump [display, x, y] (null: none)", "hold reason (null: jumped)", "status",
        "best display (null: no face)", "bestDistance", "separation",
        "dots in the model after something was learned in this step (null: nothing learned)",
        "the learned shift after something was learned in this step (null: nothing learned; []: the shift was dropped)",
    ]
}

final class GoldenExport: XCTestCase {
    /// A golden file is kept under this many bytes. A session that would not
    /// fit is cut short until it does.
    private static let sizeLimit = 400_000

    func testWriteGoldenFiles() throws {
        guard let path = ProcessInfo.processInfo.environment["LOOKLEAP_GOLDEN_OUT"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // The two standard desks, as the other simulations run them.
        try export(.twoSideBySide, to: directory)
        try export(.threeScreens, to: directory)

        // In those two sessions every look is followed, so nobody touches the
        // mouse, no frame is without a face and nothing is learned. A third
        // session makes all of that happen: one frame in ten is lost, the
        // posture changes after twenty seconds, and the person moves the
        // cursor by hand when it has not come within a second and a half.
        // Two minutes are too short for the engine to learn from it: it hears
        // two corrections by hand and is still waiting for them to agree.
        var changed = Desk.twoSideBySide
        changed.name = "changed_posture"
        changed.dropout = 0.1
        changed.postureShift = (after: 20, azimuth: 9)
        try export(changed, handAfter: 1.5, to: directory)

        // A fourth session records learning itself, both ways. The same desk
        // and the same change of posture, which is undone after seventy
        // seconds. In this session (the seed was chosen for it) the engine
        // learns a shift after 65 seconds and drops it again after 100.
        var thereAndBack = changed
        thereAndBack.name = "posture_there_and_back"
        thereAndBack.postureShiftEnds = 70
        let end = try export(thereAndBack, seed: 5, handAfter: 1.5, to: directory)
        XCTAssertEqual(end.lessons, 2, "a shift learned, and the shift dropped")
        XCTAssertNil(end.shift, "back at the calibration when the session ends")
    }

    /// Writes one session and returns how it ended.
    @discardableResult
    private func export(
        _ desk: Desk, seed: UInt64 = 2026, handAfter: Double? = nil, to directory: URL
    ) throws -> GoldenEnd {
        let minutes = 2.0
        let settings = LookLeapSettings()
        XCTAssertTrue(settings.learnFromMouse, "the sessions are recorded with learning on")

        var recorder: CalibrationRecorder?
        var steps: [GoldenStep] = []
        var observer = SimObserver()
        observer.calibrated = { recorder = $0 }
        observer.stepped = { sample, now, context, output, stats in
            steps.append(GoldenStep(sample: sample, now: now, context: context, output: output, stats: stats))
        }
        _ = DeskSimulator.run(
            desk: desk, minutes: minutes, seed: seed, settings: settings,
            handAfter: handAfter, observer: observer
        )
        guard let recorded = recorder, case .success(let fit) = GazeModel.train(recorder: recorded) else {
            XCTFail("calibration failed for \(desk.name)")
            return GoldenEnd(stats: JumpStats(), dots: 0, shift: nil, lessons: 0)
        }

        func file(keeping count: Int) -> GoldenFile {
            let kept = Array(steps.prefix(count))
            let learnedDots = kept.compactMap { $0.learnedDots }.last
            let shifts = kept.compactMap { $0.learnedShift }
            return GoldenFile(
                about: "A recorded LookLeap session. Train a model from `calibration`, make a profile for "
                    + "`layout` and `cameraID`, start an engine with `settings` and feed it `steps` in order: "
                    + "sample time and engine time are both `time`. It must answer as recorded. "
                    + "Each step is a row; `columns` names its values.",
                desk: desk.name, seed: seed,
                seconds: kept.last?.time ?? 0,
                settings: settings, cameraID: "sim",
                layout: desk.layout.screens,
                calibration: GoldenCalibration(points: recorded.points, samples: recorded.samples),
                training: GoldenTraining(
                    featureSet: fit.quality.featureSet, accuracy: fit.quality.accuracy,
                    grade: fit.quality.grade.rawValue, activeFeatures: fit.model.activeFeatures,
                    scale: fit.model.scale, typicalSpan: fit.model.typicalSpan, dots: fit.model.targets.count
                ),
                columns: GoldenFile.columns,
                steps: kept,
                end: GoldenEnd(
                    stats: kept.last?.stats ?? JumpStats(), dots: learnedDots ?? fit.model.targets.count,
                    shift: shifts.last.flatMap { $0.isEmpty ? nil : $0 }, lessons: shifts.count
                )
            )
        }

        // Shorten the session until the file fits.
        var count = steps.count
        var text = try write(file(keeping: count))
        while text.utf8.count > GoldenExport.sizeLimit, count > 0 {
            count -= max(1, count / 50)
            text = try write(file(keeping: count))
        }
        let url = directory.appendingPathComponent("\(desk.name).json")
        try Data(text.utf8).write(to: url, options: .atomic)

        // Read the file back and replay it here first. If this engine cannot
        // reproduce its own record, the fault is in the file, not in the port.
        let back = try JSONDecoder().decode(GoldenFile.self, from: Data(contentsOf: url))
        try replay(back)
        print(String(
            format: "GOLDEN %@: %d of %d steps, %.1f s, %d bytes, jumps=%d by hand=%d lessons=%d",
            url.lastPathComponent as NSString, count, steps.count, back.seconds, text.utf8.count,
            back.end.stats.jumps, back.end.stats.manualCrossings, back.end.lessons
        ))
        return back.end
    }

    /// The file as text: one value per line at the top, one step per line.
    private func write(_ file: GoldenFile) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func line<T: Encodable>(_ key: String, _ value: T) throws -> String {
            "\"\(key)\": " + String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        var lines = [
            try line("about", file.about),
            try line("desk", file.desk),
            try line("seed", file.seed),
            try line("seconds", file.seconds),
            try line("settings", file.settings),
            try line("cameraID", file.cameraID),
            try line("layout", file.layout),
            try line("calibration", file.calibration),
            try line("training", file.training),
            try line("columns", file.columns),
        ]
        let rows = try file.steps.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        lines.append("\"steps\": [\n" + rows.joined(separator: ",\n") + "\n]")
        lines.append(try line("end", file.end))
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }

    private func replay(_ file: GoldenFile) throws {
        var recorder = CalibrationRecorder(points: file.calibration.points)
        for (index, frames) in file.calibration.samples.enumerated() {
            for frame in frames { recorder.add(FaceSample(time: 0, features: frame), toPoint: index) }
        }
        guard case .success(let fit) = GazeModel.train(recorder: recorder) else {
            return XCTFail("the recorded calibration no longer trains")
        }
        XCTAssertEqual(fit.model.scale, file.training.scale)
        XCTAssertEqual(fit.model.typicalSpan, file.training.typicalSpan)
        XCTAssertEqual(fit.quality.accuracy, file.training.accuracy)

        let layout = ScreenLayout(screens: file.layout)
        var engine = LookLeapEngine(settings: file.settings, profile: CalibrationProfile(
            layoutSignature: layout.signature, cameraID: file.cameraID,
            createdAt: Date(timeIntervalSince1970: 0), model: fit.model, quality: fit.quality
        ))
        for (index, step) in file.steps.enumerated() {
            let out = engine.step(
                sample: step.features.map { FaceSample(time: step.time, features: $0) }, now: step.time,
                environment: EngineContext(layout: layout, cursor: step.cursor, activity: step.hand ?? .idle)
            )
            let same = out.jump?.screenID == step.jump?.screenID && out.jump?.point == step.jump?.point
                && out.hold?.rawValue == step.hold && out.status.rawValue == step.status
                && out.classification?.best == step.best
                && out.classification?.bestDistance == step.bestDistance
                && out.classification?.separation == step.separation
                && out.learnedProfile?.model.targets.count == step.learnedDots
                && out.learnedProfile.map({ $0.learnedShift ?? [] }) == step.learnedShift
            if !same { return XCTFail("\(file.desk): step \(index) at \(step.time) s does not replay") }
        }
        XCTAssertEqual(engine.stats, file.end.stats)
        XCTAssertEqual(engine.profile?.model.targets.count, file.end.dots)
        XCTAssertEqual(engine.profile?.learnedShift, file.end.shift)
    }
}
