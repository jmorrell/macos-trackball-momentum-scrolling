import ScrollCore
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var appState: AppState

    private static let minSensitivity = 0.05
    private static let maxSensitivity = 4.00

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 14) {
                if !appState.isAccessibilityTrusted {
                    accessibilityBanner
                }

                if appState.updateState != .idle {
                    updateBanner
                }

                triggersSection
                Divider().opacity(0.5)
                slidersSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().opacity(0.5)
            footerSection
        }
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            Text("TrackballScroll")
                .font(.system(size: 13.5, weight: .semibold))

            Spacer()

            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Toggle("", isOn: $appState.settings.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var statusColor: Color {
        if !appState.isAccessibilityTrusted { return .orange }
        if !appState.settings.isEnabled { return .secondary }
        if appState.runtimeStatus.isScrollActive { return .accentColor }
        return .green
    }

    private var statusText: String {
        if !appState.isAccessibilityTrusted { return "Permission" }
        if !appState.settings.isEnabled { return "Paused" }
        if appState.runtimeStatus.isScrollActive { return "Scrolling" }
        if appState.runtimeStatus.isTapRunning { return "Active" }
        return "Starting"
    }

    // MARK: - Accessibility Banner

    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Accessibility Access Required")
                .font(.system(size: 12, weight: .semibold))
            Text("Grant Accessibility permission in System Settings to enable trackball scrolling.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Open Settings") {
                    appState.openAccessibilitySettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Recheck") {
                    appState.checkAccessibilityAndStart(prompt: false)
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Update Banner (only shown when a newer release exists)

    @ViewBuilder
    private var updateBanner: some View {
        switch appState.updateState {
        case .idle:
            EmptyView()

        case .available(let candidate):
            HStack(spacing: 8) {
                Text("\(candidate.tagName) available")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)

                Spacer()

                Button("Changelog") {
                    appState.openReleaseChangelog()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Button("Update") {
                    appState.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

        case .downloading(let candidate, let progress):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Downloading \(candidate.tagName)…")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text("Verifying & installing…")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

        case .failed(_, let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Retry") {
                        appState.installAvailableUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button("Open Release") {
                        appState.openReleaseChangelog()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Triggers

    private var triggersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Triggers")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if appState.isRecordingTrigger {
                    Button("Cancel") {
                        appState.cancelRecordingTrigger()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                } else {
                    Button {
                        appState.startRecordingTrigger()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Add")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(appState.isAccessibilityTrusted ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!appState.isAccessibilityTrusted)
                }
            }

            if appState.isRecordingTrigger {
                HStack(spacing: 6) {
                    Text(recordingPromptText)
                        .font(.system(size: 12, weight: appState.recordingHeldModifiers.isEmpty ? .regular : .medium))
                        .foregroundStyle(appState.recordingHeldModifiers.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                )
            }

            if appState.settings.triggers.isEmpty {
                Text("No triggers configured")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(appState.settings.triggers) { binding in
                        triggerRow(binding)
                    }
                }
            }
        }
    }

    private var recordingPromptText: String {
        if appState.recordingHeldModifiers.isEmpty {
            return "Press keys…"
        }
        let sorted = ModifierTrigger.canonical(appState.recordingHeldModifiers)
        if sorted.count == 1 {
            return sorted[0].displayName
        }
        return sorted.map(\.compactSymbol).joined(separator: " ")
    }

    private func triggerRow(_ binding: TriggerBinding) -> some View {
        HStack(spacing: 8) {
            Text(binding.kind.displayName)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                .lineLimit(1)

            Spacer()

            Picker("", selection: Binding(
                get: { binding.mode },
                set: { newMode in
                    appState.setTriggerMode(id: binding.id, mode: newMode)
                }
            )) {
                Text("Hold").tag(ActivationMode.hold)
                Text("Toggle").tag(ActivationMode.toggle)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 110)

            Button {
                appState.removeTrigger(id: binding.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove trigger")
        }
    }

    // MARK: - Sliders & Axes

    private var slidersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            CleanSlider(
                title: "Sensitivity",
                valueText: String(format: "%.2f", appState.settings.sensitivity),
                normalizedValue: sensitivityNormalized
            )

            CleanSlider(
                title: "Smoothing",
                valueText: "\(Int((appState.settings.smoothing * 100).rounded()))%",
                normalizedValue: linearBinding(\.smoothing, range: 0.0...1.0, step: 0.01)
            )

            CleanSlider(
                title: "Acceleration",
                valueText: "\(Int((appState.settings.acceleration * 100).rounded()))%",
                normalizedValue: linearBinding(\.acceleration, range: 0.0...1.5, step: 0.05)
            )

            CleanSlider(
                title: "Glide",
                valueText: "\(Int((appState.settings.glide * 100).rounded()))%",
                normalizedValue: linearBinding(\.glide, range: 0.0...1.0, step: 0.01)
            )

            CleanSlider(
                title: "Flick Energy",
                valueText: String(format: "%.2f", appState.settings.flickEnergy),
                normalizedValue: linearBinding(\.flickEnergy, range: 0.0...2.0, step: 0.05)
            )

            HStack {
                Text("Axes")
                    .font(.system(size: 12.5))
                Spacer()
                Picker("", selection: $appState.settings.axisMode) {
                    ForEach(AxisMode.allCases, id: \.self) { axis in
                        Text(axis.displayName).tag(axis)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = appState.launchAtLoginError {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }

            Toggle("Check for Updates", isOn: Binding(
                get: { appState.checkForUpdates },
                set: { appState.setCheckForUpdates($0) }
            ))
            .font(.system(size: 12))
            .toggleStyle(.checkbox)

            HStack {
                Toggle("Launch at Login", isOn: Binding(
                    get: { appState.launchAtLogin },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                .font(.system(size: 12))
                .toggleStyle(.checkbox)

                Spacer()

                Button("Reset") {
                    appState.resetDefaults()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

                Button("Quit") {
                    appState.shutdown()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .padding(.leading, 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Slider Value Bindings

    private var sensitivityNormalized: Binding<Double> {
        Binding(
            get: {
                let clamped = min(max(appState.settings.sensitivity, Self.minSensitivity), Self.maxSensitivity)
                let ratio = Self.maxSensitivity / Self.minSensitivity
                return log(clamped / Self.minSensitivity) / log(ratio)
            },
            set: { pos in
                let clampedPos = min(max(pos, 0.0), 1.0)
                let ratio = Self.maxSensitivity / Self.minSensitivity
                let raw = Self.minSensitivity * pow(ratio, clampedPos)
                let step = raw < 0.5 ? 0.01 : 0.05
                let rounded = (raw / step).rounded() * step
                appState.settings.sensitivity = min(max(rounded, Self.minSensitivity), Self.maxSensitivity)
            }
        )
    }

    private func linearBinding(
        _ keyPath: WritableKeyPath<ScrollSettings, Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> Binding<Double> {
        Binding(
            get: {
                let span = range.upperBound - range.lowerBound
                guard span > 0 else { return 0 }
                let val = appState.settings[keyPath: keyPath]
                return min(max((val - range.lowerBound) / span, 0.0), 1.0)
            },
            set: { pos in
                let clampedPos = min(max(pos, 0.0), 1.0)
                let raw = range.lowerBound + clampedPos * (range.upperBound - range.lowerBound)
                let rounded = (raw / step).rounded() * step
                appState.settings[keyPath: keyPath] = min(max(rounded, range.lowerBound), range.upperBound)
            }
        )
    }
}
