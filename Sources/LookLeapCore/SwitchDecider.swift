import Foundation

/// The rules that turn "the user seems to be looking at screen B" into at most
/// one cursor jump.
public struct SwitchConfig: Equatable, Sendable {
    /// The look has to last this long before the cursor moves.
    public var dwell: Double
    /// No second jump sooner than this after a jump.
    public var cooldown: Double
    /// No jump while the user moved the mouse this recently: the hand always wins.
    public var mouseGrace: Double
    /// No jump while the user typed this recently. 0 turns the rule off.
    public var typingGrace: Double
    /// Frames without a clear answer (a blink, a blurred frame) are tolerated
    /// for this long without restarting the dwell.
    public var gapTolerance: Double
    /// The looked-at screen has to be nearer than the runner-up by this many
    /// units of measurement noise (see `Classification.separation`), so that
    /// looking at the bezel between two screens does nothing.
    public var minSeparation: Double
    /// Ignore frames where the user looks away from every screen.
    public var respectLookAway: Bool

    public init(
        dwell: Double = 0.2, cooldown: Double = 0.6, mouseGrace: Double = 1.0,
        typingGrace: Double = 0, gapTolerance: Double = 0.25, minSeparation: Double = 1.5,
        respectLookAway: Bool = true
    ) {
        self.dwell = dwell
        self.cooldown = cooldown
        self.mouseGrace = mouseGrace
        self.typingGrace = typingGrace
        self.gapTolerance = gapTolerance
        self.minSeparation = minSeparation
        self.respectLookAway = respectLookAway
    }
}

/// What the user's hands are doing, as far as the operating system tells us.
public struct HandActivity: Equatable, Sendable {
    public var secondsSinceMouseMove: Double
    public var secondsSinceKey: Double
    public var mouseButtonDown: Bool

    public init(
        secondsSinceMouseMove: Double = .infinity,
        secondsSinceKey: Double = .infinity,
        mouseButtonDown: Bool = false
    ) {
        self.secondsSinceMouseMove = secondsSinceMouseMove
        self.secondsSinceKey = secondsSinceKey
        self.mouseButtonDown = mouseButtonDown
    }

    public static let idle = HandActivity()
}

/// Why the cursor is staying where it is.
public enum HoldReason: String, Equatable, Sendable {
    case noFace
    case lookingAway
    case uncertain
    case alreadyThere
    case dwelling
    case dragging
    case mouseInUse
    case typing
    case coolingDown
}

public enum Decision: Equatable, Sendable {
    case hold(HoldReason)
    case jump(to: String)
}

public struct SwitchDecider: Sendable {
    public var config: SwitchConfig

    private var candidate: String?
    private var candidateSince: TimeInterval = 0
    private var lastSupport: TimeInterval = 0
    private var lastJump: TimeInterval = -Double.infinity
    /// The screen the cursor was on before the last jump.
    private var lastLeft: String?

    public init(config: SwitchConfig = SwitchConfig()) {
        self.config = config
    }

    /// The screen the user appears to be turning to, if any.
    public var pendingScreen: String? { candidate }

    /// 0...1: how much of the dwell has elapsed for the pending screen.
    public func dwellProgress(now: TimeInterval) -> Double {
        guard candidate != nil else { return 0 }
        guard config.dwell > 0 else { return 1 }
        return min(max((now - candidateSince) / config.dwell, 0), 1)
    }

    public mutating func reset() {
        candidate = nil
    }

    private mutating func expireIfStale(_ now: TimeInterval) {
        if candidate != nil, now - lastSupport > config.gapTolerance {
            candidate = nil
        }
    }

    /// Feeds one frame. `classification` is nil when no face was found.
    public mutating func step(
        now: TimeInterval,
        classification: Classification?,
        cursorScreenID: String?,
        activity: HandActivity
    ) -> Decision {
        guard let c = classification else {
            expireIfStale(now)
            return .hold(.noFace)
        }
        if config.respectLookAway, c.away {
            expireIfStale(now)
            return .hold(.lookingAway)
        }
        guard c.onScreen, c.separation >= config.minSeparation else {
            expireIfStale(now)
            return .hold(.uncertain)
        }
        if c.best == cursorScreenID {
            candidate = nil
            return .hold(.alreadyThere)
        }
        if candidate != c.best {
            candidate = c.best
            candidateSince = now
        }
        lastSupport = now
        if now - candidateSince < config.dwell {
            return .hold(.dwelling)
        }
        // The look is deliberate. The remaining rules keep the pending screen,
        // so the jump happens as soon as the hands are out of the way.
        if activity.mouseButtonDown { return .hold(.dragging) }
        if activity.secondsSinceMouseMove < config.mouseGrace { return .hold(.mouseInUse) }
        if config.typingGrace > 0, activity.secondsSinceKey < config.typingGrace {
            return .hold(.typing)
        }
        // The cooldown stops ping-pong between two screens. Carrying on to a
        // third screen (a head turn that swept across the middle one) is not
        // ping-pong and is not delayed.
        if c.best == lastLeft, now - lastJump < config.cooldown { return .hold(.coolingDown) }
        lastJump = now
        lastLeft = cursorScreenID
        candidate = nil
        return .jump(to: c.best)
    }
}
