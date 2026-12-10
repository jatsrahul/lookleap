import Foundation

/// One blink as the camera saw it: from the moment the eyes fell shut to the
/// moment they were open again.
struct Blink: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var duration: Double { end - start }
}

/// Finds blinks in the readings of how open the eyes are.
///
/// A reading means little by itself: eyes differ, the camera sits at
/// different heights, and the lids come down a good way whenever the eyes
/// look down. So every reading is compared with what "open" has been lately
/// for this person, and a blink is a fall well below that which is quick and
/// is over again within a second. Lids that come down slowly, or come down
/// and stay down, are eyes looking down, not a blink.
///
/// Readings arrive 20 or 30 times a second, and a blink lasts only a few of
/// them. To time it better than one frame allows, the moments at which the
/// readings crossed the "shut" and "open again" levels are worked out
/// between the two frames on either side of each crossing.
struct BlinkDetector: Sendable {
    /// The eyes count as shut below this share of their usual openness…
    static let closedLevel = 0.55
    /// …and as open again above this one. The gap between the two keeps a
    /// reading that hovers at one level from counting as many blinks.
    static let reopenedLevel = 0.65
    /// A reading at or above this share is an ordinary open eye.
    static let openLevel = 0.80
    /// A blink shuts the eyes in about a tenth of a second. A fall from open
    /// to shut that takes longer than this is the lids following the eyes
    /// downward.
    static let slowestClosing: TimeInterval = 0.20
    /// Eyes that stay shut longer than this are not blinking: they are looking
    /// down, or resting. What they read now becomes the new "usual".
    static let longestClosure: TimeInterval = 0.80
    /// A blink is only timed when the readings around and inside it are no
    /// further apart than this. Across a longer hole (glare on glasses, lost
    /// frames) nobody knows when the eyes shut or opened.
    static let longestUnknown: TimeInterval = 0.12
    /// How quickly "usual openness" follows readings above it…
    static let risingTime: TimeInterval = 0.5
    /// …and readings below it. Slower, so that the start of a blink does not
    /// pull it down, but quick enough to follow eyes that settle lower.
    static let fallingTime: TimeInterval = 2.0
    /// After this long without a reading the usual openness is taken afresh.
    static let staleAfter: TimeInterval = 5.0
    /// An ordinary blink is over within this time of the eyes falling shut.
    static let ordinaryBlink: TimeInterval = 0.4

    /// What open eyes have been reading lately.
    private var usual: Double?
    /// The previous reading, as a share of `usual`, and when it was taken.
    private var last: (time: TimeInterval, share: Double)?
    /// When an ordinary open eye was last seen.
    private var lastOpen: TimeInterval = -Double.infinity
    /// When the eyes fell shut, while they are shut.
    private var shutSince: TimeInterval?
    /// False once it is clear that the present closure cannot be timed as a blink.
    private var timed = false

    mutating func reset() {
        usual = nil
        last = nil
        lastOpen = -Double.infinity
        shutSince = nil
        timed = false
    }

    /// True while an ordinary blink may be going on: the eyes fell shut
    /// quickly, a moment ago. Frames taken then say little about where the
    /// user looks. Eyes that stay shut for longer are not treated as a blink
    /// here: they may simply be looking down, and that must go on being seen.
    func isBlinking(at time: TimeInterval) -> Bool {
        guard let since = shutSince, timed else { return false }
        return time - since <= BlinkDetector.ordinaryBlink
    }

    /// Takes one reading. Returns the blink that ended with it, if one did.
    /// A missing reading changes nothing: it neither starts nor ends anything.
    mutating func note(openness: Double?, at time: TimeInterval) -> Blink? {
        guard let value = openness, value.isFinite, value >= 0 else { return nil }
        if let previous = last, time <= previous.time { return nil }
        guard let level = usual, level > 0, let previous = last,
              time - previous.time <= BlinkDetector.staleAfter
        else {
            // The first reading, or the first after a long silence.
            usual = value
            last = (time, 1)
            lastOpen = value > 0 ? time : -Double.infinity
            shutSince = nil
            timed = false
            return nil
        }
        let share = value / level
        let gap = time - previous.time
        defer { last = (time, share) }

        guard let since = shutSince else {
            if share < BlinkDetector.closedLevel {
                // The eyes have fallen shut somewhere between the previous
                // reading and this one.
                let fallen = previous.share - share
                let part = fallen > 0 ? min(max((previous.share - BlinkDetector.closedLevel) / fallen, 0), 1) : 1
                let moment = previous.time + part * gap
                shutSince = moment
                timed = gap <= BlinkDetector.longestUnknown
                    && moment - lastOpen <= BlinkDetector.slowestClosing
            } else {
                follow(value, over: gap)
                if share >= BlinkDetector.openLevel { lastOpen = time }
            }
            return nil
        }

        if gap > BlinkDetector.longestUnknown { timed = false }
        if share >= BlinkDetector.reopenedLevel {
            // Open again, somewhere between the previous reading and this one.
            let risen = share - previous.share
            let part = risen > 0 ? min(max((BlinkDetector.reopenedLevel - previous.share) / risen, 0), 1) : 1
            let moment = previous.time + part * gap
            shutSince = nil
            if share >= BlinkDetector.openLevel { lastOpen = time }
            guard timed, moment - since <= BlinkDetector.longestClosure else { return nil }
            return Blink(start: since, end: moment)
        }
        if time - since > BlinkDetector.longestClosure {
            // Not a blink. Whatever the eyes are doing, this is how they are
            // now: let "usual" come down to it. Once it has, they count as
            // open again without a blink having been seen.
            timed = false
            follow(value, over: gap, within: BlinkDetector.risingTime)
        }
        return nil
    }

    /// Moves the usual openness towards a reading taken `gap` seconds after
    /// the one before.
    private mutating func follow(_ value: Double, over gap: TimeInterval, within time: TimeInterval? = nil) {
        guard let level = usual else { return }
        let memory = time ?? (value > level ? BlinkDetector.risingTime : BlinkDetector.fallingTime)
        usual = level + (value - level) * (gap / (memory + gap))
    }
}

/// Recognises the signal for scrolling: two deliberate blinks, one soon after
/// the other.
///
/// People blink some seventeen times a minute without meaning to, and now and
/// then twice in a row. A blink of its own accord is over quickly: the eyes
/// are shut for about a seventh of a second, and for more than a quarter of a
/// second only a few times in a hundred. So a deliberate blink is one in
/// which the eyes are held shut for a moment, a quarter of a second or more,
/// and the signal is two of those in a row. Two is what makes it safe: a
/// single long blink happens every minute or two, two in quick succession
/// almost never. One blink alone never does anything, however long.
///
/// The times below were chosen with ten simulated hours of ordinary blinking
/// (see AssistSimulationTests): a shorter "shortest blink" lets ordinary
/// pairs through several times an hour, a longer one asks the user to hold
/// their eyes shut uncomfortably long.
struct DoubleBlinkDetector: Sendable {
    /// A deliberate blink keeps the eyes shut at least this long, as the
    /// camera times it (from half shut to half open again). It can be no
    /// longer than `BlinkDetector.longestClosure`: beyond that the user is
    /// resting their eyes or looking down.
    static let shortestBlink: TimeInterval = 0.25
    /// The second blink must begin within this time of the end of the first.
    static let longestPause: TimeInterval = 0.70

    private var blinks = BlinkDetector()
    /// A deliberate blink that may turn out to be the first of two.
    private var first: Blink?

    mutating func reset() {
        blinks.reset()
        first = nil
    }

    func isBlinking(at time: TimeInterval) -> Bool {
        blinks.isBlinking(at: time)
    }

    /// Takes one reading of how open the eyes are (nil when unknown). True in
    /// the step in which the second of two deliberate blinks ended.
    mutating func note(openness: Double?, at time: TimeInterval) -> Bool {
        guard let blink = blinks.note(openness: openness, at: time) else { return false }
        guard blink.duration >= DoubleBlinkDetector.shortestBlink else {
            // An ordinary blink in between breaks the pattern.
            first = nil
            return false
        }
        if let earlier = first, blink.start - earlier.end <= DoubleBlinkDetector.longestPause {
            // Both blinks are used up: a third one starts a new pair.
            first = nil
            return true
        }
        first = blink
        return false
    }
}
