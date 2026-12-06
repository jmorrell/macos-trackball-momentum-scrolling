import AppKit
import CoreGraphics
import ScrollCore
import Testing

@Suite("CGEvent Scroll Bridge")
struct CGEventBridgeTests {
    @Test("Synthesized continuous scroll CGEvent preserves trackpad phases and native delta ratio in NSEvent")
    func cgEventToNSEventFidelity() throws {
        let intDeltaY: Int32 = 4
        let cgEvent = try #require(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: intDeltaY,
            wheel2: 0,
            wheel3: 0
        ))
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(intDeltaY))
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(intDeltaY) / 10.0)
        cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: ScrollPhase.none.rawValue)
        cgEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: MomentumPhase.continue.rawValue)

        // Strip Shift flag explicitly
        cgEvent.flags = CGEventFlags(rawValue: 0)

        let nsEvent = try #require(NSEvent(cgEvent: cgEvent))
        #expect(nsEvent.hasPreciseScrollingDeltas == true)
        #expect(nsEvent.momentumPhase == .changed)
        #expect(nsEvent.phase == [])
        #expect(!nsEvent.modifierFlags.contains(.shift))
        #expect(abs(nsEvent.scrollingDeltaY - 4.0) < 0.01)
        #expect(abs(nsEvent.deltaY - 0.4) < 0.02)
    }
}
