import Foundation

/// Where on a display the user appears to be looking.
///
/// This is an area, not a spot. The measurements say how the head (and, when
/// the calibration found them useful, the eyes) are turned, and the
/// calibration says what that looked like for nine known places on the
/// display. A webcam cannot do better than a few centimetres at arm's length,
/// so the estimate is good for "the right part of the screen" and no more.
public struct GazeEstimate: Equatable, Sendable {
    public var screenID: String
    /// In the layout's coordinates, whole points, a few points inside the display.
    public var point: ScreenPoint
    /// 0...1 across the display, left to right.
    public var u: Double
    /// 0...1 down the display, top to bottom.
    public var v: Double
    /// True when the look has stayed within a small radius long enough to act
    /// on. While it is false the user is still on the way somewhere.
    public var steady: Bool

    public init(screenID: String, point: ScreenPoint, u: Double, v: Double, steady: Bool) {
        self.screenID = screenID
        self.point = point
        self.u = u
        self.v = v
        self.steady = steady
    }
}

/// What the estimator has to say after one step.
struct GazeReading: Equatable, Sendable {
    var estimate: GazeEstimate
    /// True when the estimate was measured in this step. False when this step
    /// had nothing to measure (a blink, a lost frame, a face at the border
    /// between two displays) and the estimate is the last one, kept for a moment.
    var fresh: Bool
    /// How far down the display the look is, smoothed for scrolling. Unlike
    /// `estimate.v` it may lie above 0 or below 1: someone who starts
    /// scrolling while reading the last line must still be able to look lower.
    var height: Double
}

extension GazeModel {
    /// How far down a display's patch the measurements fall when the answer is
    /// free to lie beyond the top or the bottom edge (below 0 or above 1).
    /// `distance(_:to:)` answers the same question but stops at the edges.
    /// Nil for a display without a patch, or one whose patch is so thin that
    /// across and down cannot be told apart.
    func freeHeight(_ features: [Double], on region: ScreenRegion) -> Double? {
        guard region.isPatch else { return nil }
        // The same least-squares problem as in `distance(_:to:)`, solved
        // without the limits of the unit square.
        var gu = 0.0, gv = 0.0, suu = 0.0, svv = 0.0, suv = 0.0
        for i in activeFeatures {
            let g = (features[i] - region.origin[i]) / scale[i]
            let bu = region.alongU[i] / scale[i]
            let bv = region.alongV[i] / scale[i]
            gu += g * bu
            gv += g * bv
            suu += bu * bu
            svv += bv * bv
            suv += bu * bv
        }
        let det = suu * svv - suv * suv
        guard det > 1e-9 * max(suu * svv, 1e-12) else { return nil }
        return (gv * suu - gu * suv) / det
    }
}

extension GazeModel {
    /// How different the camera's measurements are for two places on one
    /// display, in units of measurement noise. A display that fills little
    /// of what the camera can tell apart (a small or distant one) gives small
    /// numbers even for places far apart on it. Nil for a display without a patch.
    func noiseUnits(
        between a: (u: Double, v: Double), and b: (u: Double, v: Double), on region: ScreenRegion
    ) -> Double? {
        guard region.isPatch else { return nil }
        var sum = 0.0
        for i in activeFeatures {
            let d = ((a.u - b.u) * region.alongU[i] + (a.v - b.v) * region.alongV[i]) / scale[i]
            sum += d * d
        }
        return sum.squareRoot()
    }
}

/// Turns measurements into a `GazeEstimate`, step by step.
///
/// Three things happen here. The measurements are smoothed the way the engine
/// smooths them, so that a resting head gives a resting estimate. The model
/// then says where on the faced display they fall. And the places are watched
/// over time: while they stay within a small radius the user is looking at
/// one place, and the average of that stretch is both calmer and closer to
/// the truth than any single frame.
struct GazeEstimator: Sendable {
    /// A look counts as resting on one place while the estimates stay within
    /// this distance of their running average, as a share of the display's
    /// width. Wide enough for the wobble of a webcam, narrow enough that a
    /// look to another part of the display starts a new stretch.
    static let steadyRadius = 0.12
    /// The stretch must have lasted this long…
    static let steadyTime: TimeInterval = 0.35
    /// …and hold at least this many measurements, before it is acted on.
    static let steadySamples = 3
    /// Within a stretch the average leans towards the last third of a second,
    /// so that it follows a head that is still settling.
    static let steadyMemory: TimeInterval = 0.3
    /// Steps with nothing to measure are bridged for this long with the last
    /// estimate; the engine gives a blink the same quarter of a second.
    static let gapTolerance: TimeInterval = 0.25
    /// The estimate keeps this many points away from the edges of the
    /// display, as a remembered cursor position does.
    static let edgeInset = 6.0
    /// How quickly the height used for scrolling follows the look.
    static let heightMemory: TimeInterval = 0.25
    /// After this long without a measurement the smoothed height starts afresh.
    static let heightStale: TimeInterval = 1.0

    /// A stretch of looking at one place: the running average of the places
    /// measured, since when, and how many measurements went into it.
    private struct Stretch: Sendable {
        var screenID: String
        var u: Double
        var v: Double
        var since: TimeInterval
        var last: TimeInterval
        var count: Int

        init(screenID: String, u: Double, v: Double, at now: TimeInterval) {
            self.screenID = screenID
            self.u = u
            self.v = v
            since = now
            last = now
            count = 1
        }

        /// True when (u, v) lies within the steady radius of the average.
        /// `tall` is the display's height divided by its width, so that the
        /// radius is a circle on the display and not an ellipse.
        func holds(u: Double, v: Double, tall: Double) -> Bool {
            let du = u - self.u
            let dv = (v - self.v) * tall
            return (du * du + dv * dv).squareRoot() <= GazeEstimator.steadyRadius
        }

        mutating func add(u: Double, v: Double, at now: TimeInterval) {
            count += 1
            let dt = max(now - last, 0)
            // A plain average over the first few measurements, then one that
            // slowly forgets.
            let share = max(1 / Double(count), dt / (GazeEstimator.steadyMemory + dt))
            self.u += (u - self.u) * share
            self.v += (v - self.v) * share
            last = now
        }
    }

    private var smoother = FeatureSmoother()
    /// The stretch of looking at one place that is going on now.
    private var stretch: Stretch?
    /// One measurement that fell outside the stretch. It may be a stray
    /// frame, or the first of a look at a new place: the next measurement
    /// tells which.
    private var rival: Stretch?
    private var height: (screenID: String, value: Double, at: TimeInterval)?
    /// The last estimate that was measured, and when.
    private var kept: (reading: GazeReading, at: TimeInterval)?

    mutating func reset() {
        smoother.reset()
        stretch = nil
        rival = nil
        height = nil
        kept = nil
    }

    /// First half of a step: the frame's measurements, smoothed. Kept apart
    /// from `place` because the measurements may have to be corrected (a
    /// learned shift of the whole desk) between smoothing and placing.
    mutating func smooth(_ features: [Double], at time: TimeInterval) -> [Double] {
        smoother.smooth(features, at: time)
    }

    /// Second half of a step with a usable frame: where `measurements` fall on
    /// the display `screenID`, which the user is clearly facing.
    mutating func place(
        _ measurements: [Double], on screenID: String, model: GazeModel, layout: ScreenLayout, now: TimeInterval
    ) -> GazeReading? {
        guard let region = model.regions.first(where: { $0.screenID == screenID }), region.isPatch,
              let screen = layout.screen(withID: screenID), screen.frame.width > 0, screen.frame.height > 0
        else { return nothing(now: now) }

        let found = model.distance(measurements, to: region)
        var u = found.u
        var v = found.v

        // Is this the place the user was already looking at?
        var steady = false
        let tall = screen.frame.height / screen.frame.width
        if var current = stretch, current.screenID == screenID {
            if current.holds(u: u, v: v, tall: tall) {
                current.add(u: u, v: v, at: now)
                stretch = current
                rival = nil
                steady = current.count >= GazeEstimator.steadySamples
                    && now - current.since >= GazeEstimator.steadyTime
                if steady {
                    // The average of the stretch is calmer than any one frame.
                    u = current.u
                    v = current.v
                }
            } else if var second = rival, second.screenID == screenID, second.holds(u: u, v: v, tall: tall) {
                // Two measurements in a row at a new place: the look has moved.
                second.add(u: u, v: v, at: now)
                stretch = second
                rival = nil
            } else {
                // One measurement elsewhere does not end the stretch, but
                // while it is unexplained the look does not count as steady.
                rival = Stretch(screenID: screenID, u: u, v: v, at: now)
            }
        } else {
            stretch = Stretch(screenID: screenID, u: u, v: v, at: now)
            rival = nil
        }

        // Whole points, a little inside the display, like a remembered cursor position.
        let exact = screen.frame.point(u: u, v: v)
        let whole = ScreenPoint(x: exact.x.rounded(), y: exact.y.rounded())
        let point = screen.frame.clamped(whole, inset: GazeEstimator.edgeInset)

        let free = model.freeHeight(measurements, on: region) ?? found.v
        if var smoothed = height, smoothed.screenID == screenID, now - smoothed.at <= GazeEstimator.heightStale {
            let dt = max(now - smoothed.at, 0)
            smoothed.value += (free - smoothed.value) * (dt / (GazeEstimator.heightMemory + dt))
            smoothed.at = now
            height = smoothed
        } else {
            height = (screenID, free, now)
        }

        let reading = GazeReading(
            estimate: GazeEstimate(screenID: screenID, point: point, u: u, v: v, steady: steady),
            fresh: true, height: height?.value ?? free
        )
        kept = (reading, now)
        return reading
    }

    /// The user has turned away from the displays: nothing that was known
    /// about where they looked holds any longer.
    mutating func forgetLook() {
        stretch = nil
        rival = nil
        height = nil
        kept = nil
    }

    /// A step with nothing to measure: the last estimate for a short while,
    /// then nothing.
    mutating func nothing(now: TimeInterval) -> GazeReading? {
        guard let last = kept, now - last.at <= GazeEstimator.gapTolerance else {
            // Too long ago to stand for where the user looks now.
            kept = nil
            stretch = nil
            rival = nil
            return nil
        }
        var reading = last.reading
        reading.fresh = false
        return reading
    }
}
