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
}
