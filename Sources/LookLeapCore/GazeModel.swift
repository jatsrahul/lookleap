import Foundation

/// A named subset of the features. Calibration tries each one and keeps the
/// subset that predicts held-back calibration dots best for this user, camera
/// and lighting.
public struct FeatureSet: Equatable, Sendable {
    public var name: String
    public var features: [GazeFeature]

    public init(name: String, features: [GazeFeature]) {
        self.name = name
        self.features = features
    }

    /// In order of preference when two sets score the same: head direction is
    /// the steadiest signal a webcam gives, eye position the noisiest.
    public static let candidates: [FeatureSet] = [
        FeatureSet(name: "head", features: [.yaw, .pitch, .noseX, .noseY]),
        FeatureSet(name: "head+eyes", features: [.yaw, .pitch, .noseX, .noseY, .eyeX, .eyeY]),
        FeatureSet(name: "pose", features: [.yaw, .pitch]),
        FeatureSet(name: "landmarks", features: [.noseX, .noseY]),
        FeatureSet(name: "pose+eyes", features: [.yaw, .pitch, .eyeX, .eyeY]),
        FeatureSet(name: "landmarks+eyes", features: [.noseX, .noseY, .eyeX, .eyeY]),
    ]
}

/// What "looking at this screen" looks like to the camera.
///
/// While the user looks from one edge of a screen to the other, each
/// measurement changes roughly in a straight line. So a screen is a flat patch
/// in measurement space: `origin` is what the camera sees for the top-left
/// corner, `alongU` what changes on the way to the right edge and `alongV` on
/// the way to the bottom edge. All three are fitted to the calibration dots of
/// that screen only, so nothing is assumed about how the displays are arranged
/// or where the camera sits.
public struct ScreenRegion: Codable, Equatable, Sendable {
    public var screenID: String
    public var origin: [Double]
    public var alongU: [Double]
    public var alongV: [Double]
    /// False when the screen had too few dots for a patch; `dots` is used instead.
    public var isPatch: Bool
    public var dots: [[Double]]
}

/// The answer for one camera frame.
public struct Classification: Equatable, Sendable {
    /// The screen the measurements are closest to.
    public var best: String
    /// Distance to that screen, in units of measurement noise. Close to zero
    /// while the user looks at it.
    public var bestDistance: Double
    public var second: String?
    public var secondDistance: Double
    /// How much nearer `best` is than the runner-up, in units of measurement
    /// noise. Small at the bezel between two screens.
    public var separation: Double
    /// True when the measurements lie on `best` or within a small margin of it.
    public var onScreen: Bool
    /// True when the measurements are far from every screen: the user is
    /// looking at a phone, the keyboard or someone else in the room.
    public var away: Bool

    public init(
        best: String, bestDistance: Double, second: String?, secondDistance: Double,
        separation: Double, onScreen: Bool, away: Bool
    ) {
        self.best = best
        self.bestDistance = bestDistance
        self.second = second
        self.secondDistance = secondDistance
        self.separation = separation
        self.onScreen = onScreen
        self.away = away
    }
}

/// Decides which screen a set of measurements belongs to.
public struct GazeModel: Codable, Equatable, Sendable {
    public var targets: [TargetStats]
    public var regions: [ScreenRegion]
    /// Raw values of the `GazeFeature` cases in use.
    public var activeFeatures: [Int]
    /// Measurement noise per feature, in `GazeFeature` order: how much each value
    /// wobbled while the user held still on a dot.
    public var scale: [Double]
    public var featureSetName: String
    /// Fallback size of a screen in noise units, for screens without a patch.
    public var typicalSpan: Double

    /// Lower bounds on the noise, in the feature's own unit. However still the
    /// user sat during calibration, a webcam is never steadier than this.
    static let absoluteFloor: [Double] = [0.02, 0.02, 0.02, 0.02, 0.02, 0.02]
    /// A frame counts as "on" a screen within this share of the screen's diagonal…
    static let onScreenFraction = 0.10
    /// …or within this many noise units, whichever is larger.
    static let onScreenMinimum = 3.0
    /// Beyond this share of the diagonal from every screen the user is looking away.
    static let awayFraction = 0.35
    static let awayMinimum = 6.0

    public var screenIDs: [String] { regions.map { $0.screenID } }

    // MARK: Fitting

    /// Builds a model from per-dot statistics. Returns nil when the dots do not
    /// cover at least two screens or no feature tells the dots apart.
    public static func fit(targets: [TargetStats], featureSet: FeatureSet) -> GazeModel? {
        var order: [String] = []
        for t in targets where !order.contains(t.screenID) { order.append(t.screenID) }
        guard order.count >= 2 else { return nil }

        let n = GazeFeature.count
        var scale = [Double](repeating: 1, count: n)
        var active: [Int] = []
        let degrees = targets.reduce(0) { $0 + max($1.count - 1, 0) }
        for i in 0..<n {
            var pooled = 0.0
            if degrees > 0 {
                for t in targets { pooled += Double(max(t.count - 1, 0)) * t.variance[i] }
                pooled /= Double(degrees)
            }
            let noise = pooled.squareRoot()
            let means = targets.map { $0.mean[i] }
            let range = (means.max() ?? 0) - (means.min() ?? 0)
            scale[i] = max(noise, absoluteFloor[i])
            // A feature whose dots differ by less than its own noise only adds noise.
            let carriesSignal = range > 1e-9 && range >= noise
            // A real measurement always wobbles a little. One that is exactly
            // constant on most dots while differing between dots is coming in
            // coarse steps (some detector versions report head pose that way)
            // and would put screen borders where the steps are.
            let frozen = targets.filter { $0.count > 1 && $0.variance[i] < 1e-12 }.count
            let comesInSteps = range > 1e-9 && frozen * 2 > targets.count
            if carriesSignal, !comesInSteps, featureSet.features.contains(where: { $0.rawValue == i }) {
                active.append(i)
            }
        }
        guard !active.isEmpty else { return nil }

        var regions: [ScreenRegion] = []
        for id in order {
            let dots = targets.filter { $0.screenID == id }
            regions.append(region(for: id, dots: dots))
        }
        var model = GazeModel(
            targets: targets, regions: regions, activeFeatures: active, scale: scale,
            featureSetName: featureSet.name, typicalSpan: 0
        )
        let spans = regions.filter { $0.isPatch }.map { model.span(of: $0) }
        if !spans.isEmpty {
            model.typicalSpan = median(spans)
        } else {
            // Dots only (one dot per screen): use the spacing between screens.
            var nearest: [Double] = []
            for (i, a) in targets.enumerated() {
                var best = Double.infinity
                for (j, b) in targets.enumerated() where i != j {
                    best = min(best, model.scaledDistance(a.mean, b.mean))
                }
                if best.isFinite { nearest.append(best) }
            }
            model.typicalSpan = median(nearest)
        }
        return model
    }

    /// Least-squares plane through the dots of one screen, feature by feature.
    private static func region(for id: String, dots: [TargetStats]) -> ScreenRegion {
        let n = GazeFeature.count
        let fallback = ScreenRegion(
            screenID: id, origin: [Double](repeating: 0, count: n),
            alongU: [Double](repeating: 0, count: n), alongV: [Double](repeating: 0, count: n),
            isPatch: false, dots: dots.map { $0.mean }
        )
        guard dots.count >= 3 else { return fallback }
        // Normal equations for value = a + b*u + c*v.
        var m = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
        for d in dots {
            let x = [1.0, d.u, d.v]
            for r in 0..<3 { for c in 0..<3 { m[r][c] += x[r] * x[c] } }
        }
        var origin = [Double](repeating: 0, count: n)
        var alongU = [Double](repeating: 0, count: n)
        var alongV = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var rhs = [0.0, 0.0, 0.0]
            for d in dots {
                rhs[0] += d.mean[i]
                rhs[1] += d.u * d.mean[i]
                rhs[2] += d.v * d.mean[i]
            }
            guard let solution = solve3(m, rhs) else { return fallback }
            origin[i] = solution[0]
            alongU[i] = solution[1]
            alongV[i] = solution[2]
        }
        return ScreenRegion(
            screenID: id, origin: origin, alongU: alongU, alongV: alongV,
            isPatch: true, dots: dots.map { $0.mean }
        )
    }

    // MARK: Distances

    func scaledDistance(_ a: [Double], _ b: [Double]) -> Double {
        var sum = 0.0
        for i in activeFeatures {
            let d = (a[i] - b[i]) / scale[i]
            sum += d * d
        }
        return sum.squareRoot()
    }

    /// The diagonal of a screen's patch, in noise units.
    func span(of region: ScreenRegion) -> Double {
        guard region.isPatch else { return typicalSpan }
        var plus = 0.0
        var minus = 0.0
        for i in activeFeatures {
            let u = region.alongU[i] / scale[i]
            let v = region.alongV[i] / scale[i]
            plus += (u + v) * (u + v)
            minus += (u - v) * (u - v)
        }
        return max(plus, minus).squareRoot()
    }

    /// How far from a screen, in noise units, a frame may lie and still count
    /// as "on" it.
    func onScreenLimit(of region: ScreenRegion) -> Double {
        max(GazeModel.onScreenFraction * span(of: region), GazeModel.onScreenMinimum)
    }

    /// What the camera is expected to measure while the user looks at
    /// position (u, v) of a screen, or nil for a screen without a patch.
    func expected(on region: ScreenRegion, u: Double, v: Double) -> [Double]? {
        guard region.isPatch else { return nil }
        return (0..<GazeFeature.count).map { region.origin[$0] + u * region.alongU[$0] + v * region.alongV[$0] }
    }

    /// Distance from the measurements to the nearest point of the screen, in
    /// noise units, and where on the screen (u, v in 0...1) that point is.
    func distance(_ features: [Double], to region: ScreenRegion) -> (distance: Double, u: Double, v: Double) {
        guard region.isPatch else {
            var best = Double.infinity
            for dot in region.dots { best = min(best, scaledDistance(features, dot)) }
            return (best, 0.5, 0.5)
        }
        // Minimise |g - bu*u - bv*v|^2 over the unit square.
        var gg = 0.0, gu = 0.0, gv = 0.0, suu = 0.0, svv = 0.0, suv = 0.0
        for i in activeFeatures {
            let g = (features[i] - region.origin[i]) / scale[i]
            let bu = region.alongU[i] / scale[i]
            let bv = region.alongV[i] / scale[i]
            gg += g * g
            gu += g * bu
            gv += g * bv
            suu += bu * bu
            svv += bv * bv
            suv += bu * bv
        }
        func cost(_ u: Double, _ v: Double) -> Double {
            gg - 2 * u * gu - 2 * v * gv + u * u * suu + 2 * u * v * suv + v * v * svv
        }
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }

        var best = (cost: Double.infinity, u: 0.5, v: 0.5)
        func consider(_ u: Double, _ v: Double) {
            let c = cost(u, v)
            if c < best.cost { best = (c, u, v) }
        }
        let det = suu * svv - suv * suv
        if det > 1e-9 * max(suu * svv, 1e-12) {
            let u = (gu * svv - gv * suv) / det
            let v = (gv * suu - gu * suv) / det
            if u >= 0, u <= 1, v >= 0, v <= 1 { consider(u, v) }
        }
        if !best.cost.isFinite {
            // The nearest point lies on an edge of the square.
            for u0 in [0.0, 1.0] {
                consider(u0, svv > 1e-12 ? clamp((gv - suv * u0) / svv) : 0.5)
            }
            for v0 in [0.0, 1.0] {
                consider(suu > 1e-12 ? clamp((gu - suv * v0) / suu) : 0.5, v0)
            }
        }
        return (max(best.cost, 0).squareRoot(), best.u, best.v)
    }

    /// Distance from `features` to every screen, in the order of `screenIDs`.
    public func distances(_ features: [Double]) -> [(screenID: String, distance: Double)] {
        regions.map { ($0.screenID, distance(features, to: $0).distance) }
    }

    public func classify(_ features: [Double]) -> Classification? {
        var ranked: [(region: ScreenRegion, distance: Double)] = regions.map {
            ($0, distance(features, to: $0).distance)
        }
        ranked.sort { $0.distance < $1.distance }
        guard let first = ranked.first, first.distance.isFinite else { return nil }
        let second = ranked.count > 1 ? ranked[1] : nil
        let d1 = first.distance
        let d2 = second?.distance ?? Double.infinity
        let size = span(of: first.region)
        let onScreen = d1 <= onScreenLimit(of: first.region)
        let away = d1 > max(GazeModel.awayFraction * size, GazeModel.awayMinimum)
        return Classification(
            best: first.region.screenID, bestDistance: d1,
            second: second?.region.screenID, secondDistance: d2,
            separation: d2 - d1, onScreen: onScreen, away: away
        )
    }
}

/// Solves a 3x3 linear system by Gaussian elimination with partial pivoting.
/// Returns nil when the system is singular (for example, dots on one line).
func solve3(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
    var a = matrix
    var b = rhs
    for column in 0..<3 {
        var pivot = column
        for row in (column + 1)..<3 where abs(a[row][column]) > abs(a[pivot][column]) {
            pivot = row
        }
        guard abs(a[pivot][column]) > 1e-9 else { return nil }
        a.swapAt(column, pivot)
        b.swapAt(column, pivot)
        for row in (column + 1)..<3 {
            let factor = a[row][column] / a[column][column]
            for k in column..<3 { a[row][k] -= factor * a[column][k] }
            b[row] -= factor * b[column]
        }
    }
    var x = [0.0, 0.0, 0.0]
    for row in stride(from: 2, through: 0, by: -1) {
        var sum = b[row]
        for k in (row + 1)..<3 { sum -= a[row][k] * x[k] }
        x[row] = sum / a[row][row]
    }
    return x
}

extension GazeModel {
    /// Fits a model to a finished calibration and grades it.
    ///
    /// Each candidate feature set is graded on dots it has not seen: one dot at
    /// a time is left out, the model is fitted to the others, and the camera
    /// frames recorded for the left-out dot are classified. A feature that does
    /// not change smoothly across a screen (a noisy pupil estimate, a pose that
    /// comes in coarse steps) predicts the left-out dots badly and loses. The
    /// winner is refitted on every dot. The grade is the winner's score, so it
    /// reflects places on the screens the model was not shown.
    public static func train(
        recorder: CalibrationRecorder
    ) -> Result<(model: GazeModel, quality: CalibrationQuality), CalibrationError> {
        let screens = Set(recorder.points.map { $0.screenID })
        guard screens.count >= 2 else { return .failure(.needsTwoScreens) }
        for index in recorder.points.indices where !recorder.hasEnough(forPoint: index) {
            return .failure(.notEnoughSamples(pointIndex: index))
        }
        let all: [TargetStats] = recorder.points.indices.compactMap { i in
            TargetStats.summarise(point: recorder.points[i], samples: recorder.samples[i])
        }
        guard all.count == recorder.points.count else { return .failure(.screensLookTheSame) }

        struct Score {
            var set: FeatureSet
            var accuracy: Double
            var perScreen: [String: Double]
            /// Mean of (distance to the nearest other screen - distance to the
            /// right screen) over the held-back frames, in noise units.
            var separation: Double
        }

        let dotsPerScreen = Dictionary(grouping: recorder.points, by: { $0.screenID }).mapValues { $0.count }
        let canLeaveOneOut = dotsPerScreen.values.allSatisfy { $0 >= 4 }

        func evaluate(_ set: FeatureSet) -> Score? {
            guard GazeModel.fit(targets: all, featureSet: set) != nil else { return nil }
            var right: [String: Int] = [:]
            var total: [String: Int] = [:]
            var separationSum = 0.0
            var count = 0
            for (i, point) in recorder.points.enumerated() {
                let model: GazeModel
                if canLeaveOneOut {
                    var others = all
                    others.remove(at: i)
                    guard let m = GazeModel.fit(targets: others, featureSet: set) else { return nil }
                    model = m
                } else {
                    // One dot per screen: nothing can be held back, so this
                    // only measures how far apart the screens are.
                    guard let m = GazeModel.fit(targets: all, featureSet: set) else { return nil }
                    model = m
                }
                for frame in recorder.samples[i] {
                    let ranked = model.distances(frame)
                    let own = ranked.first { $0.screenID == point.screenID }?.distance ?? .infinity
                    let other = ranked.filter { $0.screenID != point.screenID }
                        .map { $0.distance }.min() ?? .infinity
                    total[point.screenID, default: 0] += 1
                    if own < other { right[point.screenID, default: 0] += 1 }
                    if own.isFinite, other.isFinite { separationSum += other - own }
                    count += 1
                }
            }
            guard count > 0 else { return nil }
            let accuracy = Double(right.values.reduce(0, +)) / Double(count)
            var perScreen: [String: Double] = [:]
            for (id, t) in total { perScreen[id] = Double(right[id] ?? 0) / Double(t) }
            return Score(
                set: set, accuracy: accuracy, perScreen: perScreen,
                separation: separationSum / Double(count)
            )
        }

        // Candidates are tried in order of preference. A later one replaces
        // the current choice only if it is clearly more accurate, or about as
        // accurate while keeping the screens clearly further apart.
        var best: Score?
        for set in FeatureSet.candidates {
            guard let score = evaluate(set) else { continue }
            guard let current = best else {
                best = score
                continue
            }
            let moreAccurate = score.accuracy > current.accuracy + 0.005
            let asAccurate = score.accuracy >= current.accuracy - 0.005
            let furtherApart = score.separation > 1.10 * current.separation
            if moreAccurate || (asAccurate && furtherApart) { best = score }
        }
        guard let chosen = best, let model = GazeModel.fit(targets: all, featureSet: chosen.set) else {
            return .failure(.screensLookTheSame)
        }
        // The middle of each screen must sit clearly outside every other
        // screen, or every frame is a coin toss.
        for region in model.regions {
            let centre: [Double]
            if region.isPatch {
                centre = (0..<GazeFeature.count).map {
                    region.origin[$0] + 0.5 * region.alongU[$0] + 0.5 * region.alongV[$0]
                }
            } else {
                guard let dot = region.dots.first else { return .failure(.screensLookTheSame) }
                centre = dot
            }
            for other in model.regions where other.screenID != region.screenID {
                if model.distance(centre, to: other).distance < 3.0 {
                    return .failure(.screensLookTheSame)
                }
            }
        }
        let quality = CalibrationQuality(
            accuracy: chosen.accuracy, perScreen: chosen.perScreen, featureSet: chosen.set.name
        )
        return .success((model, quality))
    }
}

extension GazeModel {
    /// At most this many learned dots are kept per screen. A newer dot says
    /// more about how the user sits today than an older one, so the oldest go
    /// first. Calibration dots are never dropped.
    public static let learnedDotsPerScreen = 30

    /// The feature set the calibration chose, without the features it then
    /// left out for carrying no signal or coming in coarse steps. Fitting with
    /// this set after a dot was added uses exactly the features in use before:
    /// "comes in steps" is judged by the share of dots that never wobbled, and
    /// learned dots would water that share down until a measurement the
    /// calibration rejected crept back in.
    var fittedFeatureSet: FeatureSet {
        let chosen = FeatureSet.candidates.first { $0.name == featureSetName }?.features
            ?? GazeFeature.allCases
        return FeatureSet(
            name: featureSetName,
            features: chosen.filter { activeFeatures.contains($0.rawValue) }
        )
    }

    /// This model with one learned dot added for `screenID`: `mean` is what the
    /// camera measured while the user worked at position (u, v) of that screen.
    /// Returns nil when the dots can no longer be fitted; the caller then
    /// keeps the model it has.
    public func adding(learnedDot mean: [Double], screenID: String, u: Double, v: Double) -> GazeModel? {
        var all = targets
        all.append(TargetStats(
            screenID: screenID, u: u, v: v, mean: mean,
            // The dot is given the ordinary amount of wobble, and a count of
            // one keeps it out of the noise estimate, which stays what the
            // calibration measured.
            variance: scale.map { $0 * $0 }, count: 1, learned: true
        ))
        let learnedHere = all.indices.filter { all[$0].learned && all[$0].screenID == screenID }
        let surplus = learnedHere.count - GazeModel.learnedDotsPerScreen
        if surplus > 0 {
            // Dots are kept in the order they were learned, so the first are the oldest.
            for index in learnedHere.prefix(surplus).reversed() { all.remove(at: index) }
        }
        return GazeModel.fit(targets: all, featureSet: fittedFeatureSet)
    }
}
