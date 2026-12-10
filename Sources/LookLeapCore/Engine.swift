import Foundation

/// What the rest of the system looks like at the moment of a frame.
public struct EngineContext: Sendable {
    public var layout: ScreenLayout
    public var cursor: ScreenPoint
    public var activity: HandActivity

    public init(layout: ScreenLayout, cursor: ScreenPoint, activity: HandActivity = .idle) {
        self.layout = layout
        self.cursor = cursor
        self.activity = activity
    }
}

/// The one-line state shown in the menu.
public enum TrackingStatus: String, Equatable, Sendable {
    /// Fewer than two displays: nothing to do.
    case singleScreen
    /// No calibration for this arrangement of displays and this camera.
    case needsCalibration
    /// The camera sees no face.
    case noFace
    /// A face is in view but it is turned away from every screen.
    case lookingAway
    /// Watching and ready to jump.
    case tracking
}

public struct EngineOutput: Equatable, Sendable {
    /// Set when the cursor should move now: the screen and the exact point.
    public var jump: (screenID: String, point: ScreenPoint)?
    public var status: TrackingStatus
    public var hold: HoldReason?
    public var classification: Classification?
    /// The screen the user appears to be turning to, with dwell progress 0...1.
    public var pendingScreen: String?
    public var dwellProgress: Double
    /// How long the caller may wait before analysing the next frame.
    public var nextInterval: TimeInterval

    public static func == (a: EngineOutput, b: EngineOutput) -> Bool {
        a.jump?.screenID == b.jump?.screenID && a.jump?.point == b.jump?.point
            && a.status == b.status && a.hold == b.hold
            && a.classification == b.classification
            && a.pendingScreen == b.pendingScreen && a.dwellProgress == b.dwellProgress
            && a.nextInterval == b.nextInterval
    }
}

/// The whole decision pipeline, free of any operating-system call:
/// smoothing, classification, switching rules and cursor memory.
/// Feed it one `step` per analysed camera frame (or per timer tick with a nil
/// sample when no face is visible) and carry out the jump it returns.
public struct LookLeapEngine: Sendable {
    public private(set) var settings: LookLeapSettings
    public private(set) var profile: CalibrationProfile?

    private var smoother = FeatureSmoother()
    private var decider: SwitchDecider
    private var memory = CursorMemory()
    private var lastFaceTime: TimeInterval = -Double.infinity

    /// Analysis rates. The camera runs at its own rate; these say how many of
    /// its frames are worth the CPU.
    public static let activeInterval: TimeInterval = 1.0 / 20.0
    public static let absentInterval: TimeInterval = 1.0 / 3.0
    /// The resting rate follows the responsiveness setting.
    public var idleInterval: TimeInterval {
        settings.responsiveness.idleInterval * (lowPower ? 2 : 1)
    }
    /// Set while the Mac is in Low Power Mode: resting analysis runs at half rate.
    public var lowPower = false

    public init(settings: LookLeapSettings = LookLeapSettings(), profile: CalibrationProfile? = nil) {
        self.settings = settings
        self.profile = profile
        self.decider = SwitchDecider(config: settings.switchConfig)
    }

    public mutating func update(settings: LookLeapSettings) {
        self.settings = settings
        decider.config = settings.switchConfig
    }

    public mutating func update(profile: CalibrationProfile?) {
        self.profile = profile
        decider.reset()
        smoother.reset()
    }

    /// Forget everything that depends on the recent past (after sleep, after
    /// the camera changed, after tracking was switched back on).
    public mutating func reset() {
        decider.reset()
        smoother.reset()
        lastFaceTime = -Double.infinity
    }

    public mutating func step(sample: FaceSample?, now: TimeInterval, environment: EngineContext) -> EngineOutput {
        let layout = environment.layout
        // Track the cursor on every tick, also while nothing else can be done.
        memory.note(cursor: environment.cursor, in: layout)

        guard layout.screens.count >= 2 else {
            return EngineOutput(
                jump: nil, status: .singleScreen, hold: nil, classification: nil,
                pendingScreen: nil, dwellProgress: 0, nextInterval: LookLeapEngine.absentInterval
            )
        }
        guard let profile = profile, profile.layoutSignature == layout.signature else {
            return EngineOutput(
                jump: nil, status: .needsCalibration, hold: nil, classification: nil,
                pendingScreen: nil, dwellProgress: 0, nextInterval: LookLeapEngine.absentInterval
            )
        }

        var classification: Classification?
        if let sample = sample, sample.isFinite {
            lastFaceTime = now
            let smoothed = smoother.smooth(sample.features, at: sample.time)
            classification = profile.model.classify(smoothed)
        }

        let cursorScreen = layout.screen(containing: environment.cursor)?.id
        let decision = decider.step(
            now: now, classification: classification,
            cursorScreenID: cursorScreen, activity: environment.activity
        )

        var jump: (screenID: String, point: ScreenPoint)?
        var hold: HoldReason?
        switch decision {
        case .jump(let id):
            if let screen = layout.screen(withID: id) {
                let point = memory.landingPoint(on: screen, mode: settings.jumpTarget)
                jump = (id, point)
                // The cursor is about to be there; remember it right away so a
                // quick look back returns to the screen that was just left.
                memory.note(cursor: point, in: layout)
            }
        case .hold(let reason):
            hold = reason
        }

        let status: TrackingStatus
        if classification == nil {
            status = .noFace
        } else if hold == .lookingAway {
            status = .lookingAway
        } else {
            status = .tracking
        }

        let interval: TimeInterval
        if decider.pendingScreen != nil || hold == .uncertain || jump != nil {
            interval = LookLeapEngine.activeInterval
        } else if classification == nil, now - lastFaceTime > 3 {
            interval = LookLeapEngine.absentInterval
        } else {
            interval = idleInterval
        }

        return EngineOutput(
            jump: jump, status: status, hold: hold, classification: classification,
            pendingScreen: decider.pendingScreen,
            dwellProgress: decider.dwellProgress(now: now),
            nextInterval: interval
        )
    }
}
