import Foundation

/// Combines low-latency EMA jitter filtering with optional Smart Axis Lock.
public struct AxisFilter: Sendable {
    public enum LockedAxis: Equatable, Sendable {
        case none
        case vertical
        case horizontal
        case free
    }

    private var smoothedX: Double = 0
    private var smoothedY: Double = 0
    private var hasSmoothedSample: Bool = false

    private var strokeAccumX: Double = 0
    private var strokeAccumY: Double = 0
    public private(set) var lockedAxis: LockedAxis = .none

    /// Total stroke distance before Smart Lock commits to an axis.
    private let lockCommitDistance: Double = 6.0
    /// Ratio required to lock to a primary axis (e.g., |dy| >= 1.8 * |dx| -> vertical lock).
    private let lockDominanceRatio: Double = 1.8

    public init() {}

    public mutating func reset() {
        smoothedX = 0
        smoothedY = 0
        hasSmoothedSample = false
        strokeAccumX = 0
        strokeAccumY = 0
        lockedAxis = .none
    }

    public mutating func filter(
        rawDX: Double,
        rawDY: Double,
        smoothing: Double,
        axisMode: AxisMode
    ) -> Vec2 {
        // 1. Optional low-pass EMA jitter filter (smoothing = 0 -> exact raw passthrough).
        let clampedSmoothing = min(max(smoothing, 0.0), 0.85)
        let alpha = 1.0 - clampedSmoothing

        let sx: Double
        let sy: Double
        if clampedSmoothing <= 0.001 {
            sx = rawDX
            sy = rawDY
            smoothedX = rawDX
            smoothedY = rawDY
            hasSmoothedSample = true
        } else if !hasSmoothedSample {
            // Seed with first raw sample so there is no cold-start lag.
            smoothedX = rawDX
            smoothedY = rawDY
            hasSmoothedSample = true
            sx = rawDX
            sy = rawDY
        } else {
            smoothedX = alpha * rawDX + (1.0 - alpha) * smoothedX
            smoothedY = alpha * rawDY + (1.0 - alpha) * smoothedY
            sx = smoothedX
            sy = smoothedY
        }

        // 2. Axis mode filtering.
        switch axisMode {
        case .verticalOnly:
            return Vec2(x: 0, y: sy)

        case .free2D:
            return Vec2(x: sx, y: sy)

        case .smartLock:
            strokeAccumX += abs(sx)
            strokeAccumY += abs(sy)

            if lockedAxis == .none {
                let total = strokeAccumX + strokeAccumY
                if total >= lockCommitDistance {
                    if strokeAccumY >= strokeAccumX * lockDominanceRatio {
                        lockedAxis = .vertical
                    } else if strokeAccumX >= strokeAccumY * lockDominanceRatio {
                        lockedAxis = .horizontal
                    } else {
                        lockedAxis = .free
                    }
                } else {
                    // Before commit, softly bias toward the dominant component of this sample
                    // so tiny accidental side-wobble doesn't nudge horizontal scrollbars.
                    if abs(sy) >= abs(sx) * lockDominanceRatio {
                        return Vec2(x: 0, y: sy)
                    } else if abs(sx) >= abs(sy) * lockDominanceRatio {
                        return Vec2(x: sx, y: 0)
                    }
                    return Vec2(x: sx, y: sy)
                }
            }

            switch lockedAxis {
            case .vertical:
                return Vec2(x: 0, y: sy)
            case .horizontal:
                return Vec2(x: sx, y: 0)
            case .free, .none:
                return Vec2(x: sx, y: sy)
            }
        }
    }
}
