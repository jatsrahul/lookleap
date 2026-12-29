import Foundation
import LookLeapCore

/// How good or bad something in the control panel is; decides the colour of
/// the dot in front of it.
enum PanelLevel: Equatable {
    /// Green.
    case good
    /// Amber.
    case fair
    /// Red.
    case bad
    /// Grey: not in use.
    case idle
}

/// The wording of the control panel that depends on state. Kept apart from the
/// views so that the words can be checked by a test, and so that the Mac and
/// Windows panels can be compared line by line.
enum PanelText {
    static let notCalibrated = "Not calibrated for these displays"
    static let noJumps = "No jumps yet"
    static let edgeCaption = "Eager jumps sooner at the border between screens."

    /// "Calibration: Excellent, 99%"
    static func calibration(_ quality: CalibrationQuality) -> String {
        let percent = Int((quality.accuracy * 100).rounded())
        return "Calibration: \(quality.grade.rawValue.capitalized), \(percent)%"
    }

    static func level(of grade: CalibrationGrade) -> PanelLevel {
        switch grade {
        case .excellent, .good: return .good
        case .fair: return .fair
        case .poor: return .bad
        }
    }

    /// The short names on the speed control (the engine's own titles also
    /// carry the number, which the panel shows in the caption instead).
    static func title(of speed: Responsiveness) -> String {
        switch speed {
        case .instant: return "Instant"
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .relaxed: return "Relaxed"
        }
    }

    /// "A look must last 0.2 s before the cursor follows."
    static func speedCaption(_ speed: Responsiveness) -> String {
        "A look must last \(String(format: "%g", speed.dwell)) s before the cursor follows."
    }

    /// The engine's running totals: "12 jumps · 1 undone", or "No jumps yet".
    static func stats(jumps: Int, undone: Int) -> String {
        guard jumps > 0 else { return noJumps }
        return "\(jumps) \(jumps == 1 ? "jump" : "jumps") · \(undone) undone"
    }

    // MARK: Where the cursor lands

    static let landingLabel = "Cursor lands"

    /// The names on the three-way landing control.
    static func title(of landing: JumpTarget) -> String {
        switch landing {
        case .lastPosition: return "Last spot"
        case .center: return "Middle"
        case .gaze: return "Where I look"
        }
    }

    /// The line under the landing control, for the choice in force.
    static func landingCaption(_ landing: JumpTarget) -> String {
        switch landing {
        case .lastPosition:
            return "Back where you left it on that screen."
        case .center:
            return "Always the middle of the screen."
        case .gaze:
            return "In the part of the screen you are looking at. A camera cannot find the exact spot; "
                + "your hand does the last few centimetres."
        }
    }

    // MARK: The card "Eyes (beta)"

    static let eyesTitle = "Eyes (beta)"
    static let warpOnTouchTitle = "Bring the cursor to where I look when I touch the mouse"
    static let warpOnTouchCaption = "Inside one screen. The cursor stays still until your hand moves."
    static let followInsideTitle = "Follow my eyes inside a screen"
    static let followInsideCaption = "When your look rests somewhere new and your hands are off, the cursor goes "
        + "there. Turn your head a little: a webcam reads the head better than the eyes."
    static let blinkScrollTitle = "Scroll with my eyes"
    /// `taken` is true when another app owns the shortcut; the blink still works.
    static func blinkScrollCaption(shortcut: String, taken: Bool) -> String {
        "Double blink slowly" + (taken ? "" : ", or press \(shortcut)")
            + ", then look up or down. Do it again or touch the mouse to stop. Uses more battery."
            + (taken ? " The shortcut \(shortcut) is in use by another app." : "")
    }
    static let focusWindowTitle = "Also bring that window to the front"
    static let focusWindowCaption = "After a jump, the window under the cursor comes forward and takes the keyboard."
    static let allOnButton = "Turn on all eye features"
    static let sendWindowTitle = "Send window to the screen I'm facing"
    static let shortcutTaken = "The shortcut is in use by another app."
    static let needsFinerCalibration = "These are waiting for a new calibration."
    static let calibrateButton = "Calibrate…"
    static let needsWindowControl = "Needs the Window control permission"

    // MARK: Waiting for a new calibration

    static let heldBackStatus = "Eye features are waiting for a new calibration"
    static let heldBackTitle = "Your eye features need a new calibration"
    static let heldBackText = "This calibration was made with five dots per screen. Scrolling, landing where you "
        + "look and following your eyes need nine, so they cannot work yet. It takes about twenty seconds per screen."
    static let heldBackAlso = "Also turn on the other eye features"

    // MARK: Why "send window" did nothing

    static func sendWindow(_ outcome: WindowMover.Outcome) -> String? {
        switch outcome {
        case .moved: return nil
        case .notAllowed: return "LookLeap needs the Window control permission"
        case .noWindow: return "No window to send"
        case .alreadyThere: return "Already on the screen you're facing"
        case .refused: return "That window cannot be moved"
        }
    }
    static let facingUnknown = "Can't tell which screen you're facing"

    /// The line under "Send window": how to use it, or why it cannot be used.
    /// `taken` is true when the switch is on and another app owns the shortcut.
    static func sendWindowCaption(shortcut: String, taken: Bool) -> String {
        taken ? shortcutTaken : "Press \(shortcut)."
    }

    /// Whether the amber "needs a finer calibration" line belongs in the
    /// card: a switch is on that has to know where on a display the user
    /// looks, and the calibration in use (if any) has fewer than nine dots
    /// per display. "Send window" is not such a switch: it only needs to
    /// know which display, which five dots tell.
    static func asksForFinerCalibration(settings: LookLeapSettings, profile: CalibrationProfile?) -> Bool {
        settings.needsPreciseCalibration && !(profile?.isPrecise ?? false)
    }

    /// Whether the amber "needs the Window control permission" line belongs
    /// in the card: scrolling or sending windows is switched on and the
    /// permission is missing.
    static func asksForWindowControl(settings: LookLeapSettings, allowed: Bool) -> Bool {
        !allowed && settings.needsWindowControl
    }

    // MARK: While scrolling

    /// On the pill near the cursor.
    static let scrollPill = "Scrolling · double blink to stop"
    static let scrollPillNotAllowed = "Can't scroll: allow LookLeap under Window control"
    /// In the panel's header and the tooltip of the eye in the menu bar.
    static let scrollingStatus = "Scrolling with your eyes"

    // MARK: Live preview

    /// "Looking at: 62% across, 40% down (steady)"
    static func previewGaze(_ gaze: GazeEstimate?) -> String {
        guard let gaze = gaze else { return "Looking at: not known" }
        let across = Int((gaze.u * 100).rounded())
        let down = Int((gaze.v * 100).rounded())
        return "Looking at: \(across)% across, \(down)% down (\(gaze.steady ? "steady" : "moving"))"
    }

    /// "Eyes: open 0.28"
    static func previewEyes(_ openness: Double?) -> String {
        guard let openness = openness, openness.isFinite else { return "Eyes: not readable" }
        return String(format: "Eyes: open %.2f", openness)
    }

    /// "Scroll mode: on"
    static func previewScrollMode(_ on: Bool) -> String {
        "Scroll mode: " + (on ? "on" : "off")
    }
}
