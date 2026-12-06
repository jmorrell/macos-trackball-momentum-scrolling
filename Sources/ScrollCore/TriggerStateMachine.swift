import Foundation

/// Actions emitted by `TriggerStateMachine` for `EventTapManager` to execute.
public enum TriggerAction: Equatable, Sendable {
    /// Suppress the incoming event (do not forward to target app).
    case consumeEvent
    /// Let the incoming event pass through untouched to the target app.
    case passThrough
    /// Lock cursor and begin scroll mode.
    case enterScrollMode
    /// Unlock cursor and exit scroll mode (launches momentum if flicked).
    case exitScrollMode
    /// Forward raw pointer movement into the scroll physics engine.
    case scrollMove(dx: Double, dy: Double)
    /// Re-post a synthetic tap (keyDown + keyUp) for tap-through when key was tapped without rolling.
    case replayKeyTap(keyCode: UInt16, flagsRaw: UInt64)
    /// Re-post a synthetic keyDown immediately when another key is pressed during typing rollover.
    case replayKeyDown(keyCode: UInt16, flagsRaw: UInt64)
    /// Re-post a synthetic mouse click for mouse-button tap-through.
    case replayMouseClick(buttonNumber: Int)
    /// Stop active momentum coasting (e.g. user clicked while coasting).
    case cancelMomentum
}

/// Multi-trigger state machine supporting standalone modifiers, modifier chords, modified keys
/// (e.g. `Left Option + G`), plain keys (with transparent smart tap-through + key rollover),
/// and mouse buttons (with optional modifiers), each independently configured as Hold or Toggle.
public struct TriggerStateMachine: Sendable {
    private struct ArmedHold: Equatable, Sendable {
        let kind: TriggerKind
        let downTime: Double
        let flagsRaw: UInt64
        var movedPixels: Double
    }

    /// Triggers currently active (held or toggled on).
    private var activeTriggers: Set<TriggerKind> = []
    /// Tracks which specific modifier keys are physically held right now.
    private var heldModifiers: Set<ModifierTrigger> = []
    /// Tracks modifier-chord Toggle triggers currently latched down so we only toggle once per chord press.
    private var latchedModifierToggles: Set<TriggerKind> = []
    /// Optional currently armed Hold trigger awaiting trackball motion vs quick tap-through.
    private var armedHold: ArmedHold?
    /// Keys aborted via touch-typing rollover; wait for their keyUp to pass through cleanly.
    private var rolledOverKeyCodes: Set<UInt16> = []

    /// Movement threshold (raw pixels) before an armed tap-through trigger commits to scrolling.
    private let armCommitDistance: Double = 2.0

    public var isScrollActive: Bool {
        !activeTriggers.isEmpty || armedHold != nil
    }

    /// Modifier flags belonging ONLY to currently-active Hold triggers (never Toggle or inactive triggers).
    /// This keeps e.g. `Left Shift` scrolling vertically while preserving `Cmd + Scroll` / `Ctrl + Scroll` zoom.
    public func activeHoldModifierStripMask(settings: ScrollSettings) -> UInt64 {
        var mask: UInt64 = 0
        for kind in activeTriggers {
            if let binding = settings.triggers.first(where: { $0.kind == kind }),
               binding.mode == .hold {
                mask |= kind.modifierStripMask
            }
        }
        return mask
    }

    public init() {}

    public mutating func reset() -> [TriggerAction] {
        let wasActive = isScrollActive
        activeTriggers.removeAll()
        heldModifiers.removeAll()
        latchedModifierToggles.removeAll()
        armedHold = nil
        rolledOverKeyCodes.removeAll()
        return wasActive ? [.exitScrollMode] : []
    }

    // MARK: - Modifier Key Events (flagsChanged)

    public mutating func handleFlagsChanged(
        keyCode: UInt16,
        flagsRaw: UInt64,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        // Always track physical held modifiers even if disabled so state stays accurate.
        if let mod = ModifierTrigger.from(keyCode: keyCode) {
            if mod.isDown(in: flagsRaw) {
                heldModifiers.insert(mod)
            } else {
                heldModifiers.remove(mod)
            }
        }
        // Prune any modifier whose family flag is completely cleared in flagsRaw.
        for mod in Array(heldModifiers) {
            if !mod.isDown(in: flagsRaw) {
                heldModifiers.remove(mod)
            }
        }

        guard settings.isEnabled else { return [.passThrough] }
        let wasActive = isScrollActive

        // Evaluate all modifier-only / modifier-chord triggers.
        for binding in settings.triggers {
            guard case .modifiers(let required) = binding.kind, !required.isEmpty else { continue }

            switch binding.mode {
            case .hold:
                // Allow additional modifiers (e.g. holding Control or Command before or after Left Shift
                // for macOS Accessibility Zoom) as long as all required trigger modifiers are held.
                let allRequiredHeld = required.allSatisfy { mod in
                    heldModifiers.contains(mod) && mod.isDown(in: flagsRaw)
                }
                if allRequiredHeld {
                    activeTriggers.insert(binding.kind)
                } else {
                    activeTriggers.remove(binding.kind)
                }

            case .toggle:
                let chordDown = matchesExactModifiers(required, flagsRaw: flagsRaw)
                if chordDown && !latchedModifierToggles.contains(binding.kind) {
                    latchedModifierToggles.insert(binding.kind)
                    if activeTriggers.contains(binding.kind) {
                        activeTriggers.remove(binding.kind)
                    } else {
                        activeTriggers.insert(binding.kind)
                    }
                } else if !chordDown {
                    latchedModifierToggles.remove(binding.kind)
                }
            }
        }

        return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: false)
    }

    // MARK: - Keyboard Events (keyDown / keyUp)

    public mutating func handleKeyDown(
        keyCode: UInt16,
        flagsRaw: UInt64,
        isAutoRepeat: Bool,
        at now: Double,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        guard settings.isEnabled else { return [.passThrough] }

        // Handle fast touch-typing rollover for plain regular keys (e.g. 'g' down -> 'o' down -> 'g' up).
        if let armed = armedHold,
           case .key(let armedKeyCode, let armedMods) = armed.kind,
           armedMods.isEmpty,
           keyCode != armedKeyCode {
            let wasActive = isScrollActive
            armedHold = nil
            rolledOverKeyCodes.insert(armedKeyCode)
            var actions: [TriggerAction] = []
            if wasActive && !isScrollActive {
                actions.append(.exitScrollMode)
            }
            actions.append(.replayKeyDown(keyCode: armedKeyCode, flagsRaw: armed.flagsRaw))
            actions.append(.passThrough)
            return actions
        }

        // Find matching key trigger (preferring triggers with more required modifiers first so `⇧⌘P` beats plain `P`).
        let candidates = settings.triggers
            .filter {
                if case .key(let code, _) = $0.kind { return code == keyCode }
                return false
            }
            .sorted { $0.kind.comboModifiers.count > $1.kind.comboModifiers.count }

        guard let binding = candidates.first(where: { candidate in
            let reqMods = candidate.kind.comboModifiers
            let thisActive = activeTriggers.contains(candidate.kind) || armedHold?.kind == candidate.kind
            if reqMods.isEmpty {
                // Plain key triggers pass through whenever any modifier (Cmd/Ctrl/Opt/Shift) is held
                // so shortcuts (Cmd+G) and uppercase letters (Shift+G) always type normally.
                let anyModifierMask: UInt64 = 0x100000 | 0x40000 | 0x80000 | 0x20000
                return thisActive || (flagsRaw & anyModifierMask) == 0
            } else {
                return thisActive || matchesSideAgnosticModifiers(reqMods, flagsRaw: flagsRaw)
            }
        }) else {
            return [.passThrough]
        }

        if isAutoRepeat {
            if rolledOverKeyCodes.contains(keyCode) {
                return [.passThrough]
            }
            return [.consumeEvent]
        }

        let wasActive = isScrollActive
        let thisTriggerIsHeldOrArmed = activeTriggers.contains(binding.kind) || armedHold?.kind == binding.kind

        switch binding.mode {
        case .hold:
            if !thisTriggerIsHeldOrArmed {
                if binding.kind.isPlainRegularTypingKey && activeTriggers.isEmpty {
                    armedHold = ArmedHold(kind: binding.kind, downTime: now, flagsRaw: flagsRaw, movedPixels: 0)
                } else {
                    activeTriggers.insert(binding.kind)
                }
            }
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)

        case .toggle:
            if activeTriggers.contains(binding.kind) {
                activeTriggers.remove(binding.kind)
            } else {
                activeTriggers.insert(binding.kind)
            }
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)
        }
    }

    public mutating func handleKeyUp(
        keyCode: UInt16,
        at now: Double,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        guard settings.isEnabled else { return [.passThrough] }

        if rolledOverKeyCodes.remove(keyCode) != nil {
            return [.passThrough]
        }

        let wasActive = isScrollActive

        // Release armed hold for this keyCode if present.
        if let armed = armedHold, case .key(let armedCode, _) = armed.kind, armedCode == keyCode {
            armedHold = nil
            var actions: [TriggerAction] = []
            if wasActive && !isScrollActive {
                actions.append(.exitScrollMode)
            }
            if (now - armed.downTime) <= ScrollSettings.tapThroughMaxDuration {
                actions.append(.replayKeyTap(keyCode: keyCode, flagsRaw: armed.flagsRaw))
            }
            actions.append(.consumeEvent)
            return actions
        }

        // Release any active Hold key trigger matching this keyCode (even if modifier was released first).
        var removedHold = false
        for kind in Array(activeTriggers) {
            if case .key(let code, _) = kind, code == keyCode,
               let binding = settings.triggers.first(where: { $0.kind == kind }),
               binding.mode == .hold {
                activeTriggers.remove(kind)
                removedHold = true
            }
        }
        if removedHold {
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)
        }

        // Consume keyUp for matching Toggle key triggers so apps don't see stray keyUps.
        let isToggleKey = settings.triggers.contains { binding in
            if case .key(let code, _) = binding.kind, code == keyCode, binding.mode == .toggle {
                return true
            }
            return false
        }
        return isToggleKey ? [.consumeEvent] : [.passThrough]
    }

    // MARK: - Mouse Button Events

    public mutating func handleMouseButtonDown(
        buttonNumber: Int,
        flagsRaw: UInt64 = 0,
        at now: Double,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        guard settings.isEnabled else { return [.passThrough] }

        let candidates = settings.triggers
            .filter {
                if case .mouseButton(let btn, _) = $0.kind { return btn == buttonNumber }
                return false
            }
            .sorted { $0.kind.comboModifiers.count > $1.kind.comboModifiers.count }

        guard let binding = candidates.first(where: { candidate in
            let reqMods = candidate.kind.comboModifiers
            if reqMods.isEmpty { return true }
            return matchesSideAgnosticModifiers(reqMods, flagsRaw: flagsRaw)
        }) else {
            return [.cancelMomentum, .passThrough]
        }

        let wasActive = isScrollActive
        let thisActive = activeTriggers.contains(binding.kind) || armedHold?.kind == binding.kind

        switch binding.mode {
        case .hold:
            if !thisActive {
                if binding.kind.comboModifiers.isEmpty && activeTriggers.isEmpty {
                    armedHold = ArmedHold(kind: binding.kind, downTime: now, flagsRaw: 0, movedPixels: 0)
                } else {
                    activeTriggers.insert(binding.kind)
                }
            }
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)

        case .toggle:
            if activeTriggers.contains(binding.kind) {
                activeTriggers.remove(binding.kind)
            } else {
                activeTriggers.insert(binding.kind)
            }
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)
        }
    }

    public mutating func handleMouseButtonUp(
        buttonNumber: Int,
        at now: Double,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        guard settings.isEnabled else { return [.passThrough] }
        let wasActive = isScrollActive

        if let armed = armedHold, case .mouseButton(let btn, _) = armed.kind, btn == buttonNumber {
            armedHold = nil
            var actions: [TriggerAction] = []
            if wasActive && !isScrollActive {
                actions.append(.exitScrollMode)
            }
            if (now - armed.downTime) <= ScrollSettings.tapThroughMaxDuration {
                actions.append(.replayMouseClick(buttonNumber: buttonNumber))
            }
            actions.append(.consumeEvent)
            return actions
        }

        var removedHold = false
        for kind in Array(activeTriggers) {
            if case .mouseButton(let btn, _) = kind, btn == buttonNumber,
               let binding = settings.triggers.first(where: { $0.kind == kind }),
               binding.mode == .hold {
                activeTriggers.remove(kind)
                removedHold = true
            }
        }
        if removedHold {
            return transitionActions(wasActive: wasActive, nowActive: isScrollActive, consume: true)
        }

        let isToggleButton = settings.triggers.contains { binding in
            if case .mouseButton(let btn, _) = binding.kind, btn == buttonNumber, binding.mode == .toggle {
                return true
            }
            return false
        }
        return isToggleButton ? [.consumeEvent] : [.passThrough]
    }

    // MARK: - Pointer Movement

    public mutating func handleMouseMoved(
        dx: Double,
        dy: Double,
        settings: ScrollSettings
    ) -> [TriggerAction] {
        guard settings.isEnabled else { return [.passThrough] }

        if var armed = armedHold {
            armed.movedPixels += hypot(dx, dy)
            if armed.movedPixels >= armCommitDistance {
                activeTriggers.insert(armed.kind)
                armedHold = nil
                return [.scrollMove(dx: dx, dy: dy), .consumeEvent]
            } else {
                armedHold = armed
                return [.consumeEvent]
            }
        }

        if !activeTriggers.isEmpty {
            return [.scrollMove(dx: dx, dy: dy), .consumeEvent]
        }

        return [.passThrough]
    }

    // MARK: - Helpers

    /// True iff all `required` specific modifiers are down AND no extraneous modifier families are down.
    private func matchesExactModifiers(_ required: [ModifierTrigger], flagsRaw: UInt64) -> Bool {
        guard !required.isEmpty else { return false }

        // Every required specific modifier must be physically held (tracked via keyCode or device side bit).
        for mod in required {
            if !heldModifiers.contains(mod) && !mod.isDown(in: flagsRaw) {
                return false
            }
            if !mod.isDown(in: flagsRaw) {
                return false
            }
        }

        // Reject if an unrelated modifier family (Cmd/Ctrl/Opt/Shift/Fn) is also pressed,
        // e.g. Cmd+Shift shouldn't accidentally trigger a plain Left Shift scroll.
        let allowedFamilyMask = required.reduce(UInt64(0)) { $0 | $1.cgFlagMaskRaw }
        let allModifierFamilies: UInt64 = 0x20000 | 0x40000 | 0x80000 | 0x100000 | 0x800000
        let extraneousMask = allModifierFamilies & ~allowedFamilyMask
        return (flagsRaw & extraneousMask) == 0
    }

    /// True iff the exact set of side-agnostic modifier families (`⌃`, `⌥`, `⇧`, `⌘`, `fn`) is held.
    private func matchesSideAgnosticModifiers(_ required: [ModifierFlag], flagsRaw: UInt64) -> Bool {
        guard !required.isEmpty else { return false }
        let requiredMask = required.reduce(UInt64(0)) { $0 | $1.cgFlagMaskRaw }
        let allModifierFamilies: UInt64 = 0x20000 | 0x40000 | 0x80000 | 0x100000 | 0x800000
        return (flagsRaw & allModifierFamilies) == requiredMask
    }

    private func transitionActions(wasActive: Bool, nowActive: Bool, consume: Bool) -> [TriggerAction] {
        var actions: [TriggerAction] = []
        if !wasActive && nowActive {
            actions.append(.enterScrollMode)
        } else if wasActive && !nowActive {
            actions.append(.exitScrollMode)
        }
        actions.append(consume ? .consumeEvent : .passThrough)
        return actions
    }
}
