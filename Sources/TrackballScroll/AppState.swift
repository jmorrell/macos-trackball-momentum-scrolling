import AppKit
import Combine
import Foundation
import ScrollCore
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    @Published var settings: ScrollSettings {
        didSet {
            SettingsStore.save(settings)
            eventTapManager.updateSettings(settings)
        }
    }

    @Published var isAccessibilityTrusted: Bool = false
    @Published var runtimeStatus: EngineRuntimeStatus = .stopped
    @Published var isRecordingTrigger: Bool = false
    @Published var recordingHeldModifiers: [ModifierTrigger] = []
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String?
    @Published var checkForUpdates: Bool
    @Published var updateState: UpdateState = .idle

    private let eventTapManager: EventTapManager
    private let updateManager = UpdateManager()
    private var trustPollTimer: Timer?
    private var updateCancellable: AnyCancellable?

    init() {
        let loaded = SettingsStore.load()
        self.settings = loaded
        self.checkForUpdates = SettingsStore.loadCheckForUpdates()
        self.eventTapManager = EventTapManager(initialSettings: loaded)

        self.eventTapManager.onStatusChange = { [weak self] status in
            self?.runtimeStatus = status
        }
        self.eventTapManager.onTriggerRecorded = { [weak self] recorded in
            guard let self else { return }
            self.isRecordingTrigger = false
            self.recordingHeldModifiers = []
            if let recorded {
                self.addTrigger(kind: recorded)
            }
        }
        self.eventTapManager.onRecordingModifiersChange = { [weak self] mods in
            self?.recordingHeldModifiers = mods
        }

        refreshLaunchAtLoginStatus()
        checkAccessibilityAndStart(prompt: true)
        startTrustPolling()

        updateCancellable = updateManager.$state
            .sink { [weak self] newState in
                self?.updateState = newState
            }
        if checkForUpdates {
            updateManager.startPeriodicChecks()
        }
    }

    func setCheckForUpdates(_ enabled: Bool) {
        checkForUpdates = enabled
        SettingsStore.saveCheckForUpdates(enabled)
        if enabled {
            updateManager.startPeriodicChecks(initialDelay: .zero)
        } else {
            updateManager.stopPeriodicChecks(clearAvailableState: true)
        }
    }

    func installAvailableUpdate() {
        guard let candidate = updateState.candidate else { return }
        updateManager.installUpdate(candidate) { [weak self] in
            self?.shutdown()
        }
    }

    func openReleaseChangelog() {
        guard let candidate = updateState.candidate else { return }
        updateManager.openChangelog(for: candidate)
    }

    func checkAccessibilityAndStart(prompt: Bool = false) {
        let trusted = AccessibilityHelper.isTrusted(prompt: prompt)
        isAccessibilityTrusted = trusted
        if trusted && !runtimeStatus.isTapRunning {
            eventTapManager.start()
        }
    }

    func openAccessibilitySettings() {
        _ = AccessibilityHelper.isTrusted(prompt: true)
        AccessibilityHelper.openAccessibilitySettings()
    }

    func startRecordingTrigger() {
        guard isAccessibilityTrusted && runtimeStatus.isTapRunning else { return }
        isRecordingTrigger = true
        eventTapManager.setRecordingTrigger(true)
    }

    func cancelRecordingTrigger() {
        isRecordingTrigger = false
        eventTapManager.setRecordingTrigger(false)
    }

    func addTrigger(kind: TriggerKind) {
        guard !settings.triggers.contains(where: { $0.kind == kind }) else { return }
        settings.triggers.append(TriggerBinding(kind: kind, mode: .hold))
    }

    func removeTrigger(id: UUID) {
        settings.triggers.removeAll { $0.id == id }
    }

    func setTriggerMode(id: UUID, mode: ActivationMode) {
        if let idx = settings.triggers.firstIndex(where: { $0.id == id }) {
            settings.triggers[idx].mode = mode
        }
    }

    func resetDefaults() {
        let currentTriggers = settings.triggers
        var fresh = ScrollSettings.defaults
        if !currentTriggers.isEmpty {
            fresh.triggers = currentTriggers
        }
        settings = fresh
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            launchAtLoginError = "Launch at Login requires running from TrackballScroll.app."
            refreshLaunchAtLoginStatus()
        }
    }

    func shutdown() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        updateManager.stopPeriodicChecks()
        eventTapManager.forceSafetyUnlock()
        eventTapManager.stop()
    }

    private func refreshLaunchAtLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func startTrustPolling() {
        trustPollTimer?.invalidate()
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let trusted = AccessibilityHelper.isTrusted(prompt: false)
                if trusted != self.isAccessibilityTrusted {
                    self.isAccessibilityTrusted = trusted
                }
                if trusted && !self.runtimeStatus.isTapRunning {
                    self.eventTapManager.start()
                } else if !trusted && self.runtimeStatus.isTapRunning {
                    self.eventTapManager.stop()
                }
            }
        }
    }
}
