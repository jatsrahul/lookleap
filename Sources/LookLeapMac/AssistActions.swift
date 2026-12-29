import AppKit
import LookLeapCore

/// Carries out what one step of the assistant asks for: moves the cursor,
/// scrolls, shows and hides the scroll indicator. It also remembers when it
/// did so, because the system counts the app's own cursor moves and scroll
/// events as input, and the engine must be told only about the user's hands.
///
/// Kept apart from the coordinator so that it can be tested by itself: a
/// test hands it an output and looks at where the cursor went and what would
/// have been scrolled.
final class AssistActions {
    /// What one output led to.
    struct Done: Equatable {
        /// The cursor was moved to another display (the engine's jump).
        var jumped = false
        /// The cursor was brought to where the user looks, inside its display.
        var warped = false
        /// Whole lines this step added up to; positive moves the page down.
        var linesAsked = 0
        /// The lines of `linesAsked` that were handed to the system as a
        /// scroll event; 0 when nothing was posted.
        var linesPosted = 0
    }

    private let highlight = JumpHighlight()
    private let indicator = ScrollIndicator()
    /// False in tests that must not put windows on the screen.
    private let showsOverlays: Bool
    private var lines = ScrollAccumulator()
    /// When the app last moved the cursor and last posted a scroll event.
    private(set) var lastWarp: TimeInterval = -Double.infinity
    private(set) var lastOwnScroll: TimeInterval = -Double.infinity
    private var scrolling = false
    /// Whether scroll events may be posted, asked once when scroll mode starts.
    private var mayPost = false

    /// Hands whole lines to the system. A test puts its own closure here.
    var postScroll: (Int) -> Bool = { ScrollPoster.post(lines: $0) }
    /// Says whether the system lets this app post scroll events.
    var mayPostScroll: () -> Bool = { PermissionCenter.accessibilityGranted }

    init(showsOverlays: Bool = true) {
        self.showsOverlays = showsOverlays
    }

    /// True while the scroll indicator is on the screen.
    var isIndicatorVisible: Bool { indicator.isVisible }
    /// The scroll indicator's view while it is showing, for the automated run's picture.
    var indicatorView: NSView? { indicator.contentView }

    /// Does what `output` asks for.
    @discardableResult
    func apply(_ output: AssistOutput, settings: LookLeapSettings, layout: ScreenLayout) -> Done {
        var done = Done()
        if let jump = output.engine.jump {
            if CursorController.warp(to: jump.point) {
                lastWarp = AppInfo.now
                done.jumped = true
                if settings.showJumpHighlight, showsOverlays { highlight.flash(at: jump.point) }
                if settings.focusWindowAfterJump { WindowFocus.focusWindow(at: jump.point) }
            }
        } else if let point = output.warp {
            // The cursor appears where the user looks, inside the display it
            // is on. For the counters it is the app's own move, like a jump.
            if CursorController.warp(to: point) {
                lastWarp = AppInfo.now
                done.warped = true
                if settings.showJumpHighlight, showsOverlays { highlight.flash(at: point) }
            }
        }

        if output.scrolling {
            if !scrolling {
                scrolling = true
                lines.reset()
                // Without the permission the system drops posted events, so
                // none are posted; the pill and the panel say what is missing.
                mayPost = mayPostScroll()
            }
            let whole = lines.add(output.scrollLines)
            done.linesAsked = whole
            if whole != 0, mayPost, postScroll(whole) {
                lastOwnScroll = AppInfo.now
                done.linesPosted = whole
            }
            if showsOverlays {
                indicator.show(
                    mayPost ? PanelText.scrollPill : PanelText.scrollPillNotAllowed,
                    near: CursorController.location(), in: layout
                )
            }
        } else if scrolling {
            stopScrolling()
        }
        return done
    }

    /// Scroll mode is over, or nothing is being watched any more: the
    /// indicator goes and what was saved up of a line is forgotten.
    func stopScrolling() {
        scrolling = false
        lines.reset()
        indicator.hide()
    }

    /// Shows a short message near the cursor for a moment.
    func say(_ text: String, in layout: ScreenLayout) {
        guard showsOverlays, !scrolling else { return }
        indicator.say(text, near: CursorController.location(), in: layout)
    }

    /// What the user's hands are doing at the time of a frame, with the
    /// app's own cursor moves and scroll events left out (see `OwnInput`).
    func handActivity(at time: TimeInterval) -> HandActivity {
        let sinceOwnScroll = AppInfo.now - lastOwnScroll
        // The scroll counter is read from the devices alone only while one of
        // the app's own scroll events may still be the newest the system saw.
        let counters = CursorController.counters(withHardwareScroll: sinceOwnScroll < OwnInput.scrollHorizon)
        return OwnInput.activity(counters, sinceOwnWarp: time - lastWarp, sinceOwnScroll: sinceOwnScroll)
    }
}
