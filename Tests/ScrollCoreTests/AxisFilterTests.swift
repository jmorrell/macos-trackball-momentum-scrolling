import Foundation
import ScrollCore
import Testing

@Suite("AxisFilter")
struct AxisFilterTests {
    @Test("VerticalOnly always suppresses horizontal delta")
    func verticalOnly() {
        var filter = AxisFilter()
        let out = filter.filter(rawDX: 12, rawDY: 5, smoothing: 0, axisMode: .verticalOnly)
        #expect(out == Vec2(x: 0, y: 5))
    }

    @Test("SmartAxisLock locks vertical and suppresses incidental horizontal drift")
    func smartAxisLockVertical() {
        var filter = AxisFilter()
        _ = filter.filter(rawDX: 1, rawDY: 8, smoothing: 0, axisMode: .smartLock)
        #expect(filter.lockedAxis == .vertical)

        // Subsequent incidental horizontal wobble is suppressed during this vertical stroke
        let out = filter.filter(rawDX: 3, rawDY: 6, smoothing: 0, axisMode: .smartLock)
        #expect(out == Vec2(x: 0, y: 6))
    }

    @Test("SmartAxisLock allows free 2D when deliberate diagonal stroke")
    func smartAxisLockDiagonal() {
        var filter = AxisFilter()
        let out = filter.filter(rawDX: 6, rawDY: 6, smoothing: 0, axisMode: .smartLock)
        #expect(filter.lockedAxis == .free)
        #expect(out == Vec2(x: 6, y: 6))
    }

    @Test("Zero smoothing passes raw deltas with zero lag")
    func zeroSmoothingNoLag() {
        var filter = AxisFilter()
        let out = filter.filter(rawDX: 3.5, rawDY: -7.25, smoothing: 0.0, axisMode: .free2D)
        #expect(out == Vec2(x: 3.5, y: -7.25))
    }
}
