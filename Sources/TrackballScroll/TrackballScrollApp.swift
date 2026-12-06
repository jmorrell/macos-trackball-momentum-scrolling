import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// Borderless floating menu bar panel matching native macOS Control Center / Battery / Wi-Fi panels:
/// no popover tail, generous continuous rounded corners, frosted vibrancy, and instant zero-stutter open.
private final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@main
@MainActor
final class TrackballScrollAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var hostingController: NSHostingController<MenuBarPopoverView>?
    private var appState: AppState?
    private var cancellables: Set<AnyCancellable> = []
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    private let panelCornerRadius: CGFloat = 20
    private let menuBarGap: CGFloat = 6

    static func main() {
        let app = NSApplication.shared
        let delegate = TrackballScrollAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        signal(SIGINT) { _ in
            EventTapManager.restoreLocalEventSuppression()
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            exit(0)
        }
        signal(SIGTERM) { _ in
            EventTapManager.restoreLocalEventSuppression()
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            exit(0)
        }

        let state = AppState()
        self.appState = state

        setupStatusItem()
        setupPanel(state: state)
        observeState(state: state)
    }

    func applicationWillTerminate(_ notification: Notification) {
        EventTapManager.restoreLocalEventSuppression()
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        removeDismissMonitors()
        appState?.shutdown()
    }

    // MARK: - Menu Bar Status Item & Native Floating Panel

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.action = #selector(togglePanel(_:))
            button.target = self
            button.sendAction(on: [.leftMouseDown])
            updateStatusIcon()
        }
        statusItem = item
    }

    private func setupPanel(state: AppState) {
        let host = NSHostingController(rootView: MenuBarPopoverView(appState: state))
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingController = host

        let visualEffect = NSVisualEffectView()
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = panelCornerRadius
        visualEffect.layer?.cornerCurve = .continuous
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 0.5
        visualEffect.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        host.view.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor)
        ])

        let p = MenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isMovable = false
        p.animationBehavior = .none
        p.contentView = visualEffect
        self.panel = p
    }

    private func observeState(state: AppState) {
        state.$isAccessibilityTrusted
            .combineLatest(state.$settings, state.$runtimeStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.updateStatusIcon()
                self?.resizePanelIfVisible()
            }
            .store(in: &cancellables)

        state.$isRecordingTrigger
            .combineLatest(state.$recordingHeldModifiers, state.$updateState)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.resizePanelIfVisible()
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button, let state = appState else { return }

        let symbolName: String
        if !state.isAccessibilityTrusted {
            symbolName = "exclamationmark.triangle"
        } else if !state.settings.isEnabled {
            symbolName = "pause.circle"
        } else if state.runtimeStatus.isScrollActive {
            symbolName = "arrow.up.and.down.circle.fill"
        } else {
            symbolName = "arrow.up.and.down.circle"
        }

        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "TrackballScroll")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
    }

    @objc private func togglePanel(_ sender: AnyObject?) {
        guard let panel else { return }
        if panel.isVisible {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func openPanel() {
        guard let panel, let button = statusItem?.button else { return }
        positionPanel(relativeTo: button)
        panel.orderFrontRegardless()
        panel.makeKey()
        button.highlight(true)
        installDismissMonitors()
    }

    private func closePanel() {
        if appState?.isRecordingTrigger == true {
            appState?.cancelRecordingTrigger()
        }
        panel?.orderOut(nil)
        statusItem?.button?.highlight(false)
        removeDismissMonitors()
    }

    private func resizePanelIfVisible() {
        guard let panel, panel.isVisible, let button = statusItem?.button else { return }
        // Defer one layout tick so SwiftUI finishes updating preferred size.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.positionPanel(relativeTo: button)
        }
    }

    private func positionPanel(relativeTo button: NSStatusBarButton) {
        guard let panel, let host = hostingController, let buttonWindow = button.window else { return }

        host.view.layoutSubtreeIfNeeded()
        let contentSize = host.view.fittingSize
        let width = max(contentSize.width, 300)
        let height = max(contentSize.height, 120)

        let buttonRectOnScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = buttonWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero

        var x = buttonRectOnScreen.midX - width / 2
        let margin: CGFloat = 8
        if x + width > screenFrame.maxX - margin {
            x = screenFrame.maxX - width - margin
        }
        if x < screenFrame.minX + margin {
            x = screenFrame.minX + margin
        }

        let y = buttonRectOnScreen.minY - menuBarGap - height
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded()), display: true)
    }

    private func installDismissMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Ignore clicks on our own menu bar icon — `togglePanel` handles dismissing cleanly.
                    if let buttonWindow = self.statusItem?.button?.window,
                       buttonWindow.frame.contains(NSEvent.mouseLocation) {
                        return
                    }
                    self.closePanel()
                }
            }
        }
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 0x35 && self.appState?.isRecordingTrigger != true {
                    self.closePanel()
                    return nil
                }
                return event
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }
}
