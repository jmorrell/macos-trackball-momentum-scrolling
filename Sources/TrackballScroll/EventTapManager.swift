import AppKit
import CoreGraphics
import Foundation
import os
import QuartzCore
import ScrollCore

public struct EngineRuntimeStatus: Equatable, Sendable {
    public var isTapRunning: Bool
    public var isScrollActive: Bool
    public var isCoasting: Bool
    public var tapRecoveryCount: Int
    public var lastError: String?

    public static let stopped = EngineRuntimeStatus(
        isTapRunning: false,
        isScrollActive: false,
        isCoasting: false,
        tapRecoveryCount: 0,
        lastError: nil
    )
}

/// Manages the global `CGEventTap` and 120Hz physics timer on a single dedicated high-priority thread.
///
/// Key reliability guarantees:
/// - All mutable state (`physics`, `trigger`, `cursorLocked`) lives strictly on the tap thread -> zero data races.
/// - Dedicated thread keeps `CGEventTap` isolated from main-thread UI hiccups.
/// - Automatically recovers from `tapDisabledByTimeout`, `tapDisabledByUserInput`, and sleep/wake cycles.
/// - Always restores mouse-cursor association on release, sleep, lock, tap disable, or app quit.
final class EventTapManager: @unchecked Sendable {
    // Shared thread-safe configuration snapshot read by the tap thread.
    private struct SharedConfig: Sendable {
        var settings: ScrollSettings
        var isRecordingTrigger: Bool = false
    }

    private let sharedConfig: OSAllocatedUnfairLock<SharedConfig>

    // Callbacks invoked on main thread.
    var onStatusChange: (@MainActor @Sendable (EngineRuntimeStatus) -> Void)?
    var onTriggerRecorded: (@MainActor @Sendable (TriggerKind?) -> Void)?
    var onRecordingModifiersChange: (@MainActor @Sendable ([ModifierTrigger]) -> Void)?

    // Dedicated thread & run loop handles (protected by lifecycleLock).
    private let lifecycleLock = NSLock()
    private var workerThread: Thread?
    private var workerRunLoop: CFRunLoop?
    private var isStartingOrRunning = false

    // State owned EXCLUSIVELY by workerThread while running:
    private var eventTap: CFMachPort?
    private var tapRunLoopSource: CFRunLoopSource?
    private var physicsTimer: CFRunLoopTimer?
    private var triggerMachine = TriggerStateMachine()
    private var physics = MomentumPhysics()
    private let emitter = ScrollEventEmitter()
    private var cursorLocked = false
    private var lastAnchorPoint = CGPoint.zero
    private var lastReportedStatus = EngineRuntimeStatus.stopped
    private var tapRecoveryCount = 0
    private var recordingHeldModifiers: Set<ModifierTrigger> = []
    private var recordingPeakModifiers: [ModifierTrigger] = []

    // Sleep / wake / screen-lock observers on main thread.
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenLockObservers: [NSObjectProtocol] = []

    init(initialSettings: ScrollSettings) {
        self.sharedConfig = OSAllocatedUnfairLock(initialState: SharedConfig(settings: initialSettings))
        installSystemObservers()
    }

    deinit {
        stop()
        removeSystemObservers()
        // Final safety net to guarantee the user's cursor is never left disassociated.
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
    }

    // MARK: - Public API (callable from MainActor)

    func updateSettings(_ newSettings: ScrollSettings) {
        let shouldReset: Bool = sharedConfig.withLock { state in
            let changedTriggerOrEnabled = (state.settings.triggers != newSettings.triggers) ||
                (!newSettings.isEnabled && state.settings.isEnabled)
            state.settings = newSettings
            return changedTriggerOrEnabled
        }

        if shouldReset {
            performOnWorkerRunLoop { [weak self] in
                self?.resetActiveStateOnWorker()
            }
        }
    }

    func setRecordingTrigger(_ recording: Bool) {
        sharedConfig.withLock { state in
            state.isRecordingTrigger = recording
        }
        performOnWorkerRunLoop { [weak self] in
            guard let self else { return }
            self.recordingHeldModifiers.removeAll()
            self.recordingPeakModifiers.removeAll()
            self.publishRecordingModifiers([])
            if recording {
                self.resetActiveStateOnWorker()
            }
        }
    }

    func start() {
        lifecycleLock.lock()
        guard !isStartingOrRunning else {
            lifecycleLock.unlock()
            return
        }
        isStartingOrRunning = true
        let thread = Thread { [weak self] in
            self?.runWorkerLoop()
        }
        thread.name = "com.jmorrell.TrackballScroll.EventTap"
        thread.qualityOfService = .userInteractive
        workerThread = thread
        lifecycleLock.unlock()

        thread.start()
    }

    func stop() {
        lifecycleLock.lock()
        let runLoop = workerRunLoop
        isStartingOrRunning = false
        lifecycleLock.unlock()

        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.teardownOnWorker()
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        } else {
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        }
    }

    /// Emergency cursor unlock safe to call during termination or sleep.
    func forceSafetyUnlock() {
        Self.restoreLocalEventSuppression()
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        performOnWorkerRunLoop { [weak self] in
            self?.resetActiveStateOnWorker()
        }
    }

    static func restoreLocalEventSuppression(at point: CGPoint? = nil) {
        let target = point ?? CGEvent(source: nil)?.location
        if let source = CGEventSource(stateID: .combinedSessionState) {
            source.localEventsSuppressionInterval = 0.0
            if let target {
                CGWarpMouseCursorPosition(target)
            }
            source.localEventsSuppressionInterval = 0.25
        }
    }

    // MARK: - Dedicated Event-Tap Thread

    private func runWorkerLoop() {
        let currentRunLoop = CFRunLoopGetCurrent()
        lifecycleLock.lock()
        workerRunLoop = currentRunLoop
        lifecycleLock.unlock()

        let eventTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .keyDown,
            .keyUp,
            .flagsChanged,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .otherMouseUp
        ]
        let mask: CGEventMask = eventTypes.reduce(0) { acc, eventType in
            acc | (CGEventMask(1) << eventType.rawValue)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<EventTapManager>.fromOpaque(userInfo).takeUnretainedValue()
                return manager.handleEventOnWorker(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            lifecycleLock.lock()
            workerRunLoop = nil
            workerThread = nil
            isStartingOrRunning = false
            lifecycleLock.unlock()

            publishStatus(EngineRuntimeStatus(
                isTapRunning: false,
                isScrollActive: false,
                isCoasting: false,
                tapRecoveryCount: tapRecoveryCount,
                lastError: "Accessibility permission required to start scroll engine."
            ))
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        tapRunLoopSource = source

        publishStatus(EngineRuntimeStatus(
            isTapRunning: true,
            isScrollActive: false,
            isCoasting: false,
            tapRecoveryCount: tapRecoveryCount,
            lastError: nil
        ))

        CFRunLoopRun()

        // Cleanup after CFRunLoopStop.
        teardownOnWorker()

        lifecycleLock.lock()
        workerRunLoop = nil
        workerThread = nil
        isStartingOrRunning = false
        lifecycleLock.unlock()

        publishStatus(.stopped)
    }

    private func teardownOnWorker() {
        stopPhysicsTimerOnWorker()
        resetActiveStateOnWorker()

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = tapRunLoopSource, let runLoop = workerRunLoop {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            tapRunLoopSource = nil
        }
    }

    private func performOnWorkerRunLoop(_ block: @escaping @Sendable () -> Void) {
        lifecycleLock.lock()
        let runLoop = workerRunLoop
        lifecycleLock.unlock()

        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - Event Tap Callback (Worker Thread Only)

    private func handleEventOnWorker(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // 1. Auto-recover immediately if macOS temporarily disabled the tap.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetActiveStateOnWorker()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                tapRecoveryCount += 1
            }
            publishCurrentStatusOnWorker()
            return Unmanaged.passUnretained(event)
        }

        // 2. Always pass through our own synthetic scroll / tap-through events untouched.
        if ScrollEventEmitter.isSynthetic(event) {
            return Unmanaged.passUnretained(event)
        }

        let config = sharedConfig.withLock { $0 }

        // 3. Interactive Trigger Recording mode.
        if config.isRecordingTrigger {
            return handleRecordingEventOnWorker(type: type, event: event)
        }

        let settings = config.settings
        guard settings.isEnabled else {
            if cursorLocked || physics.needsTimer {
                resetActiveStateOnWorker()
            }
            return Unmanaged.passUnretained(event)
        }

        let now = CACurrentMediaTime()
        let actions: [TriggerAction]

        switch type {
        case .flagsChanged:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            actions = triggerMachine.handleFlagsChanged(
                keyCode: keyCode,
                flagsRaw: event.flags.rawValue,
                settings: settings
            )

        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            actions = triggerMachine.handleKeyDown(
                keyCode: keyCode,
                flagsRaw: event.flags.rawValue,
                isAutoRepeat: isRepeat,
                at: now,
                settings: settings
            )

        case .keyUp:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            actions = triggerMachine.handleKeyUp(
                keyCode: keyCode,
                at: now,
                settings: settings
            )

        case .leftMouseDown:
            actions = triggerMachine.handleMouseButtonDown(buttonNumber: 0, flagsRaw: event.flags.rawValue, at: now, settings: settings)

        case .rightMouseDown:
            actions = triggerMachine.handleMouseButtonDown(buttonNumber: 1, flagsRaw: event.flags.rawValue, at: now, settings: settings)

        case .otherMouseDown:
            let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            actions = triggerMachine.handleMouseButtonDown(buttonNumber: btn, flagsRaw: event.flags.rawValue, at: now, settings: settings)

        case .otherMouseUp:
            let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            actions = triggerMachine.handleMouseButtonUp(buttonNumber: btn, at: now, settings: settings)

        case .mouseMoved, .otherMouseDragged, .leftMouseDragged, .rightMouseDragged:
            if triggerMachine.isScrollActive {
                let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
                let dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
                actions = triggerMachine.handleMouseMoved(dx: dx, dy: dy, settings: settings)
            } else {
                lastAnchorPoint = event.location
                return Unmanaged.passUnretained(event)
            }

        default:
            return Unmanaged.passUnretained(event)
        }

        var shouldConsume = false
        let stripMask = settings.triggerModifierStripMask

        for action in actions {
            switch action {
            case .consumeEvent:
                shouldConsume = true

            case .passThrough:
                break

            case .enterScrollMode:
                lastAnchorPoint = CGEvent(source: nil)?.location ?? event.location
                lockCursorOnWorker()
                let catchEmissions = physics.beginScrollMode(at: now)
                emitAll(catchEmissions, stripModifierMask: stripMask)

            case .exitScrollMode:
                unlockCursorOnWorker()
                let emissions = physics.handleTriggerReleased(at: now, settings: settings)
                emitAll(emissions, stripModifierMask: stripMask)

            case .scrollMove(let dx, let dy):
                let emissions = physics.handlePointerMove(rawDX: dx, rawDY: dy, at: now, settings: settings)
                emitAll(emissions, stripModifierMask: stripMask)

            case .replayKeyTap(let keyCode, let flagsRaw):
                emitter.replayKeyTap(keyCode: keyCode, flagsRaw: flagsRaw)

            case .replayKeyDown(let keyCode, let flagsRaw):
                emitter.replayKeyDown(keyCode: keyCode, flagsRaw: flagsRaw)

            case .replayMouseClick(let buttonNumber):
                emitter.replayMouseClick(buttonNumber: buttonNumber, at: lastAnchorPoint)

            case .cancelMomentum:
                let emissions = physics.cancelMomentum()
                emitAll(emissions, stripModifierMask: stripMask)
            }
        }

        if cursorLocked && (type == .mouseMoved || type == .otherMouseDragged || type == .leftMouseDragged || type == .rightMouseDragged) {
            CGWarpMouseCursorPosition(lastAnchorPoint)
        }

        syncPhysicsTimerOnWorker()
        publishCurrentStatusOnWorker()

        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }

    private func handleRecordingEventOnWorker(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        switch type {
        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let activeFlags = ModifierFlag.activeFlags(in: event.flags.rawValue)
            if keyCode == 0x35 && activeFlags.isEmpty {
                // Plain Escape cancels recording.
                finishRecordingOnWorker(nil)
                return nil
            }
            finishRecordingOnWorker(.key(keyCode: keyCode, modifiers: activeFlags))
            return nil

        case .flagsChanged:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if let mod = ModifierTrigger.from(keyCode: keyCode) {
                if mod.isDown(in: event.flags.rawValue) {
                    recordingHeldModifiers.insert(mod)
                    // Track the fullest modifier chord reached during this hold.
                    let current = ModifierTrigger.canonical(Array(recordingHeldModifiers))
                    if current.count >= recordingPeakModifiers.count {
                        recordingPeakModifiers = current
                    }
                    publishRecordingModifiers(recordingPeakModifiers)
                } else {
                    recordingHeldModifiers.remove(mod)
                    if !recordingPeakModifiers.isEmpty {
                        // Released modifier without pressing a key/mouse button -> commit standalone modifier / chord!
                        finishRecordingOnWorker(.modifiers(recordingPeakModifiers))
                    }
                }
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseDown:
            let btn = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if btn >= 2 {
                let activeFlags = ModifierFlag.activeFlags(in: event.flags.rawValue)
                finishRecordingOnWorker(.mouseButton(buttonNumber: btn, modifiers: activeFlags))
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func finishRecordingOnWorker(_ recorded: TriggerKind?) {
        sharedConfig.withLock { $0.isRecordingTrigger = false }
        recordingHeldModifiers.removeAll()
        recordingPeakModifiers.removeAll()
        publishRecordingModifiers([])
        let callback = onTriggerRecorded
        DispatchQueue.main.async {
            callback?(recorded?.canonicalized)
        }
    }

    private func publishRecordingModifiers(_ mods: [ModifierTrigger]) {
        let callback = onRecordingModifiersChange
        DispatchQueue.main.async {
            callback?(mods)
        }
    }

    // MARK: - 120Hz Physics Timer (Worker Thread Only)

    private func syncPhysicsTimerOnWorker() {
        if physics.needsTimer {
            startPhysicsTimerOnWorker()
        } else {
            stopPhysicsTimerOnWorker()
        }
    }

    private func startPhysicsTimerOnWorker() {
        guard physicsTimer == nil, let runLoop = workerRunLoop else { return }

        let interval = 1.0 / 120.0
        var context = CFRunLoopTimerContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let timer = CFRunLoopTimerCreate(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + interval,
            interval,
            0,
            0,
            { _, info in
                guard let info else { return }
                let manager = Unmanaged<EventTapManager>.fromOpaque(info).takeUnretainedValue()
                manager.physicsTickOnWorker()
            },
            &context
        )

        if let timer {
            CFRunLoopAddTimer(runLoop, timer, .commonModes)
            physicsTimer = timer
        }
    }

    private func stopPhysicsTimerOnWorker() {
        if let timer = physicsTimer {
            CFRunLoopTimerInvalidate(timer)
            physicsTimer = nil
        }
    }

    private func physicsTickOnWorker() {
        let settings = sharedConfig.withLock { $0.settings }
        let now = CACurrentMediaTime()
        let emissions = physics.tick(at: now, settings: settings)
        emitAll(emissions, stripModifierMask: settings.triggerModifierStripMask)

        if !physics.needsTimer {
            stopPhysicsTimerOnWorker()
        }
        publishCurrentStatusOnWorker()
    }

    // MARK: - Cursor Locking & State Reset (Worker Thread Only)

    private func lockCursorOnWorker() {
        guard !cursorLocked else { return }
        // Setting a long local-event suppression interval before warping tells WindowServer to hold
        // the visible cursor pinned at `lastAnchorPoint` while our CGEventTap keeps receiving raw deltas.
        // Each subsequent `CGWarpMouseCursorPosition(lastAnchorPoint)` refreshes the hold window.
        if let source = CGEventSource(stateID: .combinedSessionState) {
            source.localEventsSuppressionInterval = 10.0
            CGWarpMouseCursorPosition(lastAnchorPoint)
        } else {
            CGWarpMouseCursorPosition(lastAnchorPoint)
        }
        cursorLocked = true
    }

    private func unlockCursorOnWorker() {
        guard cursorLocked else { return }
        // Clear the suppression timer immediately (0.0 -> warp -> restore default 0.25s) so normal
        // pointer motion resumes with zero post-scroll delay.
        Self.restoreLocalEventSuppression(at: lastAnchorPoint)
        cursorLocked = false
    }

    private func resetActiveStateOnWorker() {
        _ = triggerMachine.reset()
        let emissions = physics.cancelAll()
        let settings = sharedConfig.withLock { $0.settings }
        emitAll(emissions, stripModifierMask: settings.triggerModifierStripMask)
        unlockCursorOnWorker()
        stopPhysicsTimerOnWorker()
        publishCurrentStatusOnWorker()
    }

    private func emitAll(_ emissions: [ScrollEmission], stripModifierMask: UInt64) {
        for emission in emissions {
            emitter.postScroll(emission, stripModifierMask: stripModifierMask)
        }
    }

    // MARK: - Status Publishing (Diffed to avoid main-thread spam)

    private func publishCurrentStatusOnWorker() {
        let status = EngineRuntimeStatus(
            isTapRunning: eventTap != nil,
            isScrollActive: triggerMachine.isScrollActive,
            isCoasting: physics.isCoasting,
            tapRecoveryCount: tapRecoveryCount,
            lastError: nil
        )
        publishStatus(status)
    }

    private func publishStatus(_ status: EngineRuntimeStatus) {
        guard status != lastReportedStatus else { return }
        lastReportedStatus = status
        let callback = onStatusChange
        DispatchQueue.main.async {
            callback?(status)
        }
    }

    // MARK: - Sleep / Wake / Screen-Lock Safety Observers

    private func installSystemObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepObs = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.forceSafetyUnlock()
        }
        let screensSleepObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.forceSafetyUnlock()
        }
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.performOnWorkerRunLoop { [weak self] in
                guard let self else { return }
                if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                    self.tapRecoveryCount += 1
                    self.publishCurrentStatusOnWorker()
                }
            }
        }
        workspaceObservers = [sleepObs, screensSleepObs, wakeObs]

        let distCenter = DistributedNotificationCenter.default()
        let lockObs = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.forceSafetyUnlock()
        }
        screenLockObservers = [lockObs]
    }

    private func removeSystemObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        let distCenter = DistributedNotificationCenter.default()
        for obs in screenLockObservers {
            distCenter.removeObserver(obs)
        }
        screenLockObservers.removeAll()
    }
}
