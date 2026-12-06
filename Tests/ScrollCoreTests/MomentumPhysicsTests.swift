import Foundation
import ScrollCore
import Testing

@Suite("MomentumPhysics")
struct MomentumPhysicsTests {
    @Test("Default settings match dialed-in Voyager Navigator baseline")
    func defaultValues() {
        let d = ScrollSettings.defaults
        #expect(abs(d.sensitivity - 0.40) < 0.001)
        #expect(abs(d.smoothing - 0.65) < 0.001)
        #expect(abs(d.acceleration - 0.35) < 0.001)
        #expect(abs(d.glide - 0.56) < 0.001)
        #expect(abs(d.flickEnergy - 0.75) < 0.001)
        #expect(d.axisMode == .smartLock)
    }

    @Test("Emits full native macOS trackpad phase lifecycle")
    func fullPhaseLifecycle() {
        var physics = MomentumPhysics()
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.smoothing = 0.0
        settings.acceleration = 0.0
        settings.sensitivity = 2.0
        settings.flickEnergy = 1.0

        physics.beginScrollMode(at: 1.0)
        var allEmissions: [ScrollEmission] = []

        for i in 0..<5 {
            let t = 1.0 + Double(i) * 0.008
            allEmissions.append(contentsOf: physics.handlePointerMove(rawDX: 0, rawDY: 12, at: t, settings: settings))
        }

        allEmissions.append(contentsOf: physics.handleTriggerReleased(at: 1.036, settings: settings))
        #expect(physics.isCoasting)
        #expect(physics.needsTimer)

        var t = 1.036
        var steps = 0
        while physics.needsTimer && steps < 1000 {
            t += 1.0 / 120.0
            allEmissions.append(contentsOf: physics.tick(at: t, settings: settings))
            steps += 1
        }

        #expect(!physics.needsTimer)
        #expect(physics.phaseState == .idle)

        #expect(allEmissions.first?.scrollPhase == .began)
        #expect(allEmissions.contains { $0.scrollPhase == .changed })
        #expect(allEmissions.contains { $0.scrollPhase == .ended })
        #expect(allEmissions.contains { $0.momentumPhase == .begin })
        #expect(allEmissions.contains { $0.momentumPhase == .continue })
        #expect(allEmissions.last?.momentumPhase == .end)
    }

    @Test("Total coast distance is frame-rate independent (60Hz vs 120Hz)")
    func frameRateIndependence() {
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.smoothing = 0.0
        settings.acceleration = 0.0
        settings.sensitivity = 2.5
        settings.glide = 0.65
        settings.flickEnergy = 1.0

        func simulateCoast(hz: Double) -> Double {
            var physics = MomentumPhysics()
            physics.beginScrollMode(at: 1.0)
            for i in 0..<6 {
                _ = physics.handlePointerMove(rawDX: 0, rawDY: 15, at: 1.0 + Double(i) * 0.008, settings: settings)
            }
            var totalCoastY = 0.0
            let releaseEmissions = physics.handleTriggerReleased(at: 1.045, settings: settings)
            totalCoastY += releaseEmissions.filter { $0.momentumPhase != .none }.reduce(0) { $0 + $1.deltaY }

            var t = 1.045
            let dt = 1.0 / hz
            var guardCount = 0
            while physics.needsTimer && guardCount < 2000 {
                t += dt
                let step = physics.tick(at: t, settings: settings)
                totalCoastY += step.reduce(0) { $0 + $1.deltaY }
                guardCount += 1
            }
            return totalCoastY
        }

        let dist60 = simulateCoast(hz: 60.0)
        let dist120 = simulateCoast(hz: 120.0)

        #expect(dist60 > 100.0)
        let relativeDiff = abs(dist60 - dist120) / dist120
        #expect(relativeDiff < 0.02, "Expected 60Hz (\(dist60)) and 120Hz (\(dist120)) coast distances to match within 2%")
    }

    @Test("Catching a coasting scroll emits momentum.end before new scroll.began")
    func catchingCoastTerminatesCleanly() {
        var physics = MomentumPhysics()
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.sensitivity = 1.5
        settings.flickEnergy = 1.0

        for i in 0..<5 {
            _ = physics.handlePointerMove(rawDX: 0, rawDY: 20, at: 1.0 + Double(i) * 0.008, settings: settings)
        }
        _ = physics.handleTriggerReleased(at: 1.036, settings: settings)
        #expect(physics.isCoasting)

        let catchEmissions = physics.handlePointerMove(rawDX: 0, rawDY: -5, at: 1.080, settings: settings)
        #expect(catchEmissions.count == 2)
        #expect(catchEmissions[0].momentumPhase == .end)
        #expect(catchEmissions[1].scrollPhase == .began)
        #expect(physics.phaseState == .gestureActive)
    }

    @Test("Sub-pixel residual accumulator preserves integer total across tiny frames")
    func subPixelAccumulation() {
        var physics = MomentumPhysics()
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.smoothing = 0.0
        settings.acceleration = 0.0
        settings.sensitivity = 0.4

        var intSum: Int32 = 0
        var floatSum = 0.0
        for i in 0..<10 {
            let emissions = physics.handlePointerMove(rawDX: 0, rawDY: 1.0, at: 1.0 + Double(i) * 0.01, settings: settings)
            for e in emissions {
                intSum += e.intDeltaY
                floatSum += e.deltaY
            }
        }
        #expect(abs(floatSum - 4.0) < 0.001)
        #expect(intSum == 4)
    }

    @Test("Acceleration scales from raw trackball speed without positive feedback runaway")
    func accelerationHasNoFeedbackLoop() {
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.smoothing = 0.0
        settings.acceleration = 0.8
        settings.sensitivity = 2.0

        var physics = MomentumPhysics()
        var outputs: [Double] = []
        for i in 0..<20 {
            let emissions = physics.handlePointerMove(rawDX: 0, rawDY: 8.0, at: 1.0 + Double(i) * 0.008, settings: settings)
            outputs.append(emissions.reduce(0) { $0 + $1.deltaY })
        }

        let mid = outputs[10]
        let end = outputs[19]
        #expect(abs(end - mid) / max(mid, 1.0) < 0.05)
        #expect(end < 8.0 * 4.0)
    }

    @Test("120Hz critically-damped direct smoothing melts jerky bursts while conserving 100% of total distance")
    func directSmoothingConservesDistanceAndSmoothsBursts() {
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.acceleration = 0.0
        settings.sensitivity = 1.0
        settings.flickEnergy = 0.0
        settings.smoothing = 0.55

        var physics = MomentumPhysics()
        physics.beginScrollMode(at: 1.0)

        var emitted: [ScrollEmission] = []
        emitted.append(contentsOf: physics.handlePointerMove(rawDX: 0, rawDY: 40, at: 1.000, settings: settings))

        var t = 1.000
        for _ in 0..<8 {
            t += 1.0 / 120.0
            emitted.append(contentsOf: physics.tick(at: t, settings: settings))
        }

        emitted.append(contentsOf: physics.handlePointerMove(rawDX: 0, rawDY: 40, at: t, settings: settings))
        emitted.append(contentsOf: physics.handleTriggerReleased(at: t, settings: settings))

        var guardSteps = 0
        while physics.needsTimer && guardSteps < 500 {
            t += 1.0 / 120.0
            emitted.append(contentsOf: physics.tick(at: t, settings: settings))
            guardSteps += 1
        }

        #expect(physics.phaseState == .idle)
        #expect(emitted.first?.scrollPhase == .began)
        #expect(emitted.last?.scrollPhase == .ended)

        let totalFloat = emitted.reduce(0.0) { $0 + $1.deltaY }
        let totalInt = emitted.reduce(Int32(0)) { $0 + $1.intDeltaY }
        #expect(abs(totalFloat - 80.0) < 0.05)
        #expect(totalInt == 80)

        let peakStep = emitted.map(\.deltaY).max() ?? 0
        #expect(peakStep < 12.0, "Expected peak smoothed frame step < 12px, got \(peakStep)")
    }

    @Test("Pressing trigger while coasting immediately stops momentum with no chaining boost")
    func pressingTriggerCatchesCoastImmediately() {
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.smoothing = 0.5
        settings.sensitivity = 1.5
        settings.flickEnergy = 1.0

        var physics = MomentumPhysics()
        physics.beginScrollMode(at: 1.0)
        for i in 0..<6 {
            _ = physics.handlePointerMove(rawDX: 0, rawDY: 18, at: 1.0 + Double(i) * 0.008, settings: settings)
        }
        _ = physics.handleTriggerReleased(at: 1.045, settings: settings)
        #expect(physics.isCoasting)
        let firstCoastVel = physics.velocity.y

        // Pressing trigger immediately catches and stops the coast.
        let catchEmissions = physics.beginScrollMode(at: 1.120)
        #expect(catchEmissions.count == 1)
        #expect(catchEmissions[0].momentumPhase == .end)
        #expect(!physics.isCoasting)
        #expect(physics.phaseState == .idle)

        // Repeated identical flick produces consistent velocity (no chaining runaway).
        for i in 0..<6 {
            _ = physics.handlePointerMove(rawDX: 0, rawDY: 18, at: 1.130 + Double(i) * 0.008, settings: settings)
        }
        _ = physics.handleTriggerReleased(at: 1.175, settings: settings)
        let ratio = physics.velocity.y / firstCoastVel
        #expect(abs(ratio - 1.0) < 0.15)
    }

    @Test("Reversing direction mid-roll cancels opposing smoothing buffer immediately")
    func directionReversalRespondsImmediately() {
        var settings = ScrollSettings.defaults
        settings.axisMode = .verticalOnly
        settings.acceleration = 0.0
        settings.sensitivity = 1.0
        settings.smoothing = 0.8

        var physics = MomentumPhysics()
        physics.beginScrollMode(at: 1.0)

        _ = physics.handlePointerMove(rawDX: 0, rawDY: 50, at: 1.000, settings: settings)
        _ = physics.tick(at: 1.008, settings: settings)

        _ = physics.handlePointerMove(rawDX: 0, rawDY: -10, at: 1.016, settings: settings)
        let afterReversal = physics.tick(at: 1.024, settings: settings)
        let stepY = afterReversal.reduce(0.0) { $0 + $1.deltaY }
        #expect(stepY < 0, "Expected immediate negative scroll after reversing direction, got \(stepY)")
    }
}
