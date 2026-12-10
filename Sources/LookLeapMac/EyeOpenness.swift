import Foundation

/// How open an eye is, worked out from the outline of its opening.
///
/// The face analysis gives the outline of each eye as a handful of points
/// round the opening. Open, the outline is an almond; shut, it is nearly a
/// line. The measure is the height of the opening divided by its width, so it
/// does not depend on how near the camera the face is. Only arithmetic lives
/// here, on plain numbers, so that it can be checked without a camera.
enum EyeOpenness {
    /// One point of an outline in picture coordinates: pixels, the same unit
    /// across and down, so that a tilted head does not distort the measure.
    struct Point: Equatable {
        var x: Double
        var y: Double
    }

    /// Fewer points than this cannot show both lids.
    static let minimumPoints = 4
    /// An eye narrower than this many pixels is too small to measure.
    static let minimumWidth = 2.0

    /// The height of one eye's opening divided by its width, or nil when the
    /// outline cannot be measured.
    ///
    /// The eye line runs through the two corners of the eye, which are the
    /// two points of the outline furthest apart. The width is their distance;
    /// the height is how far the outline reaches across that line, from the
    /// highest point of the upper lid to the lowest of the lower lid. Using
    /// the eye's own line, and not the line from one eye to the other, keeps
    /// the slant most eyes have from being counted as height: a shut eye
    /// then reads close to zero.
    static func ratio(outline: [Point]) -> Double? {
        guard outline.count >= minimumPoints else { return nil }
        for point in outline where !(point.x.isFinite && point.y.isFinite) { return nil }

        // The two corners: the pair of points furthest apart.
        var first = 0
        var second = 0
        var widest = 0.0
        for i in 0..<outline.count {
            for j in (i + 1)..<outline.count {
                let dx = outline[j].x - outline[i].x
                let dy = outline[j].y - outline[i].y
                let distance = (dx * dx + dy * dy).squareRoot()
                if distance > widest {
                    widest = distance
                    first = i
                    second = j
                }
            }
        }
        guard widest >= minimumWidth else { return nil }

        // A unit vector across the eye line, and how far each point of the
        // outline lies to either side of the line.
        let alongX = (outline[second].x - outline[first].x) / widest
        let alongY = (outline[second].y - outline[first].y) / widest
        let acrossX = -alongY
        let acrossY = alongX
        var highest = 0.0
        var lowest = 0.0
        for point in outline {
            let offset = (point.x - outline[first].x) * acrossX + (point.y - outline[first].y) * acrossY
            highest = max(highest, offset)
            lowest = min(lowest, offset)
        }
        let ratio = (highest - lowest) / widest
        return ratio.isFinite ? ratio : nil
    }

    /// The reading for a face: both eyes averaged. Nil unless both can be
    /// measured. One eye alone would read differently from the pair, and a
    /// reading that jumps when an eye goes out of view looks like a blink.
    static func average(left: [Point], right: [Point]) -> Double? {
        guard let a = ratio(outline: left), let b = ratio(outline: right) else { return nil }
        return (a + b) / 2
    }
}
