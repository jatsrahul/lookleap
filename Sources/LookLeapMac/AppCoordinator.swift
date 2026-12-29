import AppKit
import AVFoundation
import LookLeapCore

/// Connects the camera, the engine, the cursor and the control panel.
/// Everything here runs on the main thread; only frame analysis happens
/// elsewhere.
public final class AppCoordinator: NSObject {
    private let stateFile: StateFile
    private var stored: StoredState
    /// The engine with the "Assist" features around it. With every one of
    /// their switches off it answers exactly as the engine alone does.
    private var assistant: LookLeapAssistant
    private var layout: ScreenLayout

    private let camera = CameraManager()
    private let sessionMonitor = SessionMonitor()
    /// Moves the cursor, scrolls and shows the ring and the scroll indicator.
    private let actions = AssistActions()
    private let preview = LivePreviewWindow()
    private let hotKey = HotKey(.toggle)
    private let sendWindowHotKey = HotKey(.sendWindow)
    private let scrollHotKey = HotKey(.scroll)
    public let updater = Updater()
    private var menu: StatusMenuController?
    private var calibration: CalibrationController?
    private var housekeeping: Timer?
    private var screenObserver: NSObjectProtocol?
    /// Recorded footage in place of the camera (developer switch `--replay`).
    private var replay: ReplaySource?
    /// The scripted end-to-end run (developer switch `--autotest`).
    private var autotest: AutoTest?

    private var cameraStarting = false
    private var nextCameraAttempt: TimeInterval = 0
    private var cameraOff: CameraOffReason? = .switchedOff
    private var cameraError: String?
    private var lastFaceTime: TimeInterval = AppInfo.now
    private var lastOutput: AssistOutput?
    /// The time of the frame `lastOutput` belongs to.
    private var lastOutputTime: TimeInterval = -Double.infinity
    private var lastSample: FaceSample?
    private var lastPreviewUpdate: TimeInterval = 0
    private var frameTimes: [TimeInterval] = []
    public private(set) var jumpCount = 0
    public private(set) var hotKeyRegistered = false
    /// False while "send window" is switched on and its shortcut could not
    /// be had (another app owns it).
    public private(set) var sendWindowRegistered = false
    /// The same for the shortcut that starts and stops scrolling.
    public private(set) var scrollShortcutRegistered = false
    /// "Send window" acts on an output no older than this; an older one says
    /// nothing about where the user faces now.
    static let outputFreshness: TimeInterval = 1.5
    /// The engine has learned something that is not on disk yet.
    private var unsavedLearning = false
    private var lastStateWrite: TimeInterval = -Double.infinity
    /// What the engine learns is written to disk at most this often.
    static let learningSaveInterval: TimeInterval = 30

    public override init() {
        // An automated run brings its own, empty state file, so that it
        // starts from nothing and never touches the user's settings.
        stateFile = StateFile(url: TestMode.stateFileURL ?? AppInfo.stateFileURL)
        stored = stateFile.load()
        assistant = LookLeapAssistant(settings: stored.settings)
        layout = ScreenProvider.currentLayout()
        super.init()
    }

    public func start() {
        menu = StatusMenuController(app: self)
        if let folder = TestMode.options.replayFolder, let scenario = TestMode.scenario {
            let source = ReplaySource(folder: URL(fileURLWithPath: folder), scenario: scenario)
            // Recorded frames enter the same path as camera frames.
            source.deliver = { [weak self] frame, done in
                self?.camera.submit(replayFrame: frame, then: done)
            }
            source.calibrationScreen = { [weak self] in self?.replayCalibrationScreen() }
            if TestMode.options.autotestFolder == nil {
                // Tried by hand: the scenario's steps go round and round.
                source.play(source.framesOfAllSteps(), loop: true)
            }
            replay = source
        }
        camera.onReading = { [weak self] sample, time in self?.handle(sample: sample, time: time) }
        camera.onDevicesChanged = { [weak self] in
            self?.refreshProfile()
            self?.reconsider()
        }
        camera.onInterrupted = { [weak self] in
            self?.cameraError = "The camera stopped. Check that it is still connected."
            self?.reconsider()
        }
        sessionMonitor.onChange = { [weak self] in self?.reconsider() }
        sessionMonitor.start()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.screensChanged() }
        updater.onChange = { [weak self] in self?.menu?.refresh() }
        preview.onClose = { [weak self] in self?.reconsider() }
        applyHotKey()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        housekeeping = timer

        refreshProfile()
        reconsider()
        if !TestMode.options.isActive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.greet() }
        }
        if TestMode.options.showPanel {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showPanel() }
        }
        if let folder = TestMode.options.autotestFolder, let source = replay {
            let test = AutoTest(app: self, replay: source, output: URL(fileURLWithPath: folder))
            autotest = test
            test.begin()
        }
    }

    // MARK: LookLeapSettings and state

    public var settings: LookLeapSettings { stored.settings }
    public var screens: [ScreenInfo] { layout.screens }
    public var currentProfile: CalibrationProfile? { assistant.engine.profile }
    public var isCalibrating: Bool { calibration != nil }

    public func updateSettings(_ change: (inout LookLeapSettings) -> Void) {
        change(&stored.settings)
        assistant.update(settings: stored.settings)
        save()
        applyHotKey()
        refreshProfile()
        reconsider()
    }

    private func save() {
        try? stateFile.save(stored)
        unsavedLearning = false
        lastStateWrite = AppInfo.now
    }

    /// Writes what the engine has learned, but not more often than every
    /// half minute: learning can happen many times in a busy hour and none
    /// of it is urgent.
    private func saveLearningIfDue() {
        guard unsavedLearning, AppInfo.now - lastStateWrite >= AppCoordinator.learningSaveInterval else { return }
        save()
    }

    /// Called when the app is about to quit: what the engine has learned
    /// since the last write must not be lost.
    public func prepareToQuit() {
        if unsavedLearning { save() }
    }

    private func applyHotKey() {
        if settings.hotkeyEnabled {
            hotKeyRegistered = hotKey.register { [weak self] in self?.toggle() }
        } else {
            hotKey.unregister()
            hotKeyRegistered = false
        }
        // The second shortcut exists only while its switch is on.
        if settings.sendWindowHotkey {
            sendWindowRegistered = sendWindowHotKey.register { [weak self] in self?.sendWindowToFacedDisplay() }
        } else {
            sendWindowHotKey.unregister()
            sendWindowRegistered = false
        }
        if settings.blinkScroll {
            scrollShortcutRegistered = scrollHotKey.register { [weak self] in self?.toggleScroll() }
        } else {
            scrollHotKey.unregister()
            scrollShortcutRegistered = false
        }
    }

    /// The camera the settings point at, if it is connected. Recorded
    /// footage counts as a camera of its own.
    public var resolvedCameraID: String? {
        if replay != nil { return ReplaySource.cameraID }
        return CameraManager.resolve(settings.cameraID)
    }

    /// Whether the camera may be used. Recorded footage needs no permission.
    public var cameraPermission: PermissionState {
        replay != nil ? .granted : PermissionCenter.camera
    }

    /// The engine's running totals: how many jumps, and what became of them.
    public var jumpStats: JumpStats { assistant.stats }

    /// Picks the calibration that belongs to the current displays and camera.
    private func refreshProfile() {
        let profile = resolvedCameraID.flatMap {
            stored.profile(layoutSignature: layout.signature, cameraID: $0)
        }
        if profile != assistant.engine.profile { assistant.update(profile: profile) }
    }

    private func screensChanged() {
        let fresh = ScreenProvider.currentLayout()
        // The halves of a split test layout stay what they are when the system
        // reports a change that does not resize the display; an automated
        // run's calibration must not be cancelled for that.
        if TestMode.options.splitLayout, fresh == layout { return }
        layout = fresh
        // The dots on screen no longer match the displays.
        calibration?.cancel()
        refreshProfile()
        assistant.reset()
        reconsider()
    }

    // MARK: Switching on and off

    public func toggle() {
        let turningOn = !settings.enabled
        updateSettings { $0.enabled = turningOn }
        if turningOn, assistant.engine.profile == nil, layout.screens.count >= 2 {
            startCalibration()
        }
    }

    // MARK: Camera

    /// Starts or stops the camera according to the power policy. Called
    /// whenever anything that matters changes, and once a second.
    public func reconsider() {
        var inputs = PowerInputs(
            enabled: settings.enabled,
            screenCount: layout.screens.count,
            calibrated: assistant.engine.profile != nil,
            sessionActive: sessionMonitor.isActive,
            needsLiveVideo: calibration != nil || preview.isVisible,
            onBattery: PowerMonitor.onBattery,
            pauseOnBattery: settings.pauseOnBattery,
            secondsSinceFace: AppInfo.now - lastFaceTime,
            secondsSinceInput: CursorController.secondsSinceAnyInput()
        )
        if replay != nil {
            // A build machine has nobody at the keyboard, may sit behind a
            // lock screen and may count as running on battery. None of that
            // says anything about the footage, so it must not stop the run.
            // The rules themselves (off, one display, not calibrated) still apply.
            inputs.sessionActive = true
            inputs.onBattery = false
            inputs.secondsSinceInput = 0
        }
        assistant.lowPower = PowerMonitor.lowPowerMode
        switch PowerPolicy.decide(inputs) {
        case .off(let reason):
            cameraOff = reason
            if camera.isRunning { stopCamera() }
            lastOutput = nil
            // Nothing is being watched, so nothing scrolls.
            actions.stopScrolling()
        case .on:
            cameraOff = nil
            guard cameraPermission == .granted, let id = resolvedCameraID else {
                if camera.isRunning { stopCamera() }
                break
            }
            if camera.isRunning, camera.activeDeviceID == id { break }
            if !cameraStarting, AppInfo.now >= nextCameraAttempt { startCamera(id) }
        }
        menu?.refresh()
    }

    private func startCamera(_ id: String) {
        if let replay = replay {
            // Recorded footage: there is no camera to open, the frames come
            // from disk. From here on everything is as with a camera.
            camera.startReplay(deviceID: id)
            cameraDidStart()
            replay.start()
            return
        }
        cameraStarting = true
        camera.start(deviceID: id) { [weak self] result in
            guard let self = self else { return }
            self.cameraStarting = false
            switch result {
            case .success:
                self.cameraDidStart()
            case .failure(let failure):
                self.cameraError = failure.description
                self.nextCameraAttempt = AppInfo.now + 5
            }
            self.menu?.refresh()
        }
    }

    private func cameraDidStart() {
        cameraError = nil
        // A fresh minute before "nobody there" can switch it off again.
        lastFaceTime = AppInfo.now
        assistant.reset()
        camera.setAnalysisInterval(
            calibration != nil ? LookLeapEngine.activeInterval : assistant.engine.idleInterval,
            urgent: calibration != nil
        )
    }

    private func stopCamera() {
        camera.stop()
        replay?.stop()
    }

    /// Which screen's calibration footage the replay should show: the screen
    /// of the dot on display, or nil when no calibration is on.
    private func replayCalibrationScreen() -> Int? {
        guard let calibration = calibration else { return nil }
        // On the first and the last page there is no dot; any face will do there.
        let id = calibration.currentDotScreenID ?? Scenario.screenIDs(in: layout).first
        return Scenario.screenNumber(of: id, in: layout) ?? 1
    }

    private func handle(sample: FaceSample?, time: TimeInterval) {
        frameTimes.append(time)
        frameTimes.removeAll { time - $0 > 2 }
        lastSample = sample
        if sample != nil { lastFaceTime = time }

        if let calibration = calibration {
            calibration.handle(sample: sample)
            actions.stopScrolling()
            camera.setFullFrameRate(false)
            camera.setStillFrameReuse(false)
            camera.setAnalysisInterval(LookLeapEngine.activeInterval, urgent: true)
            updatePreview(time)
            return
        }
        guard settings.enabled else {
            // Only the live preview is open.
            actions.stopScrolling()
            camera.setFullFrameRate(false)
            camera.setStillFrameReuse(false)
            camera.setAnalysisInterval(1.0 / 10.0)
            updatePreview(time)
            return
        }

        // What the hands are doing, without the app's own doing: its jumps
        // and, in scroll mode, the scroll events it posts itself.
        let environment = EngineContext(
            layout: layout, cursor: CursorController.location(), activity: actions.handActivity(at: time)
        )
        let output = assistant.step(sample: sample, now: time, environment: environment)
        let done = actions.apply(output, settings: settings, layout: layout)
        if done.jumped { jumpCount += 1 }
        if let jump = output.engine.jump {
            autotest?.noteJump(toScreenID: jump.screenID, sentTo: jump.point)
        }
        autotest?.noteStep(output, done: done)
        if let learned = output.engine.learnedProfile {
            // The engine has refined the calibration from the user's own use
            // of the mouse. Keep it where the next start will find it; it is
            // the same profile the engine now works with.
            stored.save(learned)
            unsavedLearning = true
            saveLearningIfDue()
        }

        // While blinks have to be seen, every picture counts: the camera
        // runs at its full rate and every one of its pictures is analysed.
        // (The engine asks for twenty a second, but taking fewer than all of
        // a camera's thirty means every second one, which is fifteen.) That
        // costs more than a fifth of a processor core on an ordinary Mac, so
        // the larger share is allowed that a look being confirmed gets.
        let watchingBlinks = !output.allowStillFrameReuse
        camera.setFullFrameRate(watchingBlinks)
        camera.setAnalysisInterval(
            watchingBlinks ? min(output.nextInterval, CameraManager.everyFrameInterval) : output.nextInterval,
            urgent: output.engine.pendingScreen != nil || watchingBlinks
        )
        // While the user rests on the cursor's own display (or is away), a
        // frame in which nothing moved does not need analysing again. Not so
        // while blinks are watched: two frames may differ in nothing but the
        // eyelids.
        let resting = output.engine.jump == nil && output.engine.pendingScreen == nil
            && (output.engine.hold == .alreadyThere || output.engine.hold == .noFace
                || output.engine.hold == .lookingAway)
        camera.setStillFrameReuse(resting && !preview.isVisible && output.allowStillFrameReuse)
        let statusChanged = output.engine.status != lastOutput?.engine.status
            || output.scrolling != (lastOutput?.scrolling ?? false)
        lastOutput = output
        lastOutputTime = time
        // A jump changes the totals in the panel's footer.
        if statusChanged || output.engine.jump != nil { menu?.refresh() }
        updatePreview(time)
    }

    private func tick() {
        reconsider()
        saveLearningIfDue()
        // An automated run makes no network request and leaves no trace in
        // the user's preferences.
        if autotest == nil, settings.checkForUpdates, !updater.isBusy,
           UpdatePolicy.isDue(lastCheck: updater.lastCheck, now: Date()) {
            updater.check()
        }
    }

    // MARK: Calibration

    /// `detail` is nine dots per display, always; only the automated run asks
    /// for five, to have a calibration such as version 0.2 made.
    public func startCalibration(detail: CalibrationDetail = .precise) {
        guard calibration == nil else { return }
        menu?.closePanel()
        guard layout.screens.count >= 2 else {
            alert(
                "LookLeap needs a second display",
                "With one display there is nowhere for the cursor to jump. Connect another display and choose Calibrate again."
            )
            return
        }
        withCameraPermission { [weak self] in
            guard let self = self, self.calibration == nil else { return }
            guard let cameraID = self.resolvedCameraID else {
                self.alert("No camera found", "Connect a camera, or pick one under Camera in LookLeap's panel (the eye in the menu bar).")
                return
            }
            let controller = CalibrationController(layout: self.layout, cameraID: cameraID, detail: detail)
            controller.onFinish = { [weak self] profile in
                guard let self = self else { return }
                self.calibration = nil
                if let profile = profile {
                    self.stored.save(profile)
                    self.save()
                }
                self.refreshProfile()
                self.assistant.reset()
                self.reconsider()
                if profile != nil { self.askForWindowControlIfMissing() }
            }
            self.calibration = controller
            self.reconsider()
            controller.begin()
        }
    }

    // MARK: Permissions

    /// Runs `then` once the camera may be used; otherwise explains how to allow it.
    private func withCameraPermission(_ then: @escaping () -> Void) {
        switch cameraPermission {
        case .granted:
            then()
        case .notAsked:
            PermissionCenter.requestCamera { [weak self] granted in
                if granted {
                    then()
                } else {
                    self?.explainCameraPermission()
                }
                self?.reconsider()
            }
        case .denied, .restricted:
            explainCameraPermission()
        }
    }

    public func askForCamera() {
        withCameraPermission { [weak self] in self?.reconsider() }
    }

    private func explainCameraPermission() {
        menu?.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = "LookLeap is not allowed to use the camera"
        box.informativeText = "Open System Settings, go to Privacy & Security > Camera and switch LookLeap on. "
            + "If LookLeap is not in the list, click the eye in the menu bar and choose "
            + "\"Reset and ask again…\" under Permissions.\n\n"
            + "The camera is used only on this Mac. No picture is saved or sent anywhere."
        box.addButton(withTitle: "Open Camera Settings")
        box.addButton(withTitle: "Not Now")
        if box.runModal() == .alertFirstButtonReturn {
            PermissionCenter.openSettings(PermissionCenter.cameraSettingsURLs)
        }
    }

    ///
    /// The old answer is cleared first. After an update macOS can show the
    /// permission as allowed while it no longer applies to this version, and
    /// switching it off and on again by hand is not something anyone guesses.
    /// Where it does not apply there is nothing to lose by clearing it.
    public func fixAccessibility() {
        guard !PermissionCenter.accessibilityGranted else { return }
        PermissionCenter.reset(service: "Accessibility")
        PermissionCenter.promptAccessibility()
        PermissionCenter.openSettings(PermissionCenter.windowControlSettingsURLs)
    }

    /// Asks for the "Window control" permission when a feature that needs it
    /// has just been switched on and it is missing. It is never asked for
    /// otherwise.
    private func askForWindowControlIfMissing() {
        guard settings.needsWindowControl, !PermissionCenter.accessibilityGranted else { return }
        // An automated run has nobody to answer the system's question, and
        // must not leave System Settings open on the build machine. The
        // panel's amber line still says what is missing.
        if autotest != nil { return }
        fixAccessibility()
    }

    public func openCameraSettings() {
        PermissionCenter.openSettings(PermissionCenter.cameraSettingsURLs)
    }

    /// Clears what macOS remembers about LookLeap's permissions and asks again.
    /// This is the cure when a permission looks allowed but does not work,
    /// which happens after an update of an app without a paid Apple signature.
    public func resetPermissions() {
        menu?.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = "Reset LookLeap's permissions?"
        box.informativeText = "macOS will forget its Camera and window-control answers for LookLeap and ask you again. "
            + "Nothing else is changed."
        box.addButton(withTitle: "Reset and Ask Again")
        box.addButton(withTitle: "Cancel")
        guard box.runModal() == .alertFirstButtonReturn else { return }
        if camera.isRunning { stopCamera() }
        PermissionCenter.reset(service: "Camera")
        PermissionCenter.reset(service: "Accessibility")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.askForCamera()
        }
    }

    // MARK: Live preview

    public func showPreview() {
        menu?.closePanel()
        withCameraPermission { [weak self] in
            guard let self = self else { return }
            self.preview.show(session: self.camera.session)
            self.reconsider()
        }
    }

    public func closePreview() {
        preview.close()
    }

    private func updatePreview(_ time: TimeInterval) {
        guard preview.isVisible, time - lastPreviewUpdate > 0.2 else { return }
        lastPreviewUpdate = time
        var lines: [String] = []
        let cameraName: String
        if let replay = replay {
            cameraName = ReplaySource.cameraName
            // There is no camera picture to show; show the frame being replayed.
            if let frame = replay.lastImage { preview.showFootage(frame) }
        } else {
            cameraName = CameraManager.devices().first { $0.id == camera.activeDeviceID }?.name ?? "none"
        }
        let counts = camera.frameCounts
        lines.append("Camera: \(cameraName)   \(frameTimes.count / 2) readings/s")
        lines.append("Frames analysed: \(counts.analysed)   answered without analysis (nothing moved): \(counts.reused)")
        lines.append(String(format: "One analysis takes %.0f ms on this Mac", camera.analysisMilliseconds))
        if let s = lastSample {
            let degrees = 180 / Double.pi
            lines.append(String(
                format: "Face: yes%@   head yaw %+.0f°  pitch %+.0f°",
                s.faceCount > 1 ? " (\(s.faceCount) faces, using the largest)" : "",
                s[.yaw] * degrees, s[.pitch] * degrees
            ))
            lines.append(String(
                format: "nose %+.2f %+.2f   eyes %+.2f %+.2f",
                s[.noseX], s[.noseY], s[.eyeX], s[.eyeY]
            ))
        } else {
            lines.append("Face: not found")
        }
        if let c = lastOutput?.engine.classification {
            let name = layout.screen(withID: c.best)?.name ?? c.best
            lines.append(String(
                format: "Looking at: %@   (distance %.1f, next nearest +%.1f)%@",
                name, c.bestDistance, c.separation, c.away ? "  AWAY" : (c.onScreen ? "" : "  off-screen")
            ))
        }
        if let profile = assistant.engine.profile {
            lines.append(
                "Calibration: \(profile.quality.grade.rawValue), "
                    + "\(Int((profile.quality.accuracy * 100).rounded()))%, using \(profile.model.featureSetName)"
            )
        } else {
            lines.append("Calibration: none for this display setup")
        }
        lines.append("Status: \(statusLine)" + (lastOutput?.engine.hold.map { "  [\($0.rawValue)]" } ?? ""))
        lines.append("Jumps since start: \(jumpCount)")
        // What the eye features see: where on the display the look falls,
        // how open the eyes are and, while its switch is on, scroll mode.
        lines.append(PanelText.previewGaze(lastOutput?.gaze))
        lines.append(PanelText.previewEyes(lastSample?.eyeOpenness))
        if settings.blinkScroll {
            lines.append(PanelText.previewScrollMode(lastOutput?.scrolling ?? false))
        }
        preview.update(lines: lines)
    }

    // MARK: What the panel shows

    public enum Mood {
        case following, resting, attention
    }

    public var statusLine: String {
        if calibration != nil { return "Calibrating…" }
        if !settings.enabled { return "Off" }
        switch cameraPermission {
        case .denied, .restricted: return "Needs permission to use the camera"
        case .notAsked: return "Has not asked for the camera yet"
        case .granted: break
        }
        if let reason = cameraOff {
            switch reason {
            case .switchedOff: return "Off"
            case .locked: return "Paused while the screen is locked"
            case .singleScreen: return "Resting: one display connected (camera off)"
            case .needsCalibration: return "Needs calibration for these displays"
            case .onBattery: return "Paused on battery (camera off)"
            case .nobodyThere: return "Resting: nobody in view (camera off)"
            }
        }
        if resolvedCameraID == nil { return "No camera found" }
        if let error = cameraError { return error }
        if lastOutput?.scrolling == true { return PanelText.scrollingStatus }
        if eyesHeldBack { return PanelText.heldBackStatus }
        switch lastOutput?.engine.status {
        case .some(.tracking): return "Following your eyes"
        case .some(.noFace): return "Looking for your face…"
        case .some(.lookingAway): return "You are looking away from the screens"
        case .some(.needsCalibration): return "Needs calibration for these displays"
        case .some(.singleScreen): return "Resting: one display connected"
        case .none: return "Starting the camera…"
        }
    }

    public var mood: Mood {
        if calibration != nil { return .following }
        if !settings.enabled { return .resting }
        if cameraPermission != .granted { return .attention }
        if let reason = cameraOff {
            return reason == .needsCalibration ? .attention : .resting
        }
        if resolvedCameraID == nil || cameraError != nil || eyesHeldBack { return .attention }
        return .following
    }

    // MARK: Small helpers

    private func alert(_ title: String, _ text: String) {
        if let test = autotest {
            // Nobody is there to press OK; the message goes into the report.
            test.note(problem: "\(title): \(text)")
            return
        }
        menu?.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        box.addButton(withTitle: "OK")
        box.runModal()
    }

    // MARK: Features that wait for a new calibration

    /// A switched-on feature cannot work with the calibration in use.
    public var eyesHeldBack: Bool { assistant.isHeldBackByCalibration }

    /// Says so, and offers the calibration that puts it right. `offerRest`
    /// adds a box that switches the remaining eye features on as well.
    private func warnIfHeldBack(offerRest: Bool = false) {
        guard autotest == nil, !TestMode.options.isActive, calibration == nil,
              eyesHeldBack, layout.screens.count >= 2
        else { return }
        menu?.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = PanelText.heldBackTitle
        box.informativeText = PanelText.heldBackText
        box.addButton(withTitle: "Calibrate Now")
        box.addButton(withTitle: "Later")
        if offerRest, !settings.allEyeFeaturesOn {
            box.showsSuppressionButton = true
            box.suppressionButton?.title = PanelText.heldBackAlso
            box.suppressionButton?.state = .off
        }
        guard box.runModal() == .alertFirstButtonReturn else { return }
        if box.suppressionButton?.state == .on, offerRest {
            updateSettings { $0.turnOnAllEyeFeatures() }
        }
        startCalibration()
    }

    /// The first moments after the app has started: a welcome, or what an
    /// update has left to put right.
    private func greet() {
        let key = "lastVersionRun"
        let before = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set("\(AppInfo.version)", forKey: key)
        if stored.profiles.isEmpty {
            welcomeIfNeeded()
            return
        }
        // To macOS an update can look like a different app. The camera
        // permission is then gone, and nothing would follow until the user
        // found out why.
        let updated = before != "\(AppInfo.version)"
        if updated, settings.enabled, cameraPermission != .granted, cameraPermission != .restricted {
            if cameraPermission == .denied { PermissionCenter.reset(service: "Camera") }
            PermissionCenter.requestCamera { [weak self] _ in
                self?.reconsider()
                self?.greetAfterPermissions(updated: updated)
            }
        } else {
            greetAfterPermissions(updated: updated)
        }
    }

    private func greetAfterPermissions(updated: Bool) {
        if eyesHeldBack {
            // The calibration asks for the missing permission when it is done.
            warnIfHeldBack(offerRest: true)
        } else if updated {
            askForWindowControlIfMissing()
        }
    }

    private func welcomeIfNeeded() {
        guard stored.profiles.isEmpty, UserDefaults.standard.bool(forKey: "welcomed") == false else { return }
        UserDefaults.standard.set(true, forKey: "welcomed")
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = "Welcome to LookLeap"
        box.informativeText = "Look at another display and your cursor is already there.\n\n"
            + "LookLeap lives in the menu bar (the eye icon). It watches through your camera, "
            + "entirely on this Mac: no picture is saved or sent anywhere.\n\n"
            + "First it needs about twenty seconds per display to learn where your screens are."
        box.addButton(withTitle: layout.screens.count >= 2 ? "Calibrate Now" : "OK")
        if layout.screens.count >= 2 { box.addButton(withTitle: "Later") }
        if box.runModal() == .alertFirstButtonReturn, layout.screens.count >= 2 {
            startCalibration()
        }
    }

    public func confirmAndInstall(_ release: ReleaseInfo) {
        menu?.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = "Update LookLeap to \(release.version)?"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        box.informativeText = (notes.isEmpty ? "" : String(notes.prefix(600)) + "\n\n")
            + "LookLeap will download the new version from GitHub, check it, replace itself and restart. "
            + "Your settings and calibration are kept."
        box.addButton(withTitle: "Update and Restart")
        box.addButton(withTitle: "Not Now")
        if box.runModal() == .alertFirstButtonReturn {
            updater.install(release)
        }
    }

    // MARK: What the panel's controls do

    public func showPanel() {
        menu?.showPanel()
    }

    public func closePanel() {
        menu?.closePanel()
    }

    /// The big switch in the panel's header.
    public func setEnabled(_ on: Bool) {
        if on != settings.enabled { toggle() }
    }

    public func setFocusWindowAfterJump(_ on: Bool) {
        updateSettings { $0.focusWindowAfterJump = on }
        // Bringing another app's window to the front needs a permission.
        if on { askForWindowControlIfMissing() }
    }

    /// The three-way "Cursor lands" control.
    public func setLanding(_ target: JumpTarget) {
        updateSettings { $0.jumpTarget = target }
        if target == .gaze { warnIfHeldBack() }
    }

    public func setWarpOnTouch(_ on: Bool) {
        updateSettings { $0.warpOnTouch = on }
        if on { warnIfHeldBack() }
    }

    public func setFollowInside(_ on: Bool) {
        updateSettings { $0.followInside = on }
        if on { warnIfHeldBack() }
    }

    /// The button on the Eyes card: everything on, then whatever is missing
    /// (the calibration, which goes on to the permission, or the permission).
    public func turnOnAllEyeFeatures() {
        updateSettings { $0.turnOnAllEyeFeatures() }
        if eyesHeldBack {
            warnIfHeldBack()
        } else {
            askForWindowControlIfMissing()
        }
    }

    /// The scroll shortcut.
    public func toggleScroll() {
        guard settings.enabled, settings.blinkScroll else { return }
        if eyesHeldBack {
            actions.say(PanelText.heldBackStatus, in: layout)
            return
        }
        assistant.toggleScroll()
    }

    public func setBlinkScroll(_ on: Bool) {
        updateSettings { $0.blinkScroll = on }
        // The system only lets an app with this permission post scroll events.
        guard on else { return }
        if eyesHeldBack {
            warnIfHeldBack()
        } else {
            askForWindowControlIfMissing()
        }
    }

    public func setSendWindow(_ on: Bool) {
        updateSettings { $0.sendWindowHotkey = on }
        // Moving another app's window needs the same permission.
        if on { askForWindowControlIfMissing() }
    }

    /// What the second shortcut does: the frontmost app's focused window goes
    /// to the display the user is facing. When that is not known, or the
    /// window is there already, nothing happens.
    public func sendWindowToFacedDisplay() {
        guard settings.sendWindowHotkey else { return }
        guard let output = lastOutput, AppInfo.now - lastOutputTime <= AppCoordinator.outputFreshness,
              let id = output.facingScreenID ?? output.gaze?.screenID,
              let target = layout.screen(withID: id)
        else {
            actions.say(PanelText.facingUnknown, in: layout)
            return
        }
        let outcome = WindowMover.sendFrontWindow(to: target, in: layout)
        if let why = PanelText.sendWindow(outcome) { actions.say(why, in: layout) }
    }

    public func setStartAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
        } catch {
            menu?.closePanel()
            NSApp.activate(ignoringOtherApps: true)
            let box = NSAlert()
            box.messageText = "Start at Login could not be changed"
            box.informativeText = "Move LookLeap to your Applications folder and try again.\n\n\(error.localizedDescription)"
            box.runModal()
        }
        menu?.refresh()
    }

    public func quit() {
        NSApp.terminate(nil)
    }

    // MARK: For the automated end-to-end run

    // What the scripted run looks at and takes pictures of. Nothing here
    // changes what the app does.

    var currentLayout: ScreenLayout { layout }
    var activeCalibration: CalibrationController? { calibration }
    var isCameraRunning: Bool { camera.isRunning }
    var analysedFrames: Int { camera.frameCounts.analysed }
    var analysisMilliseconds: Double { camera.analysisMilliseconds }
    var panelView: NSView? { menu?.panelView }
    var previewView: NSView? { preview.isVisible ? preview.contentView : nil }
    var scrollIndicatorView: NSView? { actions.indicatorView }

    /// The cards the eye features changed, in a window of their own (see
    /// `StatusMenuController.showEyesCards`).
    func eyesCardsView() -> NSView? {
        menu?.showEyesCards()
    }

    /// The panel at its full height in a window of its own (see
    /// `StatusMenuController.showWholePanel`).
    func wholePanelView() -> NSView? {
        menu?.showWholePanel()
    }

    func closeWholePanel() {
        menu?.closeWholePanel()
    }
}

/// The application delegate: one coordinator, alive for as long as the app runs.
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy would fight the first one over the cursor.
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
        if twins.count > 1, Bundle.main.bundleIdentifier == AppInfo.bundleID {
            if let folder = TestMode.options.autotestFolder {
                // Quitting quietly would look like a run that passed.
                AutoTest.abandon(
                    "Another copy of LookLeap is running. Quit it and run the test again.",
                    output: URL(fileURLWithPath: folder)
                )
            }
            NSApp.terminate(nil)
            return
        }
        let coordinator = AppCoordinator()
        self.coordinator = coordinator
        coordinator.start()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator?.prepareToQuit()
    }
}
