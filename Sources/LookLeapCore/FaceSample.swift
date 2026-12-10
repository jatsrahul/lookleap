import Foundation

/// The measurements taken from one camera frame. The order of `GazeFeature` cases
/// is the order of `FaceSample.features`.
public enum GazeFeature: Int, CaseIterable, Codable, Sendable {
    /// Head rotation left/right as reported by the face detector, in radians.
    case yaw
    /// Head rotation up/down as reported by the face detector, in radians.
    case pitch
    /// Horizontal offset of the nose tip from the midpoint between the eyes,
    /// divided by the distance between the eyes. Changes with head yaw and is
    /// computed from landmarks only, so it does not depend on the detector's
    /// own pose estimate.
    case noseX
    /// Vertical offset of the nose tip from the midpoint between the eyes,
    /// divided by the distance between the eyes. Changes with head pitch.
    case noseY
    /// Horizontal position of the pupils inside the eye openings, averaged over
    /// both eyes and divided by eye width. Changes when only the eyes move.
    case eyeX
    /// Vertical position of the pupils inside the eye openings.
    case eyeY

    public static let count = GazeFeature.allCases.count
}

/// What the vision layer learned from one frame.
public struct FaceSample: Equatable, Sendable {
    /// Monotonic time of the frame, in seconds.
    public var time: TimeInterval
    /// One value per `GazeFeature`, in `GazeFeature` order.
    public var features: [Double]
    /// 0...1, how much the detector trusts this face.
    public var quality: Double
    /// Number of faces in the frame. The sample describes the largest one.
    public var faceCount: Int
    /// How open the eyes are: the height of the eye opening divided by its
    /// width, averaged over both eyes. Nil when the analyzer cannot tell
    /// (glare on glasses, an eye out of view). It is not one of the six
    /// features and plays no part in deciding which display is faced; only
    /// the blink detection of `LookLeapAssistant` reads it.
    public var eyeOpenness: Double?

    public init(
        time: TimeInterval, features: [Double], quality: Double = 1, faceCount: Int = 1,
        eyeOpenness: Double? = nil
    ) {
        precondition(features.count == GazeFeature.count, "features must have one value per GazeFeature")
        self.time = time
        self.features = features
        self.quality = quality
        self.faceCount = faceCount
        self.eyeOpenness = eyeOpenness
    }

    public subscript(_ f: GazeFeature) -> Double { features[f.rawValue] }

    /// True when every value is a usable number.
    public var isFinite: Bool { features.allSatisfy { $0.isFinite } }
}
