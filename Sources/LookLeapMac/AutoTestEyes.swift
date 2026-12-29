import AppKit
import Foundation
import LookLeapCore

/// The second part of the scripted journey (`--autotest`): the eye features.
///
/// It starts where the first part ends, with a five-dot calibration in use
/// and the cursor on the right half. In order: switch on "Where I look",
/// "Bring the cursor to where I look when I touch the mouse" and "Scroll with
/// a double blink" through the calls the panel's controls make; take a
/// picture of the cards that changed, with the amber "needs a finer
/// calibration" line, and one of the whole panel; run the nine-dot
/// calibration from the footage; replay the scenario's first two steps and
/// note where the cursor landed; play the blink clip and note whether scroll
/// mode started, what was scrolled and whether the indicator showed.
///
/// Two things about the footage, both said again in the summary:
///
/// - The blink clip shows another person, looking straight at the camera,
///   which is between the two head poses the scenario calibrates with. Scroll
///   mode only starts when the user looks at the display the cursor is on.
///   So for the dots in the left third of the right half the calibration is
///   shown the blink clip's open-eyed frames: looking at the left part of
///   that half is then what that face looks like.
/// - Each picture of the blink clip is shown several times (`BlinkFootage`
///   says why).
final class EyesJourney {
    /// The blink part is judged only on a machine that analyses a frame
    /// faster than this many milliseconds. A slower one cannot look at the
    /// eyes often enough to time a blink.
    static let fastEnoughMilliseconds = 30.0
    /// Labels of the frames this part plays, apart from those of the first part.
    static let stepTagBase = 1000
    static let blinkTagBase = 2000
    static let shortcutTagBase = 3000
    /// How many of the scenario's steps are replayed.
    static let replayedSteps = 2
    /// Dots further left than this share of the blink clip's display are
    /// shown the blink clip's face during calibration.
    static let standInBelow = 0.4

    private enum Stage {
        case switching
        case cards
        case wholePanel
        case beforeCalibration
        case calibrationIntro
        case calibrating
        case calibrationResult
        case afterCalibration
        case steps
        case shortcut
        case blinkClip
        case afterBlink
        case finished
    }

    private struct Landing {
        var seconds: Double
        var screen: Int?
        var screenID: String
        var sentTo: ScreenPoint
        var landedAt: ScreenPoint?
    }

    private struct StepRecord {
        var name: String
        var expect: Scenario.Expectation
        var frameCount: Int
        var framesHandled = 0
        var startedAt: TimeInterval?
        var landings: [Landing] = []
        var endScreen: Int?
        var passed: Bool?
    }

    private unowned let test: AutoTest
    private unowned let app: AppCoordinator
    private let replay: ReplaySource
    private let scenario: Scenario
    private let blink: BlinkFootage?
    private let blinkProblem: String?

    private var stage = Stage.switching
    private var stageSince = AppInfo.now
    private var view: NSView?

    // Switches and panel
    private var switchesOn = false
    private var askedForFinerCalibration = false

    // Calibration
    private var dotCount = 0
    private var dotsWalked = 0
    private var tookDotPicture = false
    /// The dots (by number) that were shown the blink clip's face.
    private var standInDots = Set<Int>()
    private var quality: CalibrationQuality?
    private var calibrationFailure: String?
    private var preciseInUse = false

    // Steps
    private var steps: [StepRecord] = []
    private var stepsJudged = 0

    // Scroll shortcut
    private var shortcutPressedAt: TimeInterval?
    private var shortcutStarted = false
    private var shortcutPressedAgain = false
    private var shortcutEnded = false
    private var shortcutFinished = false

    // Blink clip
    private var blinkFrames = 0
    private var blinkHandled = 0
    private var blinkPlayed = false
    private var scrollStartedAtFrame: Int?
    private var scrollSteps = 0
    private var scrollEvents = 0
    private var linesAsked = 0
    private var linesPosted = 0
    private var indicatorShown = false
    private var tookIndicatorPicture = false
    private var blinkAnalysisMilliseconds = 0.0

    init(test: AutoTest, app: AppCoordinator, replay: ReplaySource) {
        self.test = test
        self.app = app
        self.replay = replay
        self.scenario = replay.scenario
        var footage: BlinkFootage?
        var problem: String?
        if let folder = TestMode.options.resolvedBlinkFolder {
            do {
                footage = try BlinkFootage.load(from: URL(fileURLWithPath: folder))
            } catch let error as BlinkFootage.LoadError {
                problem = error.description
            } catch {
                problem = "the blink footage in \(folder) could not be read"
            }
        } else {
            problem = "no folder with blink footage is known"
        }
        blink = footage
        blinkProblem = problem
    }

    var isFinished: Bool { stage == .finished }

    private func enter(_ next: Stage) {
        stage = next
        stageSince = AppInfo.now
    }

    private func stop() {
        replay.calibrationStandIn = nil
        enter(.finished)
    }

    // MARK: The journey

    func tick(_ now: TimeInterval) {
        let elapsed = now - stageSince
        switch stage {
        case .switching:
            // 1. The calls the panel's controls make.
            app.setLanding(.gaze)
            app.setWarpOnTouch(true)
            app.setBlinkScroll(true)
            app.setFollowInside(true)
            let settings = app.settings
            switchesOn = settings.jumpTarget == .gaze && settings.warpOnTouch && settings.blinkScroll
                && settings.followInside && app.eyesHeldBack
            askedForFinerCalibration = PanelText.asksForFinerCalibration(
                settings: settings, profile: app.currentProfile
            )
            // 2. The cards that changed, as the panel draws them now.
            view = app.eyesCardsView()
            enter(.cards)

        case .cards:
            if elapsed >= 1.0 {
                test.savePicture(of: view, as: "panel-eyes.png")
                view = app.wholePanelView()
                enter(.wholePanel)
            }

        case .wholePanel:
            if elapsed >= 1.0 {
                test.savePicture(of: view, as: "panel-eyes-whole.png")
                view = nil
                app.closeWholePanel()
                enter(.beforeCalibration)
            }

        case .beforeCalibration:
            if elapsed >= 0.4 {
                // 3. The call the amber line's "Calibrate…" button makes. With
                //    the switches on it asks for nine dots per display.
                replay.calibrationStandIn = { [weak self] in self?.standInFootage() }
                app.startCalibration()
                enter(.calibrationIntro)
            }

        case .calibrationIntro:
            guard let calibration = app.activeCalibration else {
                if elapsed > 3 {
                    test.note(problem: "Eyes: the nine-dot calibration did not start.")
                    stop()
                }
                return
            }
            if elapsed >= 1.5 {
                dotCount = calibration.dotCount
                calibration.simulateKey(49)  // Space: begin
                enter(.calibrating)
            }

        case .calibrating:
            guard let calibration = app.activeCalibration else {
                test.note(problem: "Eyes: the nine-dot calibration ended before its result page.")
                stop()
                return
            }
            let status = calibration.status
            switch status.stage {
            case .collecting:
                if let index = status.dotIndex { dotsWalked = max(dotsWalked, index + 1) }
                takeDotPicture(calibration, status)
            case .result:
                enter(.calibrationResult)
            case .failed:
                calibrationFailure = status.failure ?? "unknown"
                calibration.simulateKey(53)  // Esc: close
                stop()
            case .intro, .settling:
                break
            }

        case .calibrationResult:
            guard let calibration = app.activeCalibration else {
                test.note(problem: "Eyes: the nine-dot calibration closed before its result was accepted.")
                stop()
                return
            }
            if elapsed >= 0.5 {
                quality = calibration.status.quality
                calibration.simulateKey(36)  // Return: accept
                enter(.afterCalibration)
            }

        case .afterCalibration:
            if elapsed >= 1.0 {
                replay.calibrationStandIn = nil
                preciseInUse = app.currentProfile?.isPrecise ?? false
                if !preciseInUse {
                    test.note(problem: "Eyes: after the nine-dot calibration the profile in use is not a nine-dot one.")
                    stop()
                } else if !app.isCameraRunning {
                    test.note(problem: "Eyes: after the nine-dot calibration the footage is not being watched: \(app.statusLine)")
                    stop()
                } else {
                    // 4. The scenario's first steps again, now landing where
                    //    the look falls.
                    startSteps()
                    enter(.steps)
                }
            }

        case .steps:
            if stepsJudged >= steps.count {
                // 5. The scroll shortcut, looking on at the same display.
                startShortcut()
                enter(.shortcut)
            }

        case .shortcut:
            if elapsed >= 0.8, shortcutPressedAt == nil {
                shortcutPressedAt = now
                app.toggleScroll()
            } else if let pressed = shortcutPressedAt, now - pressed >= 2.0, !shortcutPressedAgain {
                shortcutPressedAgain = true
                app.toggleScroll()
            } else if let pressed = shortcutPressedAt, now - pressed >= 3.0 {
                shortcutFinished = true
                // 6. The blink clip.
                if startBlinkClip() {
                    enter(.blinkClip)
                } else {
                    stop()
                }
            }

        case .blinkClip:
            if blinkHandled >= blinkFrames {
                blinkPlayed = true
                blinkAnalysisMilliseconds = app.analysisMilliseconds
                enter(.afterBlink)
            }

        case .afterBlink:
            if elapsed >= 0.4 {
                stop()
            }

        case .finished:
            break
        }
    }

    // MARK: Calibration

    /// The screen number (1 = leftmost) the cursor is on when the blink clip
    /// plays: the one the last replayed step sends it to.
    private var blinkScreenNumber: Int? {
        let index = EyesJourney.replayedSteps - 1
        guard index >= 0, index < scenario.steps.count,
              case .screen(let number) = scenario.steps[index].expect
        else { return nil }
        return number
    }

    /// Other footage for the dot on display, or nil for its screen's own:
    /// the dots in the left third of the blink clip's display are shown the
    /// blink clip's face with open eyes.
    private func standInFootage() -> [URL]? {
        guard let blink = blink, let clip = blink.clips["plain"], let stretch = clip.open.first,
              let calibration = app.activeCalibration, let index = calibration.status.dotIndex,
              let dot = calibration.currentDot, dot.u < EyesJourney.standInBelow,
              let number = blinkScreenNumber,
              Scenario.screenNumber(of: dot.screenID, in: app.currentLayout) == number
        else { return nil }
        standInDots.insert(index)
        return stretch.map { blink.frameURL(clip: clip.name, number: $0) }
    }

    /// One picture of a dot that only the nine-dot calibration has: the
    /// sixth or a later dot of its display.
    private func takeDotPicture(_ calibration: CalibrationController, _ status: CalibrationController.Status) {
        guard let index = status.dotIndex, let id = status.dotScreenID else { return }
        let screens = max(app.currentLayout.screens.count, 1)
        let perScreen = max(dotCount / screens, 1)
        guard !tookDotPicture, status.fraction >= 0.4, index % perScreen >= 5 else { return }
        tookDotPicture = true
        test.savePicture(of: calibration.view(onScreen: id), as: "calibration-nine.png")
    }

    // MARK: Steps

    private func startSteps() {
        var frames: [ReplayFrame] = []
        steps = []
        for (index, step) in scenario.steps.prefix(EyesJourney.replayedSteps).enumerated() {
            let urls = Scenario.frameURLs(of: step.stretch, in: replay.folder)
            steps.append(StepRecord(name: step.name, expect: step.expect, frameCount: urls.count))
            for url in urls {
                frames.append(ReplayFrame(url: url, tag: EyesJourney.stepTagBase + index))
            }
        }
        replay.onFrameShown = { [weak self] frame in self?.frameShown(frame) }
        replay.onFrameHandled = { [weak self] frame in self?.frameHandled(frame) }
        replay.play(frames, loop: false)
    }

    /// The last frame of the last replayed step over and over: the user goes
    /// on looking at the display the cursor is on. One frame and not a few:
    /// going round a few makes the eyes open and shut in a rhythm, which a
    /// fast enough machine takes for a double blink.
    private func startShortcut() {
        guard let step = scenario.steps.prefix(EyesJourney.replayedSteps).last else { return }
        let still = Scenario.frameURLs(of: step.stretch, in: replay.folder).suffix(1)
        let frames = still.map { ReplayFrame(url: $0, tag: EyesJourney.shortcutTagBase) }
        replay.onFrameShown = nil
        replay.onFrameHandled = nil
        replay.play(frames, loop: true)
    }

    private func stepIndex(of frame: ReplayFrame) -> Int? {
        let index = frame.tag - EyesJourney.stepTagBase
        return index >= 0 && index < steps.count ? index : nil
    }

    private func frameShown(_ frame: ReplayFrame) {
        guard let index = stepIndex(of: frame) else { return }
        if steps[index].startedAt == nil { steps[index].startedAt = AppInfo.now }
    }

    private func frameHandled(_ frame: ReplayFrame) {
        if frame.tag >= EyesJourney.blinkTagBase {
            blinkHandled += 1
            return
        }
        guard let index = stepIndex(of: frame) else { return }
        steps[index].framesHandled += 1
        guard steps[index].framesHandled == steps[index].frameCount else { return }
        // As in the first part: a moment for the system to report where the
        // cursor is, then the verdict.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            self?.judge(index)
        }
    }

    /// Called by the journey each time the engine moves the cursor to
    /// another display during this part.
    func noteJump(toScreenID screenID: String, sentTo point: ScreenPoint) {
        guard let tag = replay.tagInFlight, tag >= EyesJourney.stepTagBase,
              tag - EyesJourney.stepTagBase < steps.count
        else {
            test.note(problem: "Eyes: the cursor jumped to \(screenID) outside the replayed steps.")
            return
        }
        let index = tag - EyesJourney.stepTagBase
        let now = AppInfo.now
        let layout = app.currentLayout
        steps[index].landings.append(Landing(
            seconds: now - (steps[index].startedAt ?? now),
            screen: Scenario.screenNumber(of: screenID, in: layout),
            screenID: screenID, sentTo: point, landedAt: nil
        ))
        let position = steps[index].landings.count - 1
        // Where the system says the cursor is, once it has had a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, index < self.steps.count, position < self.steps[index].landings.count
            else { return }
            self.steps[index].landings[position].landedAt = CursorController.location()
        }
    }

    private func judge(_ index: Int) {
        guard index < steps.count, steps[index].passed == nil else { return }
        let layout = app.currentLayout
        let cursor = CursorController.location()
        let end = Scenario.screenNumber(of: layout.screen(containing: cursor)?.id, in: layout)
        steps[index].endScreen = end
        let jumps = steps[index].landings.map { $0.screen ?? 0 }
        steps[index].passed = Scenario.passes(steps[index].expect, jumps: jumps, endScreen: end)
        stepsJudged += 1
        print(line(for: index))
    }

    /// Where on its display a landing fell: "62% across, 40% down".
    private func place(of landing: Landing) -> String {
        guard let screen = app.currentLayout.screen(withID: landing.screenID) else { return "unknown" }
        let share = screen.frame.normalised(landing.landedAt ?? landing.sentTo)
        return "\(Int((share.u * 100).rounded()))% across, \(Int((share.v * 100).rounded()))% down"
    }

    private func line(for index: Int) -> String {
        let record = steps[index]
        var text = Scenario.line(
            name: record.name, expect: record.expect,
            jumps: record.landings.map { Scenario.Jump(seconds: $0.seconds, screen: $0.screen ?? 0) },
            endScreen: record.endScreen, passed: record.passed ?? false
        )
        // The same line as in the first part, under this part's own name.
        text = "EYES " + String(text.dropFirst("SCENARIO ".count))
        if let last = record.landings.last {
            text += " landed " + place(of: last)
        }
        return text
    }

    // MARK: Blink clip

    /// Queues the blink clip. False when the footage cannot be played.
    private func startBlinkClip() -> Bool {
        guard let blink = blink, let clip = blink.clips["plain"] else {
            test.note(problem: "Eyes: the blink clip cannot be played: \(blinkProblem ?? "no clip named plain").")
            return false
        }
        var frames: [ReplayFrame] = []
        for number in clip.frames {
            let url = blink.frameURL(clip: clip.name, number: number)
            for _ in 0..<BlinkFootage.deliberateHold {
                frames.append(ReplayFrame(url: url, tag: EyesJourney.blinkTagBase + number))
            }
        }
        blinkFrames = frames.count
        blinkHandled = 0
        replay.onFrameShown = nil
        replay.onFrameHandled = { [weak self] frame in self?.frameHandled(frame) }
        replay.play(frames, loop: false, framesPerSecond: blink.framesPerSecond)
        return true
    }

    /// Called by the journey after every step of the assistant during this
    /// part, with what the step asked for and what was done about it.
    func noteStep(_ output: AssistOutput, done: AssistActions.Done) {
        if stage == .shortcut {
            if output.scrolling {
                shortcutStarted = true
            } else if shortcutStarted, shortcutPressedAgain {
                shortcutEnded = true
            }
            return
        }
        guard stage == .blinkClip || stage == .afterBlink else { return }
        if output.scrolling {
            scrollSteps += 1
            if scrollStartedAtFrame == nil, let tag = replay.tagInFlight, tag >= EyesJourney.blinkTagBase {
                scrollStartedAtFrame = tag - EyesJourney.blinkTagBase
            }
        }
        if done.linesAsked != 0 { linesAsked += abs(done.linesAsked) }
        if done.linesPosted != 0 {
            linesPosted += abs(done.linesPosted)
            scrollEvents += 1
        }
        if let pill = app.scrollIndicatorView {
            indicatorShown = true
            if !tookIndicatorPicture {
                tookIndicatorPicture = true
                test.savePicture(of: pill, as: "scroll-indicator.png")
            }
        }
    }

    // MARK: Verdict and report

    /// True when the blink part can be judged on this machine.
    private var blinkIsJudged: Bool {
        blinkPlayed && blinkAnalysisMilliseconds > 0
            && blinkAnalysisMilliseconds < EyesJourney.fastEnoughMilliseconds
    }

    private var stepsPassed: Bool {
        steps.count == min(EyesJourney.replayedSteps, scenario.steps.count)
            && steps.allSatisfy { !$0.expect.isJudged || $0.passed == true }
    }

    /// Everything of this part that is judged went as it should.
    var passed: Bool {
        guard isFinished, switchesOn, askedForFinerCalibration else { return false }
        let screens = app.currentLayout.screens.count
        guard dotCount == CalibrationProfile.preciseDotsPerScreen * screens, dotsWalked == dotCount,
              preciseInUse, stepsPassed, shortcutStarted, shortcutEnded, blinkPlayed
        else { return false }
        if blinkIsJudged { return scrollStartedAtFrame != nil && indicatorShown }
        return true
    }

    private func blinkLine() -> String {
        guard blinkPlayed else { return "Blink clip: not played" }
        let how = BlinkFootage.deliberateHold > 1
            ? "each picture shown \(BlinkFootage.deliberateHold) times"
            : "at its own speed"
        var text = "Blink clip (plain, \(how)): "
        if let frame = scrollStartedAtFrame {
            text += "scroll mode started at frame \(frame); \(scrollEvents) scroll events posted for "
                + "\(linesPosted) lines (\(linesAsked) lines asked for); "
                + (indicatorShown ? "the indicator showed" : "the indicator did not show")
        } else {
            text += "scroll mode did not start"
        }
        return text
    }

    private func blinkVerdictLine() -> String {
        guard blinkPlayed else { return "Blink part: FAIL (the clip was not played)" }
        if blinkIsJudged {
            let ok = scrollStartedAtFrame != nil && indicatorShown
            return "Blink part: judged, " + (ok ? "PASS" : "FAIL")
        }
        return String(
            format: "Blink part: not judged. One analysis takes %.0f ms on this machine, too slow to "
                + "time a blink (under %.0f ms is needed).",
            blinkAnalysisMilliseconds, EyesJourney.fastEnoughMilliseconds
        )
    }

    /// The lines under the heading "Eyes" in summary.txt.
    func summaryLines() -> [String] {
        var lines: [String] = ["Eyes: " + (passed ? "PASS" : "FAIL")]
        lines.append("Switched on: \(PanelText.title(of: .gaze)); \(PanelText.warpOnTouchTitle); "
            + "\(PanelText.blinkScrollTitle)" + (switchesOn ? "" : "  (NOT all on)"))
        lines.append("With five dots the panel said: "
            + (askedForFinerCalibration ? PanelText.needsFinerCalibration : "nothing (the amber line was missing)"))
        if let quality = quality {
            lines.append("Nine-dot calibration: \(dotsWalked) of \(dotCount) dots, "
                + PanelText.calibration(quality) + " (features: \(quality.featureSet))"
                + (preciseInUse ? "" : ", not in use as a nine-dot one"))
        } else if let failure = calibrationFailure {
            let firstLine = failure.split(separator: "\n").first.map(String.init) ?? failure
            lines.append("Nine-dot calibration failed after \(dotsWalked) of \(dotCount) dots: \(firstLine)")
        } else {
            lines.append("Nine-dot calibration: not completed (\(dotsWalked) of \(dotCount) dots)")
        }
        if !standInDots.isEmpty {
            lines.append("For \(standInDots.count) dots in the left third of the blink clip's half the calibration "
                + "was shown the blink clip's face, so that this face counts as looking at that half.")
        }
        for index in steps.indices {
            if steps[index].passed != nil {
                lines.append(line(for: index))
            } else {
                lines.append("EYES \(steps[index].name): expect=\(steps[index].expect.text) not finished"
                    + (steps[index].expect.isJudged ? " FAIL" : ""))
            }
        }
        if steps.isEmpty { lines.append("EYES steps: not played") }
        lines.append("Scroll shortcut: "
            + (shortcutStarted ? "started scroll mode" : "did not start scroll mode") + ", "
            + (shortcutEnded ? "and ended it again" : "did not end it")
            + (shortcutFinished ? "" : " (not finished)"))
        lines.append(blinkLine())
        lines.append(blinkVerdictLine())
        return lines
    }

    /// The entry "eyes" of report.json.
    func report() -> [String: Any] {
        var report: [String: Any] = [:]
        report["pass"] = passed
        report["finished"] = isFinished
        report["switchesOn"] = switchesOn
        report["panelAskedForFinerCalibration"] = askedForFinerCalibration

        var calibration: [String: Any] = [:]
        calibration["dots"] = dotCount
        calibration["dotsWalked"] = dotsWalked
        calibration["dotsShownTheBlinkFace"] = standInDots.count
        calibration["nineDotProfileInUse"] = preciseInUse
        if let quality = quality {
            calibration["grade"] = quality.grade.rawValue
            calibration["accuracy"] = test.rounded(quality.accuracy)
            calibration["featureSet"] = quality.featureSet
        }
        if let failure = calibrationFailure { calibration["failure"] = failure }
        report["calibration"] = calibration

        var list: [[String: Any]] = []
        for (index, record) in steps.enumerated() {
            var entry: [String: Any] = [:]
            entry["index"] = index + 1
            entry["name"] = record.name
            entry["expect"] = record.expect.text
            entry["frames"] = record.frameCount
            entry["endScreen"] = record.endScreen ?? 0
            entry["pass"] = record.passed ?? false
            var landings: [[String: Any]] = []
            for landing in record.landings {
                var item: [String: Any] = [:]
                item["seconds"] = test.rounded(landing.seconds)
                item["screen"] = landing.screen ?? 0
                item["screenID"] = landing.screenID
                item["sentTo"] = test.pair(landing.sentTo)
                item["landedAt"] = test.pair(landing.landedAt)
                item["place"] = place(of: landing)
                landings.append(item)
            }
            entry["landings"] = landings
            list.append(entry)
        }
        report["steps"] = list

        report["scrollShortcut"] = ["started": shortcutStarted, "ended": shortcutEnded]

        var clip: [String: Any] = [:]
        clip["played"] = blinkPlayed
        clip["clip"] = "plain"
        clip["framesShown"] = blinkFrames
        clip["timesEachPictureIsShown"] = BlinkFootage.deliberateHold
        clip["scrollModeStarted"] = scrollStartedAtFrame != nil
        if let frame = scrollStartedAtFrame {
            clip["scrollModeStartedAtFrame"] = frame
        } else {
            clip["scrollModeStartedAtFrame"] = NSNull()
        }
        clip["stepsInScrollMode"] = scrollSteps
        clip["scrollEventsPosted"] = scrollEvents
        clip["linesPosted"] = linesPosted
        clip["linesAskedFor"] = linesAsked
        clip["windowControlAllowed"] = PermissionCenter.accessibilityGranted
        clip["indicatorShown"] = indicatorShown
        clip["analysisMilliseconds"] = test.rounded(blinkAnalysisMilliseconds)
        clip["judged"] = blinkIsJudged
        report["blink"] = clip
        return report
    }
}
