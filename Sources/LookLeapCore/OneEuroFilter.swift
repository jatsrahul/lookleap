import Foundation

/// The One Euro filter (Casiez, Roussel and Vogel, CHI 2012): a low-pass filter
/// whose cutoff rises with the speed of the signal, so that a resting head is
/// smoothed heavily while a deliberate turn passes through with little lag.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double

    private var lastTime: TimeInterval?
    private var lastValue: Double = 0
    private var lastDerivative: Double = 0

    public init(minCutoff: Double = 1.7, beta: Double = 4.0, derivativeCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    public mutating func reset() {
        lastTime = nil
        lastValue = 0
        lastDerivative = 0
    }

    public mutating func filter(_ value: Double, at time: TimeInterval) -> Double {
        guard let previous = lastTime, time > previous else {
            lastTime = time
            lastValue = value
            lastDerivative = 0
            return value
        }
        let dt = time - previous
        // After a long gap the old state says nothing about the present.
        if dt > 1.0 {
            lastTime = time
            lastValue = value
            lastDerivative = 0
            return value
        }
        let rawDerivative = (value - lastValue) / dt
        let aD = OneEuroFilter.alpha(cutoff: derivativeCutoff, dt: dt)
        let derivative = aD * rawDerivative + (1 - aD) * lastDerivative
        let cutoff = minCutoff + beta * abs(derivative)
        let a = OneEuroFilter.alpha(cutoff: cutoff, dt: dt)
        let filtered = a * value + (1 - a) * lastValue
        lastTime = time
        lastValue = filtered
        lastDerivative = derivative
        return filtered
    }
}

/// One `OneEuroFilter` per feature.
public struct FeatureSmoother: Sendable {
    private var filters: [OneEuroFilter]

    public init(minCutoff: Double = 1.7, beta: Double = 4.0) {
        filters = Array(
            repeating: OneEuroFilter(minCutoff: minCutoff, beta: beta),
            count: GazeFeature.count
        )
    }

    public mutating func reset() {
        for i in filters.indices { filters[i].reset() }
    }

    public mutating func smooth(_ features: [Double], at time: TimeInterval) -> [Double] {
        var out = features
        for i in 0..<min(features.count, filters.count) {
            out[i] = filters[i].filter(features[i], at: time)
        }
        return out
    }
}
