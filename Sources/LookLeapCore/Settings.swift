import Foundation

/// How long a look has to last before the cursor follows it.
public enum Responsiveness: String, Codable, CaseIterable, Sendable {
    case instant, fast, balanced, relaxed

    public var dwell: Double {
        switch self {
        case .instant: return 0.10
        case .fast: return 0.20
        case .balanced: return 0.35
        case .relaxed: return 0.60
        }
    }

    /// How often frames are analysed while the user rests on one screen. A new
    /// look is noticed at the next analysed frame, so this is part of the delay.
    public var idleInterval: Double {
        switch self {
        case .instant: return 1.0 / 15.0
        case .fast: return 1.0 / 10.0
        case .balanced: return 1.0 / 8.0
        case .relaxed: return 1.0 / 5.0
        }
    }

    public var title: String {
        switch self {
        case .instant: return "Instant (0.1 s)"
        case .fast: return "Fast (0.2 s)"
        case .balanced: return "Balanced (0.35 s)"
        case .relaxed: return "Relaxed (0.6 s)"
        }
    }
}

/// How far past the edge of the current screen a look has to land before it
/// counts, in units of measurement noise.
public enum Sensitivity: String, Codable, CaseIterable, Sendable {
    /// Jumps sooner near the border between screens; may jump on a look at the bezel.
    case eager
    case normal
    /// Waits for a look well inside the other screen.
    case careful

    public var minSeparation: Double {
        switch self {
        case .eager: return 0.75
        case .normal: return 1.5
        case .careful: return 2.5
        }
    }

    public var title: String {
        switch self {
        case .eager: return "Eager"
        case .normal: return "Normal"
        case .careful: return "Careful"
        }
    }
}

/// Everything the user can change. Stored as JSON; unknown or missing keys
/// fall back to the defaults, so an older file keeps working after an update.
public struct LookLeapSettings: Codable, Equatable, Sendable {
    /// The master switch in the menu.
    public var enabled: Bool = true
    /// Unique ID of the chosen camera; nil means the system default camera.
    public var cameraID: String?
    public var responsiveness: Responsiveness = .fast
    public var sensitivity: Sensitivity = .normal
    public var jumpTarget: JumpTarget = .lastPosition
    /// Draw a short ring around the cursor after a jump so the eye finds it.
    public var showJumpHighlight: Bool = true
    /// Also bring the window under the cursor to the front (needs Accessibility).
    public var focusWindowAfterJump: Bool = false
    /// Do nothing while the user looks at a phone, the desk or another person.
    public var ignoreLookingAway: Bool = true
    /// Seconds after a manual mouse movement during which the cursor never jumps.
    public var mouseGrace: Double = 1.0
    /// Register the global pause/resume shortcut.
    public var hotkeyEnabled: Bool = true
    /// Keep the camera off while the Mac runs on battery.
    public var pauseOnBattery: Bool = false
    /// Ask GitHub once a day whether a newer release exists. This is the only
    /// network request the app ever makes; off means it makes none.
    public var checkForUpdates: Bool = true
    /// Keep the calibration up to date by itself. When a look was not
    /// followed and the user carries the cursor across by hand, the engine
    /// compares what the camera measures with what the calibration expects
    /// for the place the cursor was put. When two such corrections agree, it
    /// concludes that the user sits differently now and shifts the
    /// measurements for the whole desk accordingly (see `LookLeapEngine`).
    public var learnFromMouse: Bool = true
    /// Bring the cursor to where the user looks when the hand starts moving
    /// the mouse after a pause (inside one display). Off unless asked for.
    public var warpOnTouch: Bool = false
    /// Let the cursor follow the look from one place to another inside a
    /// display, whenever the look comes to rest and the hands are off the
    /// mouse and the keyboard. Off unless asked for.
    public var followInside: Bool = false
    /// Two deliberate blinks (or a shortcut) start scrolling by looking up or down. Off unless
    /// asked for; while it is on, frames are analysed more often.
    public var blinkScroll: Bool = false
    /// Register the global shortcut that sends the frontmost window to the
    /// display the user is facing. Off unless asked for.
    public var sendWindowHotkey: Bool = false

    public init() {}

    /// True when a switch is on that has to know where on a display the user
    /// looks, not only which display. That takes the calibration with nine
    /// dots per display, which every new calibration has. One saved by
    /// version 0.2 or earlier may have five.
    public var needsPreciseCalibration: Bool {
        jumpTarget == .gaze || warpOnTouch || followInside || blinkScroll
    }

    /// Every feature that goes by where the user looks, on or off together.
    public var allEyeFeaturesOn: Bool {
        jumpTarget == .gaze && warpOnTouch && followInside && blinkScroll && sendWindowHotkey && focusWindowAfterJump
    }

    public mutating func turnOnAllEyeFeatures() {
        jumpTarget = .gaze
        warpOnTouch = true
        followInside = true
        blinkScroll = true
        sendWindowHotkey = true
        focusWindowAfterJump = true
    }

    /// A switch is on that controls other apps' windows.
    public var needsWindowControl: Bool { blinkScroll || sendWindowHotkey || focusWindowAfterJump }

    private enum CodingKeys: String, CodingKey {
        case enabled, cameraID, responsiveness, jumpTarget, showJumpHighlight
        case focusWindowAfterJump, ignoreLookingAway, mouseGrace, hotkeyEnabled
        case sensitivity, pauseOnBattery, checkForUpdates, learnFromMouse
        case warpOnTouch, followInside, blinkScroll, sendWindowHotkey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LookLeapSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        cameraID = (try? c.decodeIfPresent(String.self, forKey: .cameraID)) ?? d.cameraID
        responsiveness = (try? c.decodeIfPresent(Responsiveness.self, forKey: .responsiveness))
            ?? d.responsiveness
        jumpTarget = (try? c.decodeIfPresent(JumpTarget.self, forKey: .jumpTarget)) ?? d.jumpTarget
        showJumpHighlight = (try? c.decodeIfPresent(Bool.self, forKey: .showJumpHighlight))
            ?? d.showJumpHighlight
        focusWindowAfterJump = (try? c.decodeIfPresent(Bool.self, forKey: .focusWindowAfterJump))
            ?? d.focusWindowAfterJump
        ignoreLookingAway = (try? c.decodeIfPresent(Bool.self, forKey: .ignoreLookingAway))
            ?? d.ignoreLookingAway
        let grace = (try? c.decodeIfPresent(Double.self, forKey: .mouseGrace)) ?? d.mouseGrace
        mouseGrace = grace.isFinite ? min(max(grace, 0), 10) : d.mouseGrace
        hotkeyEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled)) ?? d.hotkeyEnabled
        sensitivity = (try? c.decodeIfPresent(Sensitivity.self, forKey: .sensitivity)) ?? d.sensitivity
        pauseOnBattery = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery)) ?? d.pauseOnBattery
        checkForUpdates = (try? c.decodeIfPresent(Bool.self, forKey: .checkForUpdates)) ?? d.checkForUpdates
        learnFromMouse = (try? c.decodeIfPresent(Bool.self, forKey: .learnFromMouse)) ?? d.learnFromMouse
        // Settings saved before these switches existed do not have the keys:
        // every one of them is then off.
        warpOnTouch = (try? c.decodeIfPresent(Bool.self, forKey: .warpOnTouch)) ?? d.warpOnTouch
        followInside = (try? c.decodeIfPresent(Bool.self, forKey: .followInside)) ?? d.followInside
        blinkScroll = (try? c.decodeIfPresent(Bool.self, forKey: .blinkScroll)) ?? d.blinkScroll
        sendWindowHotkey = (try? c.decodeIfPresent(Bool.self, forKey: .sendWindowHotkey)) ?? d.sendWindowHotkey
    }

    /// The switching rules these settings ask for.
    public var switchConfig: SwitchConfig {
        SwitchConfig(
            dwell: responsiveness.dwell,
            cooldown: 0.6,
            mouseGrace: mouseGrace,
            // Moving only the cursor while the user types is harmless (macOS and
            // Windows hide it then anyway). Moving keyboard focus is not.
            typingGrace: focusWindowAfterJump ? 2.0 : 0,
            gapTolerance: 0.25,
            minSeparation: sensitivity.minSeparation,
            respectLookAway: ignoreLookingAway
        )
    }
}
