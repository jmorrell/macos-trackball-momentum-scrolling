import Foundation

/// Raw CoreGraphics scroll gesture phase values (`CGScrollPhase`).
public enum ScrollPhase: Int64, Equatable, Sendable {
    case none = 0
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
    case mayBegin = 128
}

/// Raw CoreGraphics momentum scroll phase values (`CGMomentumScrollPhase`).
public enum MomentumPhase: Int64, Equatable, Sendable {
    case none = 0
    case begin = 1
    case `continue` = 2
    case end = 3
}

/// A single synthetic continuous scroll event to post to macOS.
public struct ScrollEmission: Equatable, Sendable {
    /// Exact fractional pixel delta (positive Y scrolls viewport up / content down).
    public let deltaX: Double
    public let deltaY: Double
    /// Sub-pixel-accumulated integer pixel delta for legacy/integer consumers.
    public let intDeltaX: Int32
    public let intDeltaY: Int32
    public let scrollPhase: ScrollPhase
    public let momentumPhase: MomentumPhase

    public init(
        deltaX: Double,
        deltaY: Double,
        intDeltaX: Int32,
        intDeltaY: Int32,
        scrollPhase: ScrollPhase,
        momentumPhase: MomentumPhase
    ) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.intDeltaX = intDeltaX
        self.intDeltaY = intDeltaY
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
    }
}

/// Pure, deterministic Magic-Trackpad-style scroll & momentum physics engine.
///
/// Key design:
/// - Always uses Natural Scrolling (Apple Magic Trackpad direction).
/// - During direct scrolling with smoothing > 0, incoming irregular HID trackball packets feed a
///   two-stage critically damped target follower ticked at 120Hz (100% exact pixel conservation,
///   zero overshoot, instant reversal cancellation).
/// - Momentum coasting uses frame-rate-independent continuous exponential decay (`v(t) = v0 * e^(-k*t)`).
/// - Runs exclusively on the single dedicated event-tap thread (zero locks needed inside).
public struct MomentumPhysics: Sendable {
    public enum PhaseState: Equatable, Sendable {
        case idle
        case gestureActive
        /// Trigger was released gently (no flick); draining final smoothed buffer before emitting `.ended`.
        case gestureSettling
        case momentumActive
    }

    public private(set) var phaseState: PhaseState = .idle
    public private(set) var velocity: Vec2 = .zero

    private var scrollEstimator = VelocityEstimator()
    private var rawSpeedEstimator = VelocityEstimator()
    private var axisFilter = AxisFilter()

    // Two-stage critically damped follower state (invariant: pendingTarget + stage1Buffer = exact un-emitted pixels).
    private var pendingTarget: Vec2 = .zero
    private var stage1Buffer: Vec2 = .zero
    private var hasEmittedGestureBegan: Bool = false

    private var residualX: Double = 0
    private var residualY: Double = 0

    private var lastMoveTime: Double?
    private var lastTickTime: Double?
    private var isTriggerHeld: Bool = false

    // Physics tuning constants.
    /// Minimum flick speed (px/s) required to launch momentum coasting.
    private let launchVelocityThreshold: Double = 140.0
    /// Speed (px/s) below which momentum finishes cleanly.
    private let stopVelocityThreshold: Double = 14.0
    /// Idle gap (seconds) while trigger stays held before a flick hands off into momentum.
    private let heldFlickStopGap: Double = 0.036
    /// Remaining buffer threshold (px) below which a gentle smoothed stop finishes cleanly.
    private let settleStopPixels: Double = 0.20
    /// Safety ceiling on coasting velocity (px/s).
    private let maxCoastVelocity: Double = 16_000.0

    public init() {}

    /// True whenever the 120Hz physics timer needs to run. When false, the app consumes 0% CPU.
    public var needsTimer: Bool {
        phaseState != .idle
    }

    public var isCoasting: Bool {
        phaseState == .momentumActive
    }

    /// Per-stage time constant (seconds) for the two-stage critically damped direct-scroll follower.
    /// Maps `smoothing` in `(0, 1]` from crisp (~10ms) to liquid velvet (~56ms).
    public static func smoothingTimeConstant(for smoothing: Double) -> Double {
        let clamped = min(max(smoothing, 0.0), 1.0)
        return 0.006 + 0.050 * pow(clamped, 1.35)
    }

    /// Called when scroll mode is entered (trigger held or toggled on).
    /// Immediately catches and stops any active momentum coast, just like placing two fingers on a Magic Trackpad.
    @discardableResult
    public mutating func beginScrollMode(at now: Double = 0) -> [ScrollEmission] {
        isTriggerHeld = true
        if phaseState == .momentumActive {
            velocity = .zero
            phaseState = .idle
            resetStrokeAccumulators()
            return [
                ScrollEmission(
                    deltaX: 0, deltaY: 0,
                    intDeltaX: 0, intDeltaY: 0,
                    scrollPhase: .none,
                    momentumPhase: .end
                )
            ]
        }
        return []
    }

    /// Processes a raw trackball/mouse movement delta while scroll mode is active.
    public mutating func handlePointerMove(
        rawDX: Double,
        rawDY: Double,
        at now: Double,
        settings: ScrollSettings
    ) -> [ScrollEmission] {
        guard rawDX.isFinite && rawDY.isFinite else { return [] }
        if rawDX == 0 && rawDY == 0 { return [] }

        isTriggerHeld = true
        var emissions: [ScrollEmission] = []

        // 1. If we were coasting, immediately catch/stop momentum just like placing fingers on a trackpad.
        if phaseState == .momentumActive {
            velocity = .zero
            emissions.append(ScrollEmission(
                deltaX: 0, deltaY: 0,
                intDeltaX: 0, intDeltaY: 0,
                scrollPhase: .none,
                momentumPhase: .end
            ))
            phaseState = .idle
            resetStrokeAccumulators()
        } else if phaseState == .gestureSettling {
            phaseState = .gestureActive
        }

        // 2. Natural scrolling (Apple Magic Trackpad direction):
        // macOS mouse deltaY > 0 is downward; CGEvent scroll deltaY > 0 pulls content down (scrolls up).
        let filtered = axisFilter.filter(
            rawDX: rawDX,
            rawDY: rawDY,
            smoothing: 0.0,
            axisMode: settings.axisMode
        )

        // 3. Velocity-based acceleration curve computed strictly from raw trackball speed (no feedback loop).
        rawSpeedEstimator.addSample(dx: filtered.x, dy: filtered.y, at: now)
        let rawSpeed = rawSpeedEstimator.instantaneousSpeed(at: now)
        let accelGain: Double
        if settings.acceleration > 0.001 {
            let normalized = min(rawSpeed / 1400.0, 3.0)
            accelGain = 1.0 + settings.acceleration * pow(normalized, 1.1)
        } else {
            accelGain = 1.0
        }

        let scrollDX = filtered.x * settings.sensitivity * accelGain
        let scrollDY = filtered.y * settings.sensitivity * accelGain

        // 4. Feed scaled scroll delta into rolling-window velocity estimator for momentum launch.
        scrollEstimator.addSample(dx: scrollDX, dy: scrollDY, at: now)
        lastMoveTime = now

        // 5. Either emit immediately (0% smoothing = raw instant) OR feed the 120Hz critically-damped follower.
        if settings.smoothing <= 0.005 {
            let (intX, intY) = consumeResiduals(dx: scrollDX, dy: scrollDY)
            let phase: ScrollPhase
            if !hasEmittedGestureBegan {
                hasEmittedGestureBegan = true
                phaseState = .gestureActive
                phase = .began
            } else {
                phase = .changed
            }
            emissions.append(ScrollEmission(
                deltaX: scrollDX,
                deltaY: scrollDY,
                intDeltaX: intX,
                intDeltaY: intY,
                scrollPhase: phase,
                momentumPhase: .none
            ))
            lastTickTime = now
        } else {
            // Cancel opposing buffered scroll immediately on direction reversal so changing direction
            // feels instant and trackpad-crisp rather than fighting old forward momentum.
            if scrollDX != 0 {
                if pendingTarget.x * scrollDX < 0 { pendingTarget.x = 0 }
                if stage1Buffer.x * scrollDX < 0 { stage1Buffer.x = 0 }
            }
            if scrollDY != 0 {
                if pendingTarget.y * scrollDY < 0 { pendingTarget.y = 0 }
                if stage1Buffer.y * scrollDY < 0 { stage1Buffer.y = 0 }
            }

            if phaseState == .idle {
                phaseState = .gestureActive
                lastTickTime = now
                // Pre-seed 50/50 across both stages (100% pixel-conserving) for immediate first-touch bite.
                pendingTarget = pendingTarget + Vec2(x: scrollDX * 0.5, y: scrollDY * 0.5)
                stage1Buffer = stage1Buffer + Vec2(x: scrollDX * 0.5, y: scrollDY * 0.5)
                let initialStep = stepCriticallyDampedFollower(dt: 1.0 / 120.0, smoothing: settings.smoothing)
                let (intX, intY) = consumeResiduals(dx: initialStep.x, dy: initialStep.y)
                hasEmittedGestureBegan = true
                emissions.append(ScrollEmission(
                    deltaX: initialStep.x,
                    deltaY: initialStep.y,
                    intDeltaX: intX,
                    intDeltaY: intY,
                    scrollPhase: .began,
                    momentumPhase: .none
                ))
            } else {
                pendingTarget = pendingTarget + Vec2(x: scrollDX, y: scrollDY)
            }
        }

        return emissions
    }

    /// Called when the trigger key/button is released (or toggle mode is turned off).
    public mutating func handleTriggerReleased(
        at now: Double,
        settings: ScrollSettings
    ) -> [ScrollEmission] {
        isTriggerHeld = false
        guard phaseState == .gestureActive else {
            return []
        }
        return finishGestureOrSettle(at: now, settings: settings, allowSettleDrain: true)
    }

    /// Periodic high-frequency 120Hz physics tick (called ONLY while `needsTimer == true`).
    public mutating func tick(
        at now: Double,
        settings: ScrollSettings
    ) -> [ScrollEmission] {
        let prevTime = lastTickTime ?? now
        let dt = min(max(now - prevTime, 0.001), 0.05)
        lastTickTime = now

        switch phaseState {
        case .idle:
            return []

        case .gestureActive:
            var emissions: [ScrollEmission] = []

            // 1. Advance the 120Hz critically-damped follower for buttery-smooth direct rolling.
            if settings.smoothing > 0.005 || remainingBufferMagnitude > 0.0001 {
                let step = stepCriticallyDampedFollower(
                    dt: dt,
                    smoothing: max(settings.smoothing, 0.05)
                )
                if step.magnitude > 0.0001 {
                    let (intX, intY) = consumeResiduals(dx: step.x, dy: step.y)
                    let phase: ScrollPhase = hasEmittedGestureBegan ? .changed : .began
                    hasEmittedGestureBegan = true
                    emissions.append(ScrollEmission(
                        deltaX: step.x,
                        deltaY: step.y,
                        intDeltaX: intX,
                        intDeltaY: intY,
                        scrollPhase: phase,
                        momentumPhase: .none
                    ))
                }
            }

            // 2. While trigger stays held, detect flick-stop after a short pause in ball motion.
            if let lastMove = lastMoveTime, (now - lastMove) >= heldFlickStopGap {
                let flickVel = scrollEstimator.estimateVelocity(at: now) * settings.flickEnergy
                if settings.flickEnergy > 0.005 && flickVel.magnitude >= launchVelocityThreshold {
                    emissions.append(contentsOf: finishGestureOrSettle(at: now, settings: settings, allowSettleDrain: false))
                } else if remainingBufferMagnitude < settleStopPixels {
                    emissions.append(contentsOf: finishGestureOrSettle(at: now, settings: settings, allowSettleDrain: false))
                }
            }

            return emissions

        case .gestureSettling:
            let step = stepCriticallyDampedFollower(
                dt: dt,
                smoothing: max(settings.smoothing, 0.05)
            )
            var emissions: [ScrollEmission] = []
            if step.magnitude > 0.0001 {
                let (intX, intY) = consumeResiduals(dx: step.x, dy: step.y)
                let phase: ScrollPhase = hasEmittedGestureBegan ? .changed : .began
                hasEmittedGestureBegan = true
                emissions.append(ScrollEmission(
                    deltaX: step.x,
                    deltaY: step.y,
                    intDeltaX: intX,
                    intDeltaY: intY,
                    scrollPhase: phase,
                    momentumPhase: .none
                ))
            }

            if remainingBufferMagnitude < settleStopPixels {
                let tail = pendingTarget + stage1Buffer
                pendingTarget = .zero
                stage1Buffer = .zero
                if tail.magnitude > 0.0001 {
                    let (intX, intY) = flushFinalResiduals(dx: tail.x, dy: tail.y)
                    emissions.append(ScrollEmission(
                        deltaX: tail.x,
                        deltaY: tail.y,
                        intDeltaX: intX,
                        intDeltaY: intY,
                        scrollPhase: .changed,
                        momentumPhase: .none
                    ))
                }
                if hasEmittedGestureBegan {
                    emissions.append(ScrollEmission(
                        deltaX: 0, deltaY: 0,
                        intDeltaX: 0, intDeltaY: 0,
                        scrollPhase: .ended,
                        momentumPhase: .none
                    ))
                }
                phaseState = .idle
                velocity = .zero
                resetStrokeAccumulators()
            }

            return emissions

        case .momentumActive:
            guard settings.flickEnergy > 0.005 else {
                return cancelMomentum()
            }

            let friction = settings.frictionCoefficient
            let decay = exp(-friction * dt)

            // Exact analytical displacement integral of v(t) = v0 * e^(-k * t) over [0, dt].
            let integralFactor = (1.0 - decay) / friction
            let stepDX = velocity.x * integralFactor
            let stepDY = velocity.y * integralFactor

            velocity = velocity * decay

            if velocity.magnitude < stopVelocityThreshold {
                velocity = .zero
                phaseState = .idle
                resetStrokeAccumulators()
                return [
                    ScrollEmission(
                        deltaX: 0, deltaY: 0,
                        intDeltaX: 0, intDeltaY: 0,
                        scrollPhase: .none,
                        momentumPhase: .end
                    )
                ]
            }

            let (intX, intY) = consumeResiduals(dx: stepDX, dy: stepDY)
            return [
                ScrollEmission(
                    deltaX: stepDX,
                    deltaY: stepDY,
                    intDeltaX: intX,
                    intDeltaY: intY,
                    scrollPhase: .none,
                    momentumPhase: .continue
                )
            ]
        }
    }

    /// Immediately stops any active momentum or gesture cleanly (e.g. on sleep or disable).
    public mutating func cancelAll() -> [ScrollEmission] {
        isTriggerHeld = false
        switch phaseState {
        case .idle:
            resetStrokeAccumulators()
            return []
        case .gestureActive, .gestureSettling:
            let shouldEmitEnd = hasEmittedGestureBegan
            phaseState = .idle
            velocity = .zero
            resetStrokeAccumulators()
            return shouldEmitEnd ? [
                ScrollEmission(
                    deltaX: 0, deltaY: 0,
                    intDeltaX: 0, intDeltaY: 0,
                    scrollPhase: .ended,
                    momentumPhase: .none
                )
            ] : []
        case .momentumActive:
            return cancelMomentum()
        }
    }

    /// Stops active momentum coasting cleanly (e.g., user clicked to stop a coasting page).
    public mutating func cancelMomentum() -> [ScrollEmission] {
        guard phaseState == .momentumActive else { return [] }
        velocity = .zero
        phaseState = .idle
        resetStrokeAccumulators()
        return [
            ScrollEmission(
                deltaX: 0, deltaY: 0,
                intDeltaX: 0, intDeltaY: 0,
                scrollPhase: .none,
                momentumPhase: .end
            )
        ]
    }

    // MARK: - Private Helpers

    private var remainingBufferMagnitude: Double {
        (pendingTarget + stage1Buffer).magnitude
    }

    private mutating func stepCriticallyDampedFollower(dt: Double, smoothing: Double) -> Vec2 {
        let tau = Self.smoothingTimeConstant(for: smoothing)
        let alpha = 1.0 - exp(-dt / tau)

        let toStage1 = pendingTarget * alpha
        pendingTarget = pendingTarget - toStage1
        stage1Buffer = stage1Buffer + toStage1

        let step = stage1Buffer * alpha
        stage1Buffer = stage1Buffer - step
        return step
    }

    private mutating func finishGestureOrSettle(
        at now: Double,
        settings: ScrollSettings,
        allowSettleDrain: Bool
    ) -> [ScrollEmission] {
        let estimated = scrollEstimator.estimateVelocity(at: now) * settings.flickEnergy
        scrollEstimator.reset()
        rawSpeedEstimator.reset()
        axisFilter.reset()
        lastMoveTime = nil

        if settings.flickEnergy > 0.005, estimated.magnitude >= launchVelocityThreshold {
            var emissions: [ScrollEmission] = []
            if hasEmittedGestureBegan {
                emissions.append(ScrollEmission(
                    deltaX: 0, deltaY: 0,
                    intDeltaX: 0, intDeltaY: 0,
                    scrollPhase: .ended,
                    momentumPhase: .none
                ))
            }

            let friction = settings.frictionCoefficient
            let bufferedDisplacement = pendingTarget + stage1Buffer
            pendingTarget = .zero
            stage1Buffer = .zero

            var launchVel = estimated
            if bufferedDisplacement.dot(estimated) > 0 {
                launchVel = launchVel + (bufferedDisplacement * friction)
            }
            let mag = launchVel.magnitude
            if mag > maxCoastVelocity {
                launchVel = launchVel * (maxCoastVelocity / mag)
            }

            let initialDT = 1.0 / 120.0
            let decay = exp(-friction * initialDT)
            let integralFactor = (1.0 - decay) / friction
            let firstDX = launchVel.x * integralFactor
            let firstDY = launchVel.y * integralFactor

            velocity = launchVel * decay
            phaseState = .momentumActive
            hasEmittedGestureBegan = false
            lastTickTime = now

            let (intX, intY) = consumeResiduals(dx: firstDX, dy: firstDY)
            emissions.append(ScrollEmission(
                deltaX: firstDX,
                deltaY: firstDY,
                intDeltaX: intX,
                intDeltaY: intY,
                scrollPhase: .none,
                momentumPhase: .begin
            ))
            return emissions
        }

        if allowSettleDrain && settings.smoothing > 0.005 && remainingBufferMagnitude >= settleStopPixels {
            phaseState = .gestureSettling
            lastTickTime = now
            return []
        }

        var emissions: [ScrollEmission] = []
        let tail = pendingTarget + stage1Buffer
        pendingTarget = .zero
        stage1Buffer = .zero
        if tail.magnitude > 0.0001 {
            let (intX, intY) = flushFinalResiduals(dx: tail.x, dy: tail.y)
            if intX != 0 || intY != 0 {
                let phase: ScrollPhase = hasEmittedGestureBegan ? .changed : .began
                hasEmittedGestureBegan = true
                emissions.append(ScrollEmission(
                    deltaX: tail.x,
                    deltaY: tail.y,
                    intDeltaX: intX,
                    intDeltaY: intY,
                    scrollPhase: phase,
                    momentumPhase: .none
                ))
            }
        }
        if hasEmittedGestureBegan {
            emissions.append(ScrollEmission(
                deltaX: 0, deltaY: 0,
                intDeltaX: 0, intDeltaY: 0,
                scrollPhase: .ended,
                momentumPhase: .none
            ))
        }
        phaseState = .idle
        velocity = .zero
        resetStrokeAccumulators()
        return emissions
    }

    private mutating func consumeResiduals(dx: Double, dy: Double) -> (Int32, Int32) {
        residualX += dx
        residualY += dy
        let intX = Int32(residualX.rounded(.towardZero))
        let intY = Int32(residualY.rounded(.towardZero))
        residualX -= Double(intX)
        residualY -= Double(intY)
        return (intX, intY)
    }

    private mutating func flushFinalResiduals(dx: Double, dy: Double) -> (Int32, Int32) {
        residualX += dx
        residualY += dy
        let intX = Int32(residualX.rounded())
        let intY = Int32(residualY.rounded())
        residualX = 0
        residualY = 0
        return (intX, intY)
    }

    private mutating func resetStrokeAccumulators() {
        scrollEstimator.reset()
        rawSpeedEstimator.reset()
        axisFilter.reset()
        pendingTarget = .zero
        stage1Buffer = .zero
        hasEmittedGestureBegan = false
        residualX = 0
        residualY = 0
        lastMoveTime = nil
        lastTickTime = nil
    }
}
