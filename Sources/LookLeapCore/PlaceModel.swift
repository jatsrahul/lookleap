import Foundation

/// Says where on a display a look falls. It is built from the same dots as
/// the calibration's `GazeModel`, but answers a different question, and so
/// weighs the measurements differently.
///
/// Every measurement counts for as much as it has earned: how much it wobbled
/// while the user held still, and how far the dots strayed from the flat
/// patches fitted to them. And whether the eyes take part is decided for each
/// display by trying it: each dot in turn is left out and placed with the help
/// of the others, once by the head alone and once by head and eyes. With some
/// cameras and some people the eyes make this clearly better, with others
/// (glasses, a camera far off, a coarse picture) clearly worse, so the head
/// alone is used unless the eyes prove themselves.
struct PlaceModel: Sendable {
    /// The measurements of the head, and those of head and eyes.
    static let head: [Int] = [GazeFeature.yaw, .pitch, .noseX, .noseY].map { $0.rawValue }
    static let headAndEyes: [Int] = GazeFeature.allCases.map { $0.rawValue }
    /// The eyes take part only when they bring the error below this share of
    /// the head's alone.
    static let eyesMustReach = 0.9
    /// Fewer dots than this cannot show whether the eyes help.
    static let dotsToTryTheEyes = 9

    /// One single-display model for each display of the calibration.
    private var models: [String: GazeModel] = [:]

    init(_ model: GazeModel) {
        let count = GazeFeature.count
        // How far the dots stray from the patches, over all displays together:
        // the few dots of one display alone would say too little about it.
        var strayed = [Double](repeating: 0, count: count)
        var free = 0
        var dotsOf: [String: [TargetStats]] = [:]
        for region in model.regions where region.isPatch {
            let dots = model.targets.filter { $0.screenID == region.screenID && !$0.learned }
            guard dots.count > 3 else { continue }
            dotsOf[region.screenID] = dots
            free += dots.count - 3
            for dot in dots {
                for i in 0..<count {
                    let expected = region.origin[i] + dot.u * region.alongU[i] + dot.v * region.alongV[i]
                    strayed[i] += (dot.mean[i] - expected) * (dot.mean[i] - expected)
                }
            }
        }
        guard free > 0 else { return }
        var scale = model.scale
        var usable: [Bool] = []
        for i in 0..<count {
            scale[i] = (model.scale[i] * model.scale[i] + strayed[i] / Double(free)).squareRoot()
            // Coming in coarse steps (see `GazeModel.fit`): of no use here either.
            let frozen = model.targets.filter { $0.count > 1 && $0.variance[i] < 1e-12 }.count
            usable.append(frozen * 2 <= model.targets.count)
        }

        for region in model.regions {
            guard let dots = dotsOf[region.screenID] else { continue }
            var own = model
            own.regions = [region]
            own.scale = scale
            func using(_ wanted: [Int]) -> [Int] { wanted.filter { usable[$0] } }
            own.activeFeatures = using(PlaceModel.head)
            if own.activeFeatures.isEmpty { own.activeFeatures = using(model.activeFeatures) }
            if dots.count >= PlaceModel.dotsToTryTheEyes {
                var both = own
                both.activeFeatures = using(PlaceModel.headAndEyes)
                if let alone = PlaceModel.error(own, dots: dots), let together = PlaceModel.error(both, dots: dots),
                   together < PlaceModel.eyesMustReach * alone {
                    own = both
                }
            }
            if !own.activeFeatures.isEmpty { models[region.screenID] = own }
        }
    }

    /// The model for one display and its patch, or nil when the display has none.
    func model(for screenID: String) -> (model: GazeModel, region: ScreenRegion)? {
        guard let model = models[screenID], let region = model.regions.first else { return nil }
        return (model, region)
    }

    /// True when the eyes take part on this display.
    func usesEyes(on screenID: String) -> Bool {
        models[screenID]?.activeFeatures.contains(GazeFeature.eyeX.rawValue) ?? false
    }

    /// How far off dots are placed that the patch was not shown, as a share
    /// of the display (root mean square, across and down together).
    static func error(_ model: GazeModel, dots: [TargetStats]) -> Double? {
        guard dots.count > 3 else { return nil }
        var sum = 0.0
        for (i, dot) in dots.enumerated() {
            var others = dots
            others.remove(at: i)
            let region = GazeModel.region(for: dot.screenID, dots: others)
            guard region.isPatch else { return nil }
            let found = model.distance(dot.mean, to: region)
            sum += (found.u - dot.u) * (found.u - dot.u) + (found.v - dot.v) * (found.v - dot.v)
        }
        return (sum / Double(dots.count)).squareRoot()
    }
}
