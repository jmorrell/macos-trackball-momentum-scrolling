import CoreGraphics
import Foundation
import ScrollCore

/// Synthesizes native macOS continuous trackpad-style scroll events and tap-through key/click events.
final class ScrollEventEmitter: @unchecked Sendable {
    /// Magic marker stored in `eventSourceUserData` so our own event tap always ignores synthetic events.
    static let syntheticEventTag: Int64 = 0x5442_5343_524F_4C4C // "TBSCROLL"

    init() {}

    static func isSynthetic(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == syntheticEventTag
    }

    /// Posts a continuous pixel-unit scroll event with authentic macOS scroll/momentum phases.
    ///
    /// - Parameters:
    ///   - emission: The physics step to emit.
    ///   - stripModifierMask: Trigger modifier flags to clear from `event.flags` so holding e.g. Shift
    ///     doesn't turn vertical scroll into horizontal scroll, and Command doesn't trigger zoom.
    func postScroll(_ emission: ScrollEmission, stripModifierMask: UInt64) {
        let isPhaseBoundary = (
            emission.scrollPhase == .began ||
            emission.scrollPhase == .ended ||
            emission.momentumPhase == .begin ||
            emission.momentumPhase == .end
        )
        if !isPhaseBoundary && emission.intDeltaX == 0 && emission.intDeltaY == 0 {
            return
        }

        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: emission.intDeltaY,
            wheel2: emission.intDeltaX,
            wheel3: 0
        ) else {
            return
        }

        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        // Mark continuous trackpad-style stream so macOS apps enable smooth scrolling and bounce.
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)

        // Match macOS native convention: pointDelta is in pixels (sub-pixel residual accumulated),
        // while fixedPtDelta is in lines (~pointDelta / 10.0).
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(emission.intDeltaY))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(emission.intDeltaX))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(emission.intDeltaY) / 10.0)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(emission.intDeltaX) / 10.0)

        // Set native Apple scroll gesture and momentum phases.
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: emission.scrollPhase.rawValue)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: emission.momentumPhase.rawValue)

        // Propagate live hardware modifier flags (e.g. Control / Command for macOS Accessibility Zoom),
        // stripping only the currently-held Hold trigger's own modifier (e.g. Shift).
        let liveFlagsRaw = CGEventSource.flagsState(.hidSystemState).rawValue
        let cleanedRaw = liveFlagsRaw & ~stripModifierMask
        event.flags = CGEventFlags(rawValue: cleanedRaw)

        // Post at `.cghidEventTap` so macOS system-level handlers (like Accessibility Control/Command+Scroll Zoom)
        // receive the scroll events just like hardware Magic Trackpad gestures.
        event.post(tap: .cghidEventTap)
    }

    func replayKeyTap(keyCode: UInt16, flagsRaw: UInt64) {
        replayKey(keyCode: keyCode, keyDown: true, flagsRaw: flagsRaw)
        replayKey(keyCode: keyCode, keyDown: false, flagsRaw: flagsRaw)
    }

    func replayKeyDown(keyCode: UInt16, flagsRaw: UInt64) {
        replayKey(keyCode: keyCode, keyDown: true, flagsRaw: flagsRaw)
    }

    private func replayKey(keyCode: UInt16, keyDown: Bool, flagsRaw: UInt64) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown) else {
            return
        }
        event.flags = CGEventFlags(rawValue: flagsRaw)
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        event.post(tap: .cgSessionEventTap)
    }

    func replayMouseClick(buttonNumber: Int, at location: CGPoint) {
        let button = CGMouseButton(rawValue: UInt32(buttonNumber)) ?? .center
        guard let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseDown,
            mouseCursorPosition: location,
            mouseButton: button
        ), let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseUp,
            mouseCursorPosition: location,
            mouseButton: button
        ) else {
            return
        }

        down.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber))
        up.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber))
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
