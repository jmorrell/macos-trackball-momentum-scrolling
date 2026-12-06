import Foundation
import ScrollCore
import Testing

@Suite("VelocityEstimator")
struct VelocityEstimatorTests {
    @Test("Single sample never divides by zero or produces NaN/Inf")
    func singleSampleSafe() {
        var estimator = VelocityEstimator()
        estimator.addSample(dx: 0, dy: 20, at: 1.000)

        let v = estimator.estimateVelocity(at: 1.005)
        #expect(v.x.isFinite && v.y.isFinite)
        #expect(v.y > 0)
        #expect(v.magnitude <= estimator.maxVelocity)
    }

    @Test("Deliberate pause before release yields zero velocity")
    func deliberatePauseStopsMomentum() {
        var estimator = VelocityEstimator(windowDuration: 0.095, stopPauseThreshold: 0.060)
        for i in 0..<6 {
            estimator.addSample(dx: 0, dy: 30, at: 1.0 + Double(i) * 0.008)
        }
        // User pauses for 90ms before lifting trigger.
        let v = estimator.estimateVelocity(at: 1.0 + 5 * 0.008 + 0.090)
        #expect(v == .zero)
    }

    @Test("Fast flick after slow scroll reflects final flick speed, not slow average")
    func flickAfterSlowScrollCapturesFlick() {
        var estimator = VelocityEstimator(windowDuration: 0.090, stopPauseThreshold: 0.065)
        // 1.5 seconds of very slow scrolling
        for i in 0..<150 {
            estimator.addSample(dx: 0, dy: 1.0, at: Double(i) * 0.010)
        }
        // Followed by a brisk 40ms flick (200px total over 40ms ~= 5000 px/s)
        let base = 1.500
        for i in 0..<5 {
            estimator.addSample(dx: 0, dy: 40.0, at: base + Double(i) * 0.008)
        }
        let v = estimator.estimateVelocity(at: base + 0.036)
        #expect(v.y > 2500.0)
    }

    @Test("Extreme hardware spike clamps to maxVelocity")
    func clampsExtremeSpike() {
        var estimator = VelocityEstimator(maxVelocity: 10_000)
        estimator.addSample(dx: 0, dy: 50_000, at: 1.0)
        estimator.addSample(dx: 0, dy: 50_000, at: 1.001)

        let v = estimator.estimateVelocity(at: 1.002)
        #expect(v.magnitude <= 10_000.01)
    }
}
