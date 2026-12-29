import Foundation

/// What the app should do after one step of `LookLeapAssistant`.
public struct AssistOutput: Equatable, Sendable {
    /// The engine's answer, unchanged, except that `jump.point` is the place
    /// the user is looking at when "land where I look" applies.
    public var engine: EngineOutput
    /// Set when the cursor should appear here now, inside the display it is on.
    public var warp: ScreenPoint?
    /// Lines to scroll in this step. Positive moves the page down (reveals
    /// what is below), negative moves it up. A fraction of a line is normal.
    public var scrollLines: Double
    /// Scroll mode is on: show the indicator.
    public var scrolling: Bool
    /// Where on a display the user appears to be looking, when that can be
    /// trusted: for the live preview and for "send window".
    public var gaze: GazeEstimate?
    /// The display the user is clearly facing, if any.
    public var facingScreenID: String?
    /// How soon the next frame should be analysed.
    public var nextInterval: TimeInterval
    /// False while blinks have to be seen: a frame that looks like the one
    /// before may differ in nothing but the eyelids, so every frame must be
    /// analysed instead of answered from the last analysis.
    public var allowStillFrameReuse: Bool

    public init(
        engine: EngineOutput, warp: ScreenPoint? = nil, scrollLines: Double = 0, scrolling: Bool = false,
        gaze: GazeEstimate? = nil, facingScreenID: String? = nil, nextInterval: TimeInterval,
        allowStillFrameReuse: Bool = true
    ) {
        self.engine = engine
        self.warp = warp
        self.scrollLines = scrollLines
        self.scrolling = scrolling
        self.gaze = gaze
        self.facingScreenID = facingScreenID
        self.nextInterval = nextInterval
        self.allowStillFrameReuse = allowStillFrameReuse
    }
}

/// How often the assistant did something, for the panel.
public struct AssistStats: Codable, Equatable, Sendable {
    /// Jumps that landed where the user was looking.
    public var gazeLandings = 0
    /// Times the cursor was brought to the look when the hand reached for the mouse.
    public var warps = 0
    /// Times scroll mode was started.
    public var scrollSessions = 0
    /// Times the cursor followed the look to another place on its display.
    public var follows = 0

    public init() {}
}
