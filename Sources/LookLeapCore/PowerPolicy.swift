import Foundation

/// Decides whether the camera should be running at all. The camera, not the
/// arithmetic, is what costs battery, so it is switched off whenever watching
/// could not lead to a cursor jump.
public struct PowerInputs: Equatable, Sendable {
    /// The master switch in the menu.
    public var enabled: Bool
    public var screenCount: Int
    /// A calibration exists for the current displays and camera.
    public var calibrated: Bool
    /// False while the screen is locked, asleep or showing the login window.
    public var sessionActive: Bool
    /// The calibration window or the live preview is open.
    public var needsLiveVideo: Bool
    public var onBattery: Bool
    public var pauseOnBattery: Bool
    /// Seconds since the camera last saw a face.
    public var secondsSinceFace: Double
    /// Seconds since the user last touched the keyboard or the mouse.
    public var secondsSinceInput: Double

    public init(
        enabled: Bool, screenCount: Int, calibrated: Bool, sessionActive: Bool = true,
        needsLiveVideo: Bool = false, onBattery: Bool = false, pauseOnBattery: Bool = false,
        secondsSinceFace: Double = 0, secondsSinceInput: Double = 0
    ) {
        self.enabled = enabled
        self.screenCount = screenCount
        self.calibrated = calibrated
        self.sessionActive = sessionActive
        self.needsLiveVideo = needsLiveVideo
        self.onBattery = onBattery
        self.pauseOnBattery = pauseOnBattery
        self.secondsSinceFace = secondsSinceFace
        self.secondsSinceInput = secondsSinceInput
    }
}

public enum CameraOffReason: String, Equatable, Sendable {
    case switchedOff
    case locked
    case singleScreen
    case needsCalibration
    case onBattery
    case nobodyThere
}

public enum CameraDemand: Equatable, Sendable {
    case on
    case off(CameraOffReason)
}

public enum PowerPolicy {
    /// With no face in view for this long, and no input either, the user has left.
    public static let absenceTimeout: Double = 60
    /// Any input more recent than this means the user is at the desk.
    public static let inputRecent: Double = 5

    public static func decide(_ i: PowerInputs) -> CameraDemand {
        if !i.sessionActive { return .off(.locked) }
        if i.needsLiveVideo { return .on }
        if !i.enabled { return .off(.switchedOff) }
        if i.screenCount < 2 { return .off(.singleScreen) }
        if !i.calibrated { return .off(.needsCalibration) }
        if i.pauseOnBattery, i.onBattery { return .off(.onBattery) }
        if i.secondsSinceFace > absenceTimeout, i.secondsSinceInput > inputRecent {
            return .off(.nobodyThere)
        }
        return .on
    }
}
