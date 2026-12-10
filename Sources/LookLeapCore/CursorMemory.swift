import Foundation

/// Where the cursor lands on the screen it jumps to.
public enum JumpTarget: String, Codable, CaseIterable, Sendable {
    /// Where the cursor last was on that screen, or the centre the first time.
    case lastPosition
    /// Always the centre of the screen.
    case center
    /// In the area of the screen the user is looking at ("land where I look").
    /// The place itself is worked out by `LookLeapAssistant`, which knows where
    /// on the display the measurements fall. Here the choice only has a name:
    /// whenever no estimate can be trusted the cursor lands as for `lastPosition`.
    case gaze
}

/// Remembers where the cursor last was on each screen, so that looking back at
/// a screen puts the cursor back where the user left it.
public struct CursorMemory: Sendable {
    private var last: [String: ScreenPoint] = [:]

    public init() {}

    /// Call on every tick with the current cursor position. Positions are kept
    /// relative to the screen, so they survive a rearrangement of the displays.
    public mutating func note(cursor: ScreenPoint, in layout: ScreenLayout) {
        guard let screen = layout.screens.first(where: { $0.frame.contains(cursor) }) else { return }
        let n = screen.frame.normalised(cursor)
        last[screen.id] = ScreenPoint(x: n.u, y: n.v)
    }

    public func landingPoint(on screen: ScreenInfo, mode: JumpTarget) -> ScreenPoint {
        switch mode {
        case .center:
            return screen.frame.center
        case .lastPosition, .gaze:
            guard let n = last[screen.id] else { return screen.frame.center }
            // Keep a few points away from the edge so the cursor is never
            // parked half off-screen or inside a hot corner.
            let exact = screen.frame.point(u: n.x, v: n.y)
            // Whole points: the round trip through 0...1 must not drift.
            let whole = ScreenPoint(x: exact.x.rounded(), y: exact.y.rounded())
            return screen.frame.clamped(whole, inset: 6)
        }
    }

    public mutating func forget() {
        last.removeAll()
    }
}
