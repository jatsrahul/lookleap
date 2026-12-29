import AppKit
import Foundation
import LookLeapCore

/// Takes pictures of the app's own views. A view is asked to draw itself into
/// a bitmap, so no screen-recording permission is involved.
enum ViewSnapshot {
    static func png(of view: NSView) -> Data? {
        let bounds = view.bounds
        guard bounds.width >= 1, bounds.height >= 1,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds)
        else { return nil }
        view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// `--autotest <folder>`: the app drives itself through the whole user
/// journey with nobody at the keyboard, and writes down what happened.
///
/// It needs `--test-layout split` (two halves of the one display stand in
/// for two displays) and `--replay <clips>` (recorded footage stands in for
/// the camera). Everything in between is the real thing: the real control
/// panel, the real calibration steered through the same entry points as the
/// keys, the real frame path, engine and cursor.
///
/// In order: open the panel and take its picture; calibrate; play the
/// scenario's steps in real time and note every cursor jump; open the panel
/// again; then the second part, the eye features (`EyesJourney`); write
/// `report.json` and `summary.txt`; exit with 0 when everything that is
/// judged passed, 1 when not, 2 when the run took too long.
final class AutoTest {
    /// The whole run must be over within this many seconds. The two parts
    /// take about two minutes together; the build machine's own watchdog
    /// steps in at 180.
    static let timeout: TimeInterval = 200

    private enum Stage {
        case settling
        case panelBefore
        case beforeCalibration
        case calibrationIntro
        case calibrating
        case calibrationResult
        case afterCalibration
        case playing
        case panelAfter
        case wholePanel
        case eyes
        case closing
    }

    private struct JumpRecord {
        var seconds: Double
        var screen: Int?
        var screenID: String
        var sentTo: ScreenPoint
        var landedAt: ScreenPoint?
    }

    private struct StepRecord {
        var frameCount: Int
        var framesHandled = 0
        var startedAt: TimeInterval?
        var jumps: [JumpRecord] = []
        var endScreen: Int?
        var passed: Bool?
    }

    private unowned let app: AppCoordinator
    private let replay: ReplaySource
    private let output: URL
    private let scenario: Scenario
    private let startedAt = AppInfo.now

    private var timer: Timer?
    private var stage = Stage.settling
    private var stageSince = AppInfo.now
    private var finished = false
    private var problems: [String] = []
    private var pictures: [String] = []

    // Calibration
    private var tookLeftDot = false
    private var tookRightDot = false
    private var calibrationCompleted = false
    private var calibrationQuality: CalibrationQuality?
    private var calibrationFailure: String?

    // Steps
    private var steps: [StepRecord] = []
    private var stepsJudged = 0
    private var previewOpenedAt: TimeInterval?
    private var previewDone = false
    private var wholePanel: NSView?
    /// The second part of the journey, once the first has gone through.
    private var eyes: EyesJourney?

    init(app: AppCoordinator, replay: ReplaySource, output: URL) {
        self.app = app
        self.replay = replay
        self.output = output
        self.scenario = replay.scenario
    }

    // MARK: Start and stop

    func begin() {
        // 1. Tracking is on and nothing is calibrated (the state file is new).
        //    The cursor starts in the middle of the right half.
        let layout = app.currentLayout
        let ids = Scenario.screenIDs(in: layout)
        if ids.count >= 2, let right = layout.screen(withID: ids[1]) {
            CursorController.warp(to: right.frame.center)
        } else {
            problems.append("The split layout did not give two displays.")
        }

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // If the main thread itself is stuck (a dialog nobody can answer),
        // the timer above never fires. This backstop still ends the run.
        DispatchQueue.global().asyncAfter(deadline: .now() + AutoTest.timeout + 10) {
            FileHandle.standardError.write(Data("LookLeap autotest: the app stopped responding; giving up.\n".utf8))
            exit(2)
        }
    }

    /// Ends a run that cannot even begin, with the reason where the build
    /// machine's log will show it.
    static func abandon(_ reason: String, output: URL) -> Never {
        let text = "LookLeap end-to-end run: FAIL\n\(reason)\n"
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: output.appendingPathComponent("summary.txt"))
        print(text)
        TestMode.removeTemporaryState()
        exit(1)
    }

    /// Something that went wrong without stopping the run; it ends up in the report.
    func note(problem: String) {
        problems.append(problem)
    }

    private func enter(_ next: Stage) {
        stage = next
        stageSince = AppInfo.now
    }

    // MARK: The journey

    private func tick() {
        guard !finished else { return }
        let now = AppInfo.now
        if now - startedAt > AutoTest.timeout {
            finish(timedOut: true)
            return
        }
        let elapsed = now - stageSince

        switch stage {
        case .settling:
            // The eye needs a moment to appear in the menu bar.
            if elapsed >= 0.8 {
                // 2. Open the control panel.
                app.showPanel()
                enter(.panelBefore)
            }

        case .panelBefore:
            if elapsed >= 1.2 {
                savePicture(of: app.panelView, as: "panel-before.png")
                app.closePanel()
                enter(.beforeCalibration)
            }

        case .beforeCalibration:
            if elapsed >= 0.6 {
                // 3. The same call the "Calibrate…" button makes.
                app.startCalibration(detail: .standard)
                enter(.calibrationIntro)
            }

        case .calibrationIntro:
            guard let calibration = app.activeCalibration else {
                if elapsed > 3 {
                    problems.append("The calibration did not start.")
                    openPanelAfter()
                }
                return
            }
            // Stay on the first page until face analysis has warmed up: the
            // very first frame takes far longer than the rest (the vision
            // models are loaded), and the rate limit, which goes by how long
            // analysis takes, then holds analysis back for a while. A person
            // spends that time reading the page.
            let warmedUp = app.analysedFrames >= 8 && app.analysisMilliseconds <= 200
            if elapsed >= 1.5, warmedUp || elapsed >= 45 {
                savePicture(of: calibrationView(calibration, screen: 0), as: "calibration-intro.png")
                calibration.simulateKey(49)  // Space: begin
                enter(.calibrating)
            }

        case .calibrating:
            guard let calibration = app.activeCalibration else {
                problems.append("The calibration ended before its result page.")
                openPanelAfter()
                return
            }
            let status = calibration.status
            switch status.stage {
            case .collecting:
                takeDotPicture(calibration, status)
            case .result:
                enter(.calibrationResult)
            case .failed:
                calibrationFailure = status.failure ?? "unknown"
                savePicture(of: calibrationView(calibration, screen: 0), as: "calibration-result.png")
                calibration.simulateKey(53)  // Esc: close
                openPanelAfter()
            case .intro, .settling:
                break
            }

        case .calibrationResult:
            guard let calibration = app.activeCalibration else {
                problems.append("The calibration closed before its result was accepted.")
                openPanelAfter()
                return
            }
            if elapsed >= 0.5 {
                savePicture(of: calibrationView(calibration, screen: 0), as: "calibration-result.png")
                calibrationQuality = calibration.status.quality
                calibration.simulateKey(36)  // Return: accept
                enter(.afterCalibration)
            }

        case .afterCalibration:
            if elapsed >= 1.0 {
                if app.currentProfile == nil {
                    problems.append("The calibration was accepted but is not in use.")
                    openPanelAfter()
                } else if !app.isCameraRunning {
                    problems.append("After calibration the footage is not being watched: \(app.statusLine)")
                    openPanelAfter()
                } else {
                    calibrationCompleted = true
                    // 4. Play the steps.
                    startSteps()
                    enter(.playing)
                }
            }

        case .playing:
            livePreviewDuringSecondStep(now)
            if stepsJudged >= steps.count {
                app.closePreview()
                openPanelAfter()
            }

        case .panelAfter:
            if elapsed >= 1.2 {
                savePicture(of: app.panelView, as: "panel-after.png")
                app.closePanel()
                // On a small screen the middle of the panel scrolls, so the
                // picture above cannot show all of it. One more, of the whole
                // panel at its full height, in a window of its own.
                wholePanel = app.wholePanelView()
                enter(.wholePanel)
            }

        case .wholePanel:
            if elapsed >= 1.0 {
                if let view = wholePanel {
                    savePicture(of: view, as: "panel-whole.png")
                }
                wholePanel = nil
                app.closeWholePanel()
                // 6. The eye features build on a calibration in use and on
                //    steps that were played; without those there is nothing
                //    for them to start from.
                if calibrationCompleted, !steps.isEmpty, stepsJudged >= steps.count {
                    eyes = EyesJourney(test: self, app: app, replay: replay)
                    enter(.eyes)
                } else {
                    enter(.closing)
                }
            }

        case .eyes:
            guard let eyes = eyes else {
                enter(.closing)
                return
            }
            eyes.tick(now)
            if eyes.isFinished { enter(.closing) }

        case .closing:
            if elapsed >= 0.3 {
                finish(timedOut: false)
            }
        }
    }

    /// 5. Open the control panel again; it now shows the calibration and the
    /// jump totals.
    private func openPanelAfter() {
        app.showPanel()
        enter(.panelAfter)
    }

    // MARK: Calibration pictures

    private func calibrationView(_ calibration: CalibrationController, screen index: Int) -> NSView? {
        let ids = Scenario.screenIDs(in: app.currentLayout)
        guard index < ids.count else { return nil }
        return calibration.view(onScreen: ids[index])
    }

    /// One picture of a dot on each half, taken while the dot is being measured.
    private func takeDotPicture(_ calibration: CalibrationController, _ status: CalibrationController.Status) {
        guard status.fraction >= 0.4, let id = status.dotScreenID else { return }
        let ids = Scenario.screenIDs(in: app.currentLayout)
        guard ids.count >= 2 else { return }
        if id == ids[0], !tookLeftDot {
            tookLeftDot = true
            savePicture(of: calibration.view(onScreen: id), as: "calibration-dot-left.png")
        } else if id == ids[1], !tookRightDot {
            tookRightDot = true
            savePicture(of: calibration.view(onScreen: id), as: "calibration-dot-right.png")
        }
    }

    func savePicture(of view: NSView?, as name: String) {
        guard let view = view, let data = ViewSnapshot.png(of: view) else {
            problems.append("The picture \(name) could not be taken.")
            return
        }
        do {
            try data.write(to: output.appendingPathComponent(name))
            pictures.append(name)
        } catch {
            problems.append("The picture \(name) could not be written: \(error.localizedDescription)")
        }
    }

    // MARK: Steps

    private func startSteps() {
        var frames: [ReplayFrame] = []
        steps = []
        for (index, step) in scenario.steps.enumerated() {
            let urls = Scenario.frameURLs(of: step.stretch, in: replay.folder)
            steps.append(StepRecord(frameCount: urls.count))
            for url in urls {
                frames.append(ReplayFrame(url: url, tag: index))
            }
        }
        replay.onFrameShown = { [weak self] frame in self?.frameShown(frame) }
        replay.onFrameHandled = { [weak self] frame in self?.frameHandled(frame) }
        // One playlist for all steps, so that one step follows the other
        // without a gap, as in continuous footage.
        replay.play(frames, loop: false)
    }

    private func frameShown(_ frame: ReplayFrame) {
        guard frame.tag >= 0, frame.tag < steps.count else { return }
        if steps[frame.tag].startedAt == nil {
            steps[frame.tag].startedAt = AppInfo.now
        }
    }

    private func frameHandled(_ frame: ReplayFrame) {
        let index = frame.tag
        guard index >= 0, index < steps.count else { return }
        steps[index].framesHandled += 1
        guard steps[index].framesHandled == steps[index].frameCount else { return }
        // The step's last frame has been dealt with. Give the system a moment
        // to report where the cursor is (the self-test waits the same way),
        // then judge. The next step's frames are already on their way; no
        // jump can come of them this quickly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            self?.judge(index)
        }
    }

    /// Called by the coordinator each time the engine moves the cursor.
    func noteJump(toScreenID screenID: String, sentTo point: ScreenPoint) {
        if stage == .eyes, let eyes = eyes {
            eyes.noteJump(toScreenID: screenID, sentTo: point)
            return
        }
        // The jump belongs to the frame whose reading has just been handled:
        // the oldest one still on its way through.
        guard let index = replay.tagInFlight, index >= 0, index < steps.count else {
            problems.append("The cursor jumped to \(screenID) outside the scripted steps.")
            return
        }
        let now = AppInfo.now
        let layout = app.currentLayout
        steps[index].jumps.append(JumpRecord(
            seconds: now - (steps[index].startedAt ?? now),
            screen: Scenario.screenNumber(of: screenID, in: layout),
            screenID: screenID, sentTo: point, landedAt: nil
        ))
        let position = steps[index].jumps.count - 1
        // Where the system says the cursor is, once it has had a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, index < self.steps.count, position < self.steps[index].jumps.count
            else { return }
            self.steps[index].jumps[position].landedAt = CursorController.location()
        }
    }

    /// Called by the coordinator after every step of the assistant, with
    /// what the step asked for and what was done about it. Only the second
    /// part of the journey looks at it.
    func noteStep(_ output: AssistOutput, done: AssistActions.Done) {
        if stage == .eyes { eyes?.noteStep(output, done: done) }
    }

    private func judge(_ index: Int) {
        guard !finished, index < steps.count, steps[index].passed == nil else { return }
        let layout = app.currentLayout
        let cursor = CursorController.location()
        let end = Scenario.screenNumber(of: layout.screen(containing: cursor)?.id, in: layout)
        steps[index].endScreen = end
        let jumps = steps[index].jumps.map { $0.screen ?? 0 }
        let passed = Scenario.passes(scenario.steps[index].expect, jumps: jumps, endScreen: end)
        steps[index].passed = passed
        stepsJudged += 1
        print(line(for: index))
    }

    private func line(for index: Int) -> String {
        let step = scenario.steps[index]
        let record = steps[index]
        return Scenario.line(
            name: step.name, expect: step.expect,
            jumps: record.jumps.map { Scenario.Jump(seconds: $0.seconds, screen: $0.screen ?? 0) },
            endScreen: record.endScreen, passed: record.passed ?? false
        )
    }

    /// During the second step: open Live Preview, take its picture, close it.
    private func livePreviewDuringSecondStep(_ now: TimeInterval) {
        guard !previewDone, steps.count > 1, let began = steps[1].startedAt else { return }
        if let opened = previewOpenedAt {
            if now - opened >= 1.0 {
                savePicture(of: app.previewView, as: "live-preview.png")
                app.closePreview()
                previewDone = true
            }
        } else if now - began >= 0.6 {
            app.showPreview()
            previewOpenedAt = now
        }
    }

    // MARK: Report

    private func finish(timedOut: Bool) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        replay.onFrameShown = nil
        replay.onFrameHandled = nil
        replay.calibrationStandIn = nil

        if timedOut {
            problems.append("The run did not finish within \(Int(AutoTest.timeout)) seconds.")
        }
        if calibrationCompleted, !previewDone {
            problems.append("The picture live-preview.png was not taken.")
        }
        if !replay.unreadableFrames.isEmpty {
            problems.append("\(replay.unreadableFrames.count) frames could not be read from the clips folder.")
        }

        // A judged step that was never played, or never finished, has not passed.
        var allPassed = !scenario.steps.isEmpty
        for (index, step) in scenario.steps.enumerated() where step.expect.isJudged {
            let passed = index < steps.count ? (steps[index].passed ?? false) : false
            if !passed { allPassed = false }
        }
        // The second part is judged as well. It is only reached when the
        // first went through, so a run that never got there has failed already.
        if let eyes = eyes, !eyes.passed { allPassed = false }
        let code: Int32 = timedOut ? 2 : (allPassed ? 0 : 1)
        let verdict = timedOut ? "TIMEOUT" : (allPassed ? "PASS" : "FAIL")

        writeReport(verdict: verdict, code: code)
        let summary = summaryText(verdict: verdict)
        try? Data(summary.utf8).write(to: output.appendingPathComponent("summary.txt"))
        print(summary)
        TestMode.removeTemporaryState()
        exit(code)
    }

    /// A number for the report: three decimals, and JSON's null for anything
    /// that is not a number (JSON cannot hold infinity).
    func rounded(_ value: Double) -> Any {
        if value.isFinite { return (value * 1000).rounded() / 1000 }
        return NSNull()
    }

    func pair(_ point: ScreenPoint?) -> Any {
        guard let point = point else { return NSNull() }
        return [rounded(point.x), rounded(point.y)]
    }

    private func calibrationReport() -> [String: Any] {
        var report: [String: Any] = ["completed": calibrationCompleted]
        if let quality = calibrationQuality {
            report["grade"] = quality.grade.rawValue
            report["accuracy"] = rounded(quality.accuracy)
            report["featureSet"] = quality.featureSet
            var perScreen: [String: Any] = [:]
            for (id, share) in quality.perScreen { perScreen[id] = rounded(share) }
            report["perScreen"] = perScreen
        }
        if let failure = calibrationFailure {
            report["failure"] = failure
        }
        return report
    }

    private func stepReports() -> [[String: Any]] {
        var list: [[String: Any]] = []
        for (index, step) in scenario.steps.enumerated() {
            var entry: [String: Any] = [:]
            entry["index"] = index + 1
            entry["name"] = step.name
            entry["expect"] = step.expect.text
            entry["judged"] = step.expect.isJudged
            if index < steps.count {
                let record = steps[index]
                entry["played"] = record.startedAt != nil
                entry["frames"] = record.frameCount
                var jumps: [[String: Any]] = []
                for jump in record.jumps {
                    var item: [String: Any] = [:]
                    item["seconds"] = rounded(jump.seconds)
                    item["screen"] = jump.screen ?? 0
                    item["screenID"] = jump.screenID
                    item["sentTo"] = pair(jump.sentTo)
                    item["landedAt"] = pair(jump.landedAt)
                    jumps.append(item)
                }
                entry["jumps"] = jumps
                entry["endScreen"] = record.endScreen ?? 0
                entry["pass"] = record.passed ?? false
                if let first = record.jumps.first {
                    entry["firstJumpDelay"] = rounded(first.seconds)
                } else {
                    entry["firstJumpDelay"] = NSNull()
                }
            } else {
                entry["played"] = false
                entry["frames"] = 0
                entry["jumps"] = [Any]()
                entry["endScreen"] = 0
                entry["pass"] = false
                entry["firstJumpDelay"] = NSNull()
            }
            list.append(entry)
        }
        return list
    }

    private func writeReport(verdict: String, code: Int32) {
        let stats = app.jumpStats
        var displays: [[String: Any]] = []
        for screen in app.currentLayout.screens {
            var entry: [String: Any] = [:]
            entry["id"] = screen.id
            entry["name"] = screen.name
            entry["frame"] = [screen.frame.x, screen.frame.y, screen.frame.width, screen.frame.height]
            displays.append(entry)
        }
        var totals: [String: Any] = [:]
        totals["jumps"] = stats.jumps
        totals["undone"] = stats.undone
        totals["confirmed"] = stats.confirmed
        totals["manualCrossings"] = stats.manualCrossings

        var report: [String: Any] = [:]
        report["appVersion"] = AppInfo.version.description
        report["system"] = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
        report["result"] = verdict
        report["exitCode"] = Int(code)
        report["durationSeconds"] = rounded(AppInfo.now - startedAt)
        report["displays"] = displays
        report["calibration"] = calibrationReport()
        report["steps"] = stepReports()
        report["eyes"] = eyes?.report() ?? ["ran": false]
        report["totals"] = totals
        report["analysisMillisecondsPerFrame"] = rounded(app.analysisMilliseconds)
        report["pictures"] = pictures
        report["problems"] = problems

        let file = output.appendingPathComponent("report.json")
        guard JSONSerialization.isValidJSONObject(report),
              let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        else {
            let fallback = "{\"result\": \"\(verdict)\", \"exitCode\": \(code), "
                + "\"problems\": [\"the report could not be put into JSON\"]}\n"
            try? Data(fallback.utf8).write(to: file)
            return
        }
        try? data.write(to: file)
    }

    /// One screen of plain text: the verdict, the calibration, one line per step.
    private func summaryText(verdict: String) -> String {
        var lines: [String] = []
        lines.append("LookLeap end-to-end run: \(verdict)")
        lines.append("LookLeap \(AppInfo.version) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        if let quality = calibrationQuality {
            lines.append(PanelText.calibration(quality) + " (features: \(quality.featureSet))"
                + (calibrationCompleted ? "" : ", not put to use"))
        } else if let failure = calibrationFailure {
            let firstLine = failure.split(separator: "\n").first.map(String.init) ?? failure
            lines.append("Calibration failed: \(firstLine)")
        } else {
            lines.append("Calibration: not completed")
        }
        for index in scenario.steps.indices {
            if index < steps.count, steps[index].passed != nil {
                lines.append(line(for: index))
            } else {
                let step = scenario.steps[index]
                lines.append("SCENARIO \(step.name): expect=\(step.expect.text) not played"
                    + (step.expect.isJudged ? " FAIL" : ""))
            }
        }
        // The second part, under a heading of its own.
        lines.append("")
        lines.append("Eyes")
        if let eyes = eyes {
            lines.append(contentsOf: eyes.summaryLines())
        } else {
            lines.append("Not run: the first part did not get as far as its last step.")
        }
        lines.append("")
        let stats = app.jumpStats
        lines.append("Totals: " + PanelText.stats(jumps: stats.jumps, undone: stats.undone))
        lines.append(String(format: "One analysis took %.0f ms; the run took %.0f s", app.analysisMilliseconds, AppInfo.now - startedAt))
        lines.append("Pictures: " + (pictures.isEmpty ? "none" : pictures.joined(separator: ", ")))
        for problem in problems {
            lines.append("Problem: \(problem)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
