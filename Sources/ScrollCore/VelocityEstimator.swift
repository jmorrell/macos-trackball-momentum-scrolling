import Foundation

public struct Vec2: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = Vec2(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var magnitude: Double {
        hypot(x, y)
    }

    public func dot(_ other: Vec2) -> Double {
        x * other.x + y * other.y
    }

    public static func + (lhs: Vec2, rhs: Vec2) -> Vec2 {
        Vec2(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: Vec2, rhs: Vec2) -> Vec2 {
        Vec2(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: Vec2, rhs: Double) -> Vec2 {
        Vec2(x: lhs.x * rhs, y: lhs.y * rhs)
    }
}

/// Rolling-window exponentially-weighted velocity estimator.
///
/// Unlike dividing total accumulated distance by total gesture duration, this tracks
/// recent movement samples over a short trailing window (default 90ms) so:
/// 1. Flicking at the end of a slow scroll captures the flick velocity accurately.
/// 2. Pausing deliberately before releasing yields zero velocity (no unwanted drift).
/// 3. Single-sample flicks can never divide by zero or produce Inf/NaN.
public struct VelocityEstimator: Sendable {
    public struct Sample: Sendable {
        public let dx: Double
        public let dy: Double
        public let timestamp: Double
    }

    private var samples: [Sample] = []
    private let maxSamples: Int
    /// Trailing time window (seconds) over which velocity is measured.
    public let windowDuration: Double
    /// If no new movement arrived within this gap before estimation, the user deliberately stopped.
    public let stopPauseThreshold: Double
    /// Safety clamp (pixels/sec) preventing runaway scroll from hardware glitches.
    public let maxVelocity: Double

    public init(
        windowDuration: Double = 0.095,
        stopPauseThreshold: Double = 0.065,
        maxVelocity: Double = 14_000.0,
        maxSamples: Int = 64
    ) {
        self.windowDuration = windowDuration
        self.stopPauseThreshold = stopPauseThreshold
        self.maxVelocity = maxVelocity
        self.maxSamples = maxSamples
        self.samples.reserveCapacity(maxSamples)
    }

    public var lastSampleTime: Double? {
        samples.last?.timestamp
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    public mutating func addSample(dx: Double, dy: Double, at timestamp: Double) {
        guard dx.isFinite && dy.isFinite && timestamp.isFinite else { return }
        if samples.count >= maxSamples {
            samples.removeFirst(samples.count - maxSamples + 1)
        }
        samples.append(Sample(dx: dx, dy: dy, timestamp: timestamp))
        pruneOldSamples(now: timestamp)
    }

    /// Instantaneous speed estimate (pixels/sec) used for real-time acceleration curves.
    public func instantaneousSpeed(at now: Double) -> Double {
        estimateVelocity(at: now, ignorePauseThreshold: true).magnitude
    }

    /// Computes recent flick velocity in pixels/second at `now`.
    /// Returns `.zero` if there is insufficient recent movement or the user deliberately paused.
    public func estimateVelocity(at now: Double, ignorePauseThreshold: Bool = false) -> Vec2 {
        guard let latest = samples.last else { return .zero }

        let timeSinceLast = now - latest.timestamp
        if !ignorePauseThreshold && timeSinceLast > stopPauseThreshold {
            return .zero
        }

        let cutoff = now - windowDuration
        var weightedDX = 0.0
        var weightedDY = 0.0
        var weightSum = 0.0
        var earliestInWindow: Double?
        var countInWindow = 0

        // Exponential recency weighting (tau ~ 40ms) emphasizes the final moments of the flick.
        let tau = max(windowDuration * 0.45, 0.020)

        for sample in samples where sample.timestamp >= cutoff {
            if earliestInWindow == nil {
                earliestInWindow = sample.timestamp
            }
            let age = max(0.0, now - sample.timestamp)
            let w = exp(-age / tau)
            weightedDX += sample.dx * w
            weightedDY += sample.dy * w
            weightSum += w
            countInWindow += 1
        }

        guard countInWindow > 0, let earliest = earliestInWindow, weightSum > 0 else {
            return .zero
        }

        // Compute effective span while guarding strictly against zero/tiny dt.
        // For a single sample or very short burst, assume a typical 125Hz–250Hz mouse report span (8ms).
        let rawSpan = max(latest.timestamp - earliest, 0.0)
        let averageWeight = weightSum / Double(countInWindow)

        // Total weighted displacement divided by effective weighted duration.
        // When samples are uniform, weightedSum / averageWeight == totalDisplacement.
        let totalWeightedSpan: Double
        if countInWindow == 1 {
            totalWeightedSpan = 0.012
        } else {
            // Include one average inter-sample interval so 2 samples 8ms apart represent ~16ms of motion.
            let avgInterval = rawSpan / Double(countInWindow - 1)
            totalWeightedSpan = max(rawSpan + avgInterval, 0.012)
        }

        let effectiveDX = weightedDX / averageWeight
        let effectiveDY = weightedDY / averageWeight

        var vx = effectiveDX / totalWeightedSpan
        var vy = effectiveDY / totalWeightedSpan

        guard vx.isFinite && vy.isFinite else { return .zero }

        let mag = hypot(vx, vy)
        if mag > maxVelocity {
            let scale = maxVelocity / mag
            vx *= scale
            vy *= scale
        }

        return Vec2(x: vx, y: vy)
    }

    private mutating func pruneOldSamples(now: Double) {
        let cutoff = now - (windowDuration * 1.5)
        if let firstValid = samples.firstIndex(where: { $0.timestamp >= cutoff }) {
            if firstValid > 0 {
                samples.removeFirst(firstValid)
            }
        } else {
            samples.removeAll(keepingCapacity: true)
        }
    }
}
