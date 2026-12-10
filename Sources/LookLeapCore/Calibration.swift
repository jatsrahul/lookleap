import Foundation

/// One dot the user is asked to look at during calibration.
public struct CalibrationPoint: Codable, Equatable, Hashable, Sendable {
    public var screenID: String
    /// Normalised position on that screen: (0, 0) top-left, (1, 1) bottom-right.
    public var u: Double
    public var v: Double

    public init(screenID: String, u: Double, v: Double) {
        self.screenID = screenID
        self.u = u
        self.v = v
    }
}

public enum CalibrationPlan {
    /// Centre first (the easiest dot to find), then the four corners, inset so
    /// the dot is fully visible and so the midpoint between the nearest dots of
    /// two neighbouring screens falls on the bezel between them.
    public static let standardOffsets: [(u: Double, v: Double)] = [
        (0.5, 0.5), (0.15, 0.2), (0.85, 0.2), (0.85, 0.8), (0.15, 0.8),
    ]

    /// The dots for a layout. `quick` uses one dot per screen.
    public static func points(for layout: ScreenLayout, quick: Bool = false) -> [CalibrationPoint] {
        let offsets = quick ? [standardOffsets[0]] : standardOffsets
        // Left-to-right, then top-to-bottom, so the dots walk across the desk.
        let ordered = layout.screens.sorted {
            ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y)
        }
        return ordered.flatMap { screen in
            offsets.map { CalibrationPoint(screenID: screen.id, u: $0.u, v: $0.v) }
        }
    }
}

/// What the camera measured while the user looked at one calibration dot.
public struct TargetStats: Codable, Equatable, Sendable {
    public var screenID: String
    public var u: Double
    public var v: Double
    public var mean: [Double]
    public var variance: [Double]
    public var count: Int
    /// False for a dot the user was shown during calibration. True for a dot
    /// the engine added later, when the user carried the cursor to a display
    /// by hand and went on working there (see `LookLeapEngine`).
    public var learned: Bool

    public init(
        screenID: String, u: Double, v: Double, mean: [Double], variance: [Double], count: Int,
        learned: Bool = false
    ) {
        self.screenID = screenID
        self.u = u
        self.v = v
        self.mean = mean
        self.variance = variance
        self.count = count
        self.learned = learned
    }

    private enum CodingKeys: String, CodingKey {
        case screenID, u, v, mean, variance, count, learned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screenID = try c.decode(String.self, forKey: .screenID)
        u = try c.decode(Double.self, forKey: .u)
        v = try c.decode(Double.self, forKey: .v)
        mean = try c.decode([Double].self, forKey: .mean)
        variance = try c.decode([Double].self, forKey: .variance)
        count = try c.decode(Int.self, forKey: .count)
        // Profiles saved before learned dots existed do not have this key.
        // Every dot in them came from a calibration.
        learned = (try? c.decodeIfPresent(Bool.self, forKey: .learned)) ?? false
    }

    /// Mean and variance of `samples`, ignoring samples that sit far from the
    /// median (a blink, a glance away, one bad detection).
    public static func summarise(point: CalibrationPoint, samples: [[Double]]) -> TargetStats? {
        guard let first = samples.first else { return nil }
        let n = first.count
        var kept = samples
        if samples.count >= 8 {
            var medians = [Double](repeating: 0, count: n)
            var spreads = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let column = samples.map { $0[i] }
                let m = median(column)
                medians[i] = m
                // 1.4826 x MAD estimates the standard deviation of a normal sample.
                spreads[i] = 1.4826 * median(column.map { abs($0 - m) })
            }
            let filtered = samples.filter { s in
                for i in 0..<n where abs(s[i] - medians[i]) > 4 * spreads[i] + 1e-9 {
                    return false
                }
                return true
            }
            // Never let the trimming throw away most of the evidence.
            if filtered.count >= max(4, samples.count / 2) { kept = filtered }
        }
        var mean = [Double](repeating: 0, count: n)
        for s in kept { for i in 0..<n { mean[i] += s[i] } }
        for i in 0..<n { mean[i] /= Double(kept.count) }
        var variance = [Double](repeating: 0, count: n)
        if kept.count > 1 {
            for s in kept { for i in 0..<n { variance[i] += (s[i] - mean[i]) * (s[i] - mean[i]) } }
            for i in 0..<n { variance[i] /= Double(kept.count - 1) }
        }
        return TargetStats(
            screenID: point.screenID, u: point.u, v: point.v,
            mean: mean, variance: variance, count: kept.count
        )
    }
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
}

/// Gathers camera samples dot by dot while the calibration screen is shown.
public struct CalibrationRecorder: Sendable {
    public let points: [CalibrationPoint]
    public private(set) var samples: [[[Double]]]

    /// Fewer usable frames than this for a dot means the dot has to be repeated.
    public static let minimumSamplesPerPoint = 6

    public init(points: [CalibrationPoint]) {
        self.points = points
        self.samples = Array(repeating: [], count: points.count)
    }

    public mutating func add(_ sample: FaceSample, toPoint index: Int) {
        guard points.indices.contains(index), sample.isFinite else { return }
        samples[index].append(sample.features)
    }

    public mutating func clear(point index: Int) {
        guard points.indices.contains(index) else { return }
        samples[index].removeAll()
    }

    public func count(forPoint index: Int) -> Int {
        points.indices.contains(index) ? samples[index].count : 0
    }

    public func hasEnough(forPoint index: Int) -> Bool {
        count(forPoint: index) >= CalibrationRecorder.minimumSamplesPerPoint
    }

    /// True once every dot has enough samples.
    public var isComplete: Bool {
        points.indices.allSatisfy { hasEnough(forPoint: $0) }
    }
}

public enum CalibrationGrade: String, Codable, Sendable {
    case excellent, good, fair, poor

    public init(accuracy: Double) {
        switch accuracy {
        case 0.97...: self = .excellent
        case 0.90..<0.97: self = .good
        case 0.75..<0.90: self = .fair
        default: self = .poor
        }
    }
}

/// How well the calibration separates the screens, measured on camera frames
/// that were held back while the model was fitted.
public struct CalibrationQuality: Codable, Equatable, Sendable {
    public var accuracy: Double
    public var perScreen: [String: Double]
    public var grade: CalibrationGrade
    public var featureSet: String

    public init(accuracy: Double, perScreen: [String: Double], featureSet: String) {
        self.accuracy = accuracy
        self.perScreen = perScreen
        self.grade = CalibrationGrade(accuracy: accuracy)
        self.featureSet = featureSet
    }
}

/// A saved calibration. It is valid for one display arrangement and one camera.
public struct CalibrationProfile: Codable, Equatable, Sendable {
    public var version: Int
    public var layoutSignature: String
    public var cameraID: String
    public var createdAt: Date
    public var model: GazeModel
    public var quality: CalibrationQuality
    /// What the engine has learned from the mouse since this calibration was
    /// made (see `LookLeapEngine`): by how much the camera's measurements
    /// have moved, one value per `GazeFeature`, because the user now sits
    /// differently. The engine takes it off the measurements before it asks
    /// the model which display they belong to. Nil when nothing was learned,
    /// which is how every calibration starts, and the key is then left out of
    /// the file: profiles saved before this existed read as nil.
    public var learnedShift: [Double]?

    public init(
        layoutSignature: String, cameraID: String, createdAt: Date,
        model: GazeModel, quality: CalibrationQuality
    ) {
        self.version = 1
        self.layoutSignature = layoutSignature
        self.cameraID = cameraID
        self.createdAt = createdAt
        self.model = model
        self.quality = quality
    }

    /// The key under which a profile is stored.
    public static func key(layoutSignature: String, cameraID: String) -> String {
        "\(cameraID)#\(layoutSignature)"
    }

    public var key: String {
        CalibrationProfile.key(layoutSignature: layoutSignature, cameraID: cameraID)
    }
}

public enum CalibrationError: Error, Equatable, CustomStringConvertible {
    case needsTwoScreens
    case notEnoughSamples(pointIndex: Int)
    case screensLookTheSame

    public var description: String {
        switch self {
        case .needsTwoScreens:
            return "Calibration needs at least two displays."
        case .notEnoughSamples(let index):
            return "The camera could not see your face clearly for dot \(index + 1)."
        case .screensLookTheSame:
            return "The camera saw no difference between looking at one display and another. "
                + "Check that the camera can see your whole face, then try again."
        }
    }
}
