import Foundation
import ScrollCore
import Testing

@Suite("TriggerStateMachine")
struct TriggerStateMachineTests {
    @Test("Side-specific Left Shift enters/exits cleanly and ignores Right Shift")
    func leftShiftSpecific() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold)]

        // Right Shift with hardware side bit (0x04)
        let rightShiftFlags = ModifierTrigger.rightShift.cgFlagMaskRaw | (ModifierTrigger.rightShift.deviceSideMaskRaw ?? 0)
        let rightShiftDown = machine.handleFlagsChanged(
            keyCode: 0x3C,
            flagsRaw: rightShiftFlags,
            settings: settings
        )
        #expect(rightShiftDown == [.passThrough])
        #expect(!machine.isScrollActive)

        // Left Shift with hardware side bit (0x02)
        let leftShiftFlags = ModifierTrigger.leftShift.cgFlagMaskRaw | (ModifierTrigger.leftShift.deviceSideMaskRaw ?? 0)
        let leftShiftDown = machine.handleFlagsChanged(
            keyCode: 0x38,
            flagsRaw: leftShiftFlags,
            settings: settings
        )
        #expect(leftShiftDown == [.enterScrollMode, .passThrough])
        #expect(machine.isScrollActive)

        let move = machine.handleMouseMoved(dx: 0, dy: 10, settings: settings)
        #expect(move == [.scrollMove(dx: 0, dy: 10), .consumeEvent])

        let leftShiftUp = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: 0, settings: settings)
        #expect(leftShiftUp == [.exitScrollMode, .passThrough])
        #expect(!machine.isScrollActive)
    }

    @Test("Modifier chord (Left Control + Left Option) activates only when both are held")
    func modifierChord() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .modifiers([.leftControl, .leftOption]), mode: .hold)]

        let ctrlFlags = ModifierTrigger.leftControl.cgFlagMaskRaw | (ModifierTrigger.leftControl.deviceSideMaskRaw ?? 0)
        let optFlags = ModifierTrigger.leftOption.cgFlagMaskRaw | (ModifierTrigger.leftOption.deviceSideMaskRaw ?? 0)

        let onlyCtrl = machine.handleFlagsChanged(keyCode: 0x3B, flagsRaw: ctrlFlags, settings: settings)
        #expect(onlyCtrl == [.passThrough])
        #expect(!machine.isScrollActive)

        let bothDown = machine.handleFlagsChanged(keyCode: 0x3A, flagsRaw: ctrlFlags | optFlags, settings: settings)
        #expect(bothDown == [.enterScrollMode, .passThrough])
        #expect(machine.isScrollActive)

        let optReleased = machine.handleFlagsChanged(keyCode: 0x3A, flagsRaw: ctrlFlags, settings: settings)
        #expect(optReleased == [.exitScrollMode, .passThrough])
        #expect(!machine.isScrollActive)
    }

    @Test("Modified key trigger (⇧⌘P) works with EITHER Left or Right modifiers and ignores plain P")
    func modifiedKeyTrigger() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        let binding = TriggerBinding(kind: .key(keyCode: 0x23, modifiers: [.shift, .command]), mode: .hold)
        settings.triggers = [binding]
        #expect(binding.kind.displayName == "⇧⌘P")

        // Plain 'p' passes straight through!
        let plainP = machine.handleKeyDown(keyCode: 0x23, flagsRaw: 0, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(plainP == [.passThrough])
        #expect(!machine.isScrollActive)

        // Works with Right Shift + Right Command!
        let rightComboFlags =
            ModifierTrigger.rightShift.cgFlagMaskRaw | (ModifierTrigger.rightShift.deviceSideMaskRaw ?? 0) |
            ModifierTrigger.rightCommand.cgFlagMaskRaw | (ModifierTrigger.rightCommand.deviceSideMaskRaw ?? 0)
        let comboDown = machine.handleKeyDown(keyCode: 0x23, flagsRaw: rightComboFlags, isAutoRepeat: false, at: 1.1, settings: settings)
        #expect(comboDown == [.enterScrollMode, .consumeEvent])
        #expect(machine.isScrollActive)

        let move = machine.handleMouseMoved(dx: 0, dy: 14, settings: settings)
        #expect(move == [.scrollMove(dx: 0, dy: 14), .consumeEvent])

        let pUp = machine.handleKeyUp(keyCode: 0x23, at: 1.4, settings: settings)
        #expect(pUp == [.exitScrollMode, .consumeEvent])
        #expect(!machine.isScrollActive)
    }

    @Test("Multiple simultaneous triggers (Hold + Toggle) operate independently")
    func multipleTriggersHoldAndToggle() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [
            TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold),
            TriggerBinding(kind: .key(keyCode: 0x71), mode: .toggle), // F15
            TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold)    // G
        ]

        let f15On = machine.handleKeyDown(keyCode: 0x71, flagsRaw: 0, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(f15On == [.enterScrollMode, .consumeEvent])
        #expect(machine.isScrollActive)

        let leftShiftFlags = ModifierTrigger.leftShift.cgFlagMaskRaw | (ModifierTrigger.leftShift.deviceSideMaskRaw ?? 0)
        let shiftDown = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: leftShiftFlags, settings: settings)
        #expect(shiftDown == [.passThrough])
        let shiftUp = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: 0, settings: settings)
        #expect(shiftUp == [.passThrough])
        #expect(machine.isScrollActive)

        let f15Off = machine.handleKeyDown(keyCode: 0x71, flagsRaw: 0, isAutoRepeat: false, at: 2.0, settings: settings)
        #expect(f15Off == [.exitScrollMode, .consumeEvent])
        #expect(!machine.isScrollActive)
    }

    @Test("Regular key 'g' supports Hold-to-Scroll AND transparent quick Tap-Through")
    func regularKeyTapThroughAndScroll() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold)]

        let down1 = machine.handleKeyDown(keyCode: 0x05, flagsRaw: 0, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(down1 == [.enterScrollMode, .consumeEvent])

        let up1 = machine.handleKeyUp(keyCode: 0x05, at: 1.08, settings: settings)
        #expect(up1 == [.exitScrollMode, .replayKeyTap(keyCode: 0x05, flagsRaw: 0), .consumeEvent])
        #expect(!machine.isScrollActive)

        _ = machine.handleKeyDown(keyCode: 0x05, flagsRaw: 0, isAutoRepeat: false, at: 2.0, settings: settings)
        let rep = machine.handleKeyDown(keyCode: 0x05, flagsRaw: 0, isAutoRepeat: true, at: 2.05, settings: settings)
        #expect(rep == [.consumeEvent])

        let scroll = machine.handleMouseMoved(dx: 0, dy: 12, settings: settings)
        #expect(scroll == [.scrollMove(dx: 0, dy: 12), .consumeEvent])

        let up2 = machine.handleKeyUp(keyCode: 0x05, at: 2.15, settings: settings)
        #expect(up2 == [.exitScrollMode, .consumeEvent])
    }

    @Test("Touch-typing key rollover ('g' down -> 'o' down -> 'g' up) replays 'g' in order")
    func typingKeyRollover() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold)]

        _ = machine.handleKeyDown(keyCode: 0x05, flagsRaw: 0, isAutoRepeat: false, at: 1.00, settings: settings)

        let oDown = machine.handleKeyDown(keyCode: 0x1F, flagsRaw: 0, isAutoRepeat: false, at: 1.04, settings: settings)
        #expect(oDown == [.exitScrollMode, .replayKeyDown(keyCode: 0x05, flagsRaw: 0), .passThrough])
        #expect(!machine.isScrollActive)

        let gUp = machine.handleKeyUp(keyCode: 0x05, at: 1.08, settings: settings)
        #expect(gUp == [.passThrough])
    }

    @Test("Cmd+G shortcut passes straight through when 'g' is a trigger")
    func shortcutPassesThrough() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold)]

        let cmdFlag: UInt64 = 0x100000
        let cmdG = machine.handleKeyDown(keyCode: 0x05, flagsRaw: cmdFlag, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(cmdG == [.passThrough])
        #expect(!machine.isScrollActive)
    }

    @Test("F15 Toggle mode toggles on and off")
    func f15ToggleMode() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [TriggerBinding(kind: .key(keyCode: 0x71), mode: .toggle)]

        let down1 = machine.handleKeyDown(keyCode: 0x71, flagsRaw: 0, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(down1 == [.enterScrollMode, .consumeEvent])
        let up1 = machine.handleKeyUp(keyCode: 0x71, at: 1.05, settings: settings)
        #expect(up1 == [.consumeEvent])
        #expect(machine.isScrollActive)

        let down2 = machine.handleKeyDown(keyCode: 0x71, flagsRaw: 0, isAutoRepeat: false, at: 2.0, settings: settings)
        #expect(down2 == [.exitScrollMode, .consumeEvent])
        #expect(!machine.isScrollActive)
    }

    @Test("Only active Hold trigger modifiers are stripped so Cmd+Scroll zoom works with G, Toggle ⇧⌘P, or Left Shift+Cmd")
    func activeHoldModifierStrippingPreservesZoom() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [
            TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold),                              // G (Hold)
            TriggerBinding(kind: .key(keyCode: 0x23, modifiers: [.shift, .command]), mode: .toggle), // ⇧⌘P (Toggle)
            TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold)                          // Left Shift (Hold)
        ]

        // 1. Toggle ⇧⌘P ON -> must NOT strip Command or Shift while scrolling in Toggle mode!
        let comboFlags = ModifierFlag.shift.cgFlagMaskRaw | ModifierFlag.command.cgFlagMaskRaw
        _ = machine.handleKeyDown(keyCode: 0x23, flagsRaw: comboFlags, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(machine.isScrollActive)
        #expect(machine.activeHoldModifierStripMask(settings: settings) == 0)

        // Toggle ⇧⌘P OFF
        _ = machine.handleKeyDown(keyCode: 0x23, flagsRaw: comboFlags, isAutoRepeat: false, at: 1.2, settings: settings)
        #expect(!machine.isScrollActive)

        // 2. Hold Left Shift, then also press Command (for Cmd+Scroll zoom) -> stays active, strips ONLY Shift!
        let leftShiftFlags = ModifierTrigger.leftShift.cgFlagMaskRaw | (ModifierTrigger.leftShift.deviceSideMaskRaw ?? 0)
        _ = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: leftShiftFlags, settings: settings)
        #expect(machine.isScrollActive)
        #expect(machine.activeHoldModifierStripMask(settings: settings) == ModifierFlag.shift.cgFullStripMaskRaw)

        let leftShiftPlusCmd = leftShiftFlags | ModifierFlag.command.cgFlagMaskRaw
        _ = machine.handleFlagsChanged(keyCode: 0x37, flagsRaw: leftShiftPlusCmd, settings: settings)
        #expect(machine.isScrollActive)
        #expect(machine.activeHoldModifierStripMask(settings: settings) == ModifierFlag.shift.cgFullStripMaskRaw)

        // Release both
        _ = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: ModifierFlag.command.cgFlagMaskRaw, settings: settings)
        _ = machine.handleFlagsChanged(keyCode: 0x37, flagsRaw: 0, settings: settings)
        #expect(!machine.isScrollActive)

        // 3. Hold Control FIRST, then Left Shift SECOND (Ctrl+Shift+Scroll zoom) -> activates & strips ONLY Shift!
        let ctrlFlags = ModifierTrigger.leftControl.cgFlagMaskRaw | (ModifierTrigger.leftControl.deviceSideMaskRaw ?? 0)
        _ = machine.handleFlagsChanged(keyCode: 0x3B, flagsRaw: ctrlFlags, settings: settings)
        #expect(!machine.isScrollActive)

        _ = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: ctrlFlags | leftShiftFlags, settings: settings)
        #expect(machine.isScrollActive)
        #expect(machine.activeHoldModifierStripMask(settings: settings) == ModifierFlag.shift.cgFullStripMaskRaw)
    }

    @Test("Typing capital 'G' (Left Shift + G or Right Shift + G) passes through even when both Left Shift and G are triggers")
    func capitalGPassesThroughWithBothTriggers() {
        var machine = TriggerStateMachine()
        var settings = ScrollSettings.defaults
        settings.triggers = [
            TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold),
            TriggerBinding(kind: .key(keyCode: 0x05), mode: .hold) // G
        ]

        // 1. Left Shift + G -> G must pass through immediately!
        let leftShiftFlags = ModifierTrigger.leftShift.cgFlagMaskRaw | (ModifierTrigger.leftShift.deviceSideMaskRaw ?? 0)
        _ = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: leftShiftFlags, settings: settings)
        let gDownLeft = machine.handleKeyDown(keyCode: 0x05, flagsRaw: leftShiftFlags, isAutoRepeat: false, at: 1.0, settings: settings)
        #expect(gDownLeft == [.passThrough])
        let gUpLeft = machine.handleKeyUp(keyCode: 0x05, at: 1.05, settings: settings)
        #expect(gUpLeft == [.passThrough])
        _ = machine.handleFlagsChanged(keyCode: 0x38, flagsRaw: 0, settings: settings)

        // 2. Right Shift + G -> G must pass through immediately!
        let rightShiftFlags = ModifierTrigger.rightShift.cgFlagMaskRaw | (ModifierTrigger.rightShift.deviceSideMaskRaw ?? 0)
        _ = machine.handleFlagsChanged(keyCode: 0x3C, flagsRaw: rightShiftFlags, settings: settings)
        let gDownRight = machine.handleKeyDown(keyCode: 0x05, flagsRaw: rightShiftFlags, isAutoRepeat: false, at: 2.0, settings: settings)
        #expect(gDownRight == [.passThrough])
        let gUpRight = machine.handleKeyUp(keyCode: 0x05, at: 2.05, settings: settings)
        #expect(gUpRight == [.passThrough])
    }
}
