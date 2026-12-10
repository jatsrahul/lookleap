import Foundation
import LookLeapCore

/// The system's own counters of how long ago the hands last did something,
/// as they were read. No key or click content is in them, only times.
struct HandCounters: Equatable {
    /// Seconds since the pointer last moved (moved, or dragged with any button).
    var pointer: Double
    /// Seconds since the last scroll event of any origin. The system counts
    /// events an app posts here as well as those from a mouse or trackpad.
    var scroll: Double
    /// Seconds since the last scroll event that came from a device, or nil
    /// when that was not read.
    var hardwareScroll: Double?
    /// Seconds since a key was last pressed.
    var key: Double
    var buttonDown: Bool
}

/// Tells the user's hand from the app's own doing.
///
/// LookLeap moves the cursor and, in scroll mode, posts scroll events. The
/// system counts both as input, exactly as if a hand had done them. The
/// engine must not: it would take its own jump for the hand grabbing the
/// mouse, and its own scrolling for a touch that ends scroll mode at once.
/// So before the counters reach the engine, what the app itself just did is
/// taken out again. Only arithmetic lives here, so it can be tested with
/// made-up counters.
enum OwnInput {
    /// Two readings of "how long ago" count as the same event when they
    /// differ by less than this.
    static let tolerance = 0.12
    /// The app's own cursor move is looked for among the counters for this
    /// long after it happened.
    static let warpWindow = 2.0
    /// The device-only scroll counter is read for this long after the app's
    /// last scroll event; longer than any wait the engine applies to the mouse.
    static let scrollHorizon = 30.0

    /// What the hands are doing, with the app's own input left out.
    /// `sinceOwnWarp` and `sinceOwnScroll` are the seconds since the app last
    /// moved the cursor and last posted a scroll event (infinity for never).
    static func activity(
        _ counters: HandCounters, sinceOwnWarp: Double, sinceOwnScroll: Double
    ) -> HandActivity {
        // If the newest scroll event the system saw is the app's own, the
        // user's last scroll is what the devices alone report. A wheel that
        // turns while the app scrolls shows up there too, so the hand is
        // still noticed at once.
        var scroll = counters.scroll
        if let hardware = counters.hardwareScroll, abs(counters.scroll - sinceOwnScroll) < tolerance {
            scroll = hardware
        }
        var moved = min(counters.pointer, scroll)
        // If the last "mouse moved" the system saw is our own jump, the hand
        // has not touched the mouse.
        if sinceOwnWarp < warpWindow, abs(moved - sinceOwnWarp) < tolerance {
            moved = .infinity
        }
        return HandActivity(
            secondsSinceMouseMove: moved,
            secondsSinceKey: counters.key,
            mouseButtonDown: counters.buttonDown
        )
    }
}
