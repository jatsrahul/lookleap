import Foundation

/// How many dots a calibration shows on every display.
public enum CalibrationDetail: String, CaseIterable, Sendable {
    /// One dot per display: enough to tell the displays apart, nothing more.
    case quick
    /// Five dots per display: what telling "which display" needs.
    case standard
    /// Nine dots per display, a 3 x 3 grid: what "where on the display" needs.
    case precise
}

extension CalibrationPlan {
    /// The nine dots of the finer calibration: the five standard dots in
    /// their usual order (centre first, then the corners), then the middle of
    /// each edge. A corner dot says what the camera sees for one corner; the
    /// edge dots add a second and third reading of every row and column, so
    /// one unsteady dot spoils the fit of a display far less than it does
    /// with five.
    public static let preciseOffsets: [(u: Double, v: Double)] = [
        (0.5, 0.5), (0.15, 0.2), (0.85, 0.2), (0.85, 0.8), (0.15, 0.8),
        (0.5, 0.2), (0.85, 0.5), (0.5, 0.8), (0.15, 0.5),
    ]

    /// The offsets within one display for each level of detail.
    public static func offsets(for detail: CalibrationDetail) -> [(u: Double, v: Double)] {
        switch detail {
        case .quick: return [standardOffsets[0]]
        case .standard: return standardOffsets
        case .precise: return preciseOffsets
        }
    }

    /// The dots for a layout at the asked level of detail. `.standard` and
    /// `.quick` give exactly the dots of `points(for:quick:)`, in the same
    /// order, so a calibration with five dots is what it always was.
    public static func points(for layout: ScreenLayout, detail: CalibrationDetail) -> [CalibrationPoint] {
        let chosen = offsets(for: detail)
        // Left-to-right, then top-to-bottom, so the dots walk across the desk.
        let ordered = layout.screens.sorted {
            ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y)
        }
        return ordered.flatMap { screen in
            chosen.map { CalibrationPoint(screenID: screen.id, u: $0.u, v: $0.v) }
        }
    }
}

extension CalibrationProfile {
    /// The fewest calibration dots per display for a profile to count as precise.
    public static let preciseDotsPerScreen = 9

    /// True when every display was calibrated with at least nine dots. Dots
    /// the engine learned from the mouse do not count: they say which display
    /// the user worked on, not which spot of it the user looked at.
    public var isPrecise: Bool {
        guard !model.regions.isEmpty else { return false }
        for region in model.regions {
            var shown = 0
            for target in model.targets where target.screenID == region.screenID && !target.learned {
                shown += 1
            }
            if shown < CalibrationProfile.preciseDotsPerScreen { return false }
        }
        return true
    }
}
