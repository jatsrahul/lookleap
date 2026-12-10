import CoreGraphics
import Foundation

/// Turns the engine's fractions of a line into whole lines.
///
/// In scroll mode the engine asks for a little scrolling many times a second,
/// usually less than one line at a time. The system scrolls in whole lines,
/// so the fractions are saved up here until they make a line, and nothing is
/// lost or scrolled twice.
struct ScrollAccumulator: Equatable {
    /// One event never asks for more than this many lines; the system and
    /// most apps expect small numbers.
    static let mostLinesAtOnce = 10

    /// The part of a line that has been asked for and not yet scrolled.
    private(set) var carried = 0.0

    /// Adds what one step asks for (positive moves the page down). Returns
    /// the whole lines to scroll now, in the same direction; the rest is
    /// kept for the next step.
    mutating func add(_ lines: Double) -> Int {
        guard lines.isFinite else { return 0 }
        carried += lines
        let whole = carried.rounded(.towardZero)
        carried -= whole
        let most = Double(ScrollAccumulator.mostLinesAtOnce)
        return Int(min(max(whole, -most), most))
    }

    /// Forgets what was saved up (scroll mode has ended).
    mutating func reset() {
        carried = 0
    }
}

/// Posts scroll-wheel events, as a mouse wheel would send them. The system
/// delivers such an event to whatever is under the cursor, which is where
/// the user is reading. Posting needs the permission LookLeap calls "Window
/// control" (macOS: Accessibility); without it the system drops the event.
enum ScrollPoster {
    /// The wheel movement for scrolling the page `lines` lines down (negative:
    /// up). A wheel counts the other way round: turning it "up", a positive
    /// number, shows what is above.
    static func wheelDelta(forLines lines: Int) -> Int32 {
        Int32(-min(max(lines, -ScrollAccumulator.mostLinesAtOnce), ScrollAccumulator.mostLinesAtOnce))
    }

    /// Scrolls whatever is under the cursor by `lines` whole lines (positive
    /// moves the page down). Returns false when no event was posted.
    @discardableResult
    static func post(lines: Int) -> Bool {
        guard lines != 0 else { return false }
        // A new event carries the cursor's present position, so it goes to
        // the window the cursor is over.
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
            wheel1: wheelDelta(forLines: lines), wheel2: 0, wheel3: 0
        ) else { return false }
        event.post(tap: .cghidEventTap)
        return true
    }
}
