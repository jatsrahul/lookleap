import AppKit
import AVFoundation
import LookLeapCore

/// Connects the camera, the engine, the cursor and the control panel.
/// Everything here runs on the main thread; only frame analysis happens
/// elsewhere.
public final class AppCoordinator: NSObject {
    private let stateFile: StateFile
    private var stored: StoredState
    private var engine: LookLeapEngine
    private var layout: ScreenLayout

    private let camera = CameraManager()
    private let sessionMonitor = SessionMonitor()
    private let highlight = JumpHighlight()
    private let preview = LivePreviewWindow()
    private let hotKey = HotKey()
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
    private var lastWarp: TimeInterval = -Double.infinity
    private var lastOutput: EngineOutput?
    private var lastSample: FaceSample?
    private var lastPreviewUpdate: TimeInterval = 0
    private var frameTimes: [TimeInterval] = []
    public private(set) var jumpCount = 0
    public private(set) var hotKeyRegistered = false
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
        engine = LookLeapEngine(settings: stored.settings)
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.welcomeIfNeeded() }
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
    public var currentProfile: CalibrationProfile? { engine.profile }
    public var isCalibrating: Bool { calibration != nil }

    public func updateSettings(_ change: (inout LookLeapSettings) -> Void) {
        change(&stored.settings)
        engine.update(settings: stored.settings)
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
    public var jumpStats: JumpStats { engine.stats }

    /// Picks the calibration that belongs to the current displays and camera.
    private func refreshProfile() {
        let profile = resolvedCameraID.flatMap {
            stored.profile(layoutSignature: layout.signature, cameraID: $0)
        }
        if profile != engine.profile { engine.update(profile: profile) }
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
        engine.reset()
        reconsider()
    }

    // MARK: Switching on and off

    public func toggle() {
        let turningOn = !settings.enabled
        updateSettings { $0.enabled = turningOn }
        if turningOn, engine.profile == nil, layout.screens.count >= 2 {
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
            calibrated: engine.profile != nil,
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
        engine.lowPower = PowerMonitor.lowPowerMode
        switch PowerPolicy.decide(inputs) {
        case .off(let reason):
            cameraOff = reason
            if camera.isRunning { stopCamera() }
            lastOutput = nil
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
        engine.reset()
        camera.setAnalysisInterval(
            calibration != nil ? LookLeapEngine.activeInterval : engine.idleInterval,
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
            camera.setStillFrameReuse(false)
            camera.setAnalysisInterval(LookLeapEngine.activeInterval, urgent: true)
            updatePreview(time)
            return
        }
        guard settings.enabled else {
            // Only the live preview is open.
            camera.setStillFrameReuse(false)
            camera.setAnalysisInterval(1.0 / 10.0)
            updatePreview(time)
            return
        }

        var activity = CursorController.activity()
        // If the last "mouse moved" the system saw is our own jump, the hand
        // has not touched the mouse.
        let sinceWarp = time - lastWarp
        if sinceWarp < 2, abs(activity.secondsSinceMouseMove - sinceWarp) < 0.12 {
            activity.secondsSinceMouseMove = .infinity
        }
        let environment = EngineContext(
            layout: layout, cursor: CursorController.location(), activity: activity
        )
        let output = engine.step(sample: sample, now: time, environment: environment)
        if let jump = output.jump {
            if CursorController.warp(to: jump.point) {
                lastWarp = AppInfo.now
                jumpCount += 1
                if settings.showJumpHighlight { highlight.flash(at: jump.point) }
                if settings.focusWindowAfterJump { WindowFocus.focusWindow(at: jump.point) }
            }
            autotest?.noteJump(toScreenID: jump.screenID, sentTo: jump.point)
        }
        if let learned = output.learnedProfile {
            // The engine has refined the calibration from the user's own use
            // of the mouse. Keep it where the next start will find it; it is
            // the same profile the engine now works with.
            stored.save(learned)
            unsavedLearning = true
            saveLearningIfDue()
        }
        camera.setAnalysisInterval(output.nextInterval, urgent: output.pendingScreen != nil)
        // While the user rests on the cursor's own display (or is away), a
        // frame in which nothing moved does not need analysing again.
        let resting = output.jump == nil && output.pendingScreen == nil
            && (output.hold == .alreadyThere || output.hold == .noFace || output.hold == .lookingAway)
        camera.setStillFrameReuse(resting && !preview.isVisible)
        let statusChanged = output.status != lastOutput?.status
        lastOutput = output
        // A jump changes the totals in the panel's footer.
        if statusChanged || output.jump != nil { menu?.refresh() }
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

    public func startCalibration() {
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
            let controller = CalibrationController(layout: self.layout, cameraID: cameraID)
            controller.onFinish = { [weak self] profile in
                guard let self = self else { return }
                self.calibration = nil
                if let profile = profile {
                    self.stored.save(profile)
                    self.save()
                }
                self.refreshProfile()
                self.engine.reset()
                self.reconsider()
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

    public func fixAccessibility() {
        PermissionCenter.promptAccessibility()
        PermissionCenter.openSettings(PermissionCenter.windowControlSettingsURLs)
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
        if let c = lastOutput?.classification {
            let name = layout.screen(withID: c.best)?.name ?? c.best
            lines.append(String(
                format: "Looking at: %@   (distance %.1f, next nearest +%.1f)%@",
                name, c.bestDistance, c.separation, c.away ? "  AWAY" : (c.onScreen ? "" : "  off-screen")
            ))
        }
        if let profile = engine.profile {
            lines.append(
                "Calibration: \(profile.quality.grade.rawValue), "
                    + "\(Int((profile.quality.accuracy * 100).rounded()))%, using \(profile.model.featureSetName)"
            )
        } else {
            lines.append("Calibration: none for this display setup")
        }
        lines.append("Status: \(statusLine)" + (lastOutput?.hold.map { "  [\($0.rawValue)]" } ?? ""))
        lines.append("Jumps since start: \(jumpCount)")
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
        switch lastOutput?.status {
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
        if resolvedCameraID == nil || cameraError != nil { return .attention }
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

    private func welcomeIfNeeded() {
        guard stored.profiles.isEmpty, UserDefaults.standard.bool(forKey: "welcomed") == false else { return }
        UserDefaults.standard.set(true, forKey: "welcomed")
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = "Welcome to LookLeap"
        box.informativeText = "Look at another display and your cursor is already there.\n\n"
            + "LookLeap lives in the menu bar (the eye icon). It watches through your camera, "
            + "entirely on this Mac: no picture is saved or sent anywhere.\n\n"
            + "First it needs about ten seconds per display to learn where your screens are."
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
        if on, !PermissionCenter.accessibilityGranted { fixAccessibility() }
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
