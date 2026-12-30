import AppKit
import Combine
import PanicButtonCore
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
    private let viewModel: SettingsViewModel

    init(
        store: ExclusionStore,
        terminator: AppTerminator
    ) {
        let vm = SettingsViewModel(terminator: terminator)
        self.viewModel = vm

        let rootView = SettingsView(
            store: store,
            viewModel: vm
        )
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "PanicButton Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 520, height: 580))
        window.center()
        window.isReleasedWhenClosed = false

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndActivate() {
        viewModel.refreshOpenApps()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let store: ExclusionStore
    private let terminator: AppTerminator
    private let onOpenSettings: () -> Void
    private let onQuitApp: () -> Void
    private var feedbackResetWorkItem: DispatchWorkItem?
    private var holdTimer: Timer?
    private var holdStartDate: Date?
    private var activeHoldDuration: Double = 0
    private var mouseUpMonitor: Any?
    private var isHolding = false
    private var activeSound: NSSound?
    private let confettiController = ConfettiOverlayController()
    private var cancellables: Set<AnyCancellable> = []

    init(
        store: ExclusionStore,
        terminator: AppTerminator,
        onOpenSettings: @escaping () -> Void,
        onQuitApp: @escaping () -> Void
    ) {
        self.store = store
        self.terminator = terminator
        self.onOpenSettings = onOpenSettings
        self.onQuitApp = onQuitApp
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        configureStatusButton()
        observeSettings()
    }

    private func observeSettings() {
        store.$holdDuration
            .sink { [weak self] _ in
                self?.updateTooltip()
            }
            .store(in: &cancellables)
    }

    func triggerPanic() {
        let easterEggActive = store.bestTimeEasterEggUnlocked
        store.recordPanicTriggered()
        if easterEggActive {
            playSound(named: "fail_aww", withExtension: "mp3")
        }
        let result = terminator.forceQuitAll(excludedBundleIdentifiers: store.excludedBundleIdentifiers)
        let succeeded = result.failedCount == 0 && !result.finderWindowsFailed
        let symbol = succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        flashStatusIcon(symbolName: symbol)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.image = makeStatusImage(symbolName: "exclamationmark.octagon.fill")
        updateTooltip()
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    private func updateTooltip() {
        if store.holdDuration > 0 {
            let seconds = String(format: "%.1f", store.holdDuration)
            statusItem.button?.toolTip = "PanicButton — Hold for \(seconds)s to force quit all apps • Right-click for Settings"
        } else {
            statusItem.button?.toolTip = "PanicButton — Click to force quit all apps • Right-click for Settings"
        }
    }

    private func makeStatusImage(symbolName: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "PanicButton")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func makeHoldProgressImage(progress: Double) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let clamped = min(max(progress, 0), 1)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 7.0
            let lineWidth: CGFloat = 2.0

            // Subtle background track ring
            let trackPath = NSBezierPath()
            trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            trackPath.lineWidth = lineWidth
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            trackPath.stroke()

            // Clockwise progress arc starting from 12 o'clock (90°)
            if clamped > 0 {
                let startAngle: CGFloat = 90
                let endAngle: CGFloat = 90 - CGFloat(clamped * 360.0)
                let progressPath = NSBezierPath()
                progressPath.appendArc(
                    withCenter: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: true
                )
                progressPath.lineWidth = lineWidth
                progressPath.lineCapStyle = .round
                NSColor.labelColor.setStroke()
                progressPath.stroke()
            }

            // Center dot / indicator
            let dotRadius: CGFloat = 2.0
            let dotRect = NSRect(
                x: center.x - dotRadius,
                y: center.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            NSColor.labelColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()

            return true
        }
        image.isTemplate = true
        return image
    }

    private func flashStatusIcon(symbolName: String) {
        feedbackResetWorkItem?.cancel()
        statusItem.button?.image = makeStatusImage(symbolName: symbolName)

        let reset = DispatchWorkItem { [weak self] in
            self?.statusItem.button?.image = self?.makeStatusImage(symbolName: "exclamationmark.octagon.fill")
        }
        feedbackResetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: reset)
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        updateTooltip()

        guard let event = NSApp.currentEvent else {
            triggerPanic()
            return
        }

        let isRightClick = event.type == .rightMouseDown || event.type == .rightMouseUp
        let isModifiedClick = event.modifierFlags.contains(.control) || event.modifierFlags.contains(.option)

        if isRightClick || isModifiedClick {
            cancelHold(resetIcon: true, recordCancel: false)
            showContextMenu()
            return
        }

        if store.holdDuration > 0 {
            beginHold()
        } else {
            triggerPanic()
        }
    }

    private func beginHold() {
        cancelHold(resetIcon: false, recordCancel: false)
        feedbackResetWorkItem?.cancel()

        isHolding = true
        holdStartDate = Date()
        let requiredDuration = store.holdDuration
        activeHoldDuration = requiredDuration
        statusItem.button?.image = makeHoldProgressImage(progress: 0.02)

        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.cancelHold(resetIcon: true, recordCancel: true)
            return event
        }

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateHoldProgress(requiredDuration: requiredDuration)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func updateHoldProgress(requiredDuration: Double) {
        guard isHolding, let startDate = holdStartDate else { return }

        // Check global mouse button state so releasing outside the app always cancels cleanly.
        let leftButtonStillDown = (NSEvent.pressedMouseButtons & 1) != 0
        guard leftButtonStillDown else {
            cancelHold(resetIcon: true, recordCancel: true)
            return
        }

        let elapsed = Date().timeIntervalSince(startDate)
        let progress = elapsed / requiredDuration

        if progress >= 1.0 {
            cancelHold(resetIcon: false, recordCancel: false)
            triggerPanic()
        } else {
            statusItem.button?.image = makeHoldProgressImage(progress: progress)
        }
    }

    private func cancelHold(resetIcon: Bool, recordCancel: Bool) {
        if recordCancel, isHolding, let startDate = holdStartDate, activeHoldDuration > 0 {
            let elapsed = Date().timeIntervalSince(startDate)
            let remaining = max(0.0, activeHoldDuration - elapsed)
            switch store.recordHoldCancel(remainingTime: remaining) {
            case .unlockedEasterEgg:
                playSound(named: "easter_egg", withExtension: "wav")
            case .newRecord:
                playSound(named: "new_record", withExtension: "mp3")
            case .completedEasterEgg:
                playSound(named: "new_record", withExtension: "mp3")
                showConfetti()
            case .none:
                break
            }
        }

        isHolding = false
        holdStartDate = nil
        activeHoldDuration = 0
        holdTimer?.invalidate()
        holdTimer = nil
        if let monitor = mouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            mouseUpMonitor = nil
        }
        if resetIcon {
            statusItem.button?.image = makeStatusImage(symbolName: "exclamationmark.octagon.fill")
        }
    }

    private func showConfetti() {
        if let button = statusItem.button, let buttonWindow = button.window {
            let buttonRectInWindow = button.convert(button.bounds, to: nil)
            let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWindow)
            let anchorPoint = NSPoint(x: buttonRectOnScreen.midX, y: buttonRectOnScreen.minY)
            let screen = buttonWindow.screen
                ?? NSScreen.screens.first(where: { $0.frame.contains(anchorPoint) })
                ?? NSScreen.main
            confettiController.showConfetti(on: screen, anchorPoint: anchorPoint)
        } else {
            confettiController.showConfetti()
        }
    }

    private func playSound(named name: String, withExtension ext: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            return
        }
        activeSound?.stop()
        let sound = NSSound(contentsOf: url, byReference: true)
        activeSound = sound
        sound?.play()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let targetCount = terminator.openApplications().filter {
            !store.isExcluded(bundleIdentifier: $0.bundleIdentifier)
        }.count

        let panicTitle: String
        switch targetCount {
        case 0:
            panicTitle = "Force Quit 0 Apps"
        case 1:
            panicTitle = "Force Quit 1 App"
        default:
            panicTitle = "Force Quit \(targetCount) Apps"
        }

        let panicItem = NSMenuItem(
            title: panicTitle,
            action: #selector(menuForceQuit(_:)),
            keyEquivalent: ""
        )
        panicItem.target = self
        panicItem.isEnabled = targetCount > 0
        menu.addItem(panicItem)

        if store.bestTimeEasterEggUnlocked, let best = store.bestRemainingTime {
            let bestTimeItem = NSMenuItem(
                title: String(format: "Best time: %.3fs", best),
                action: nil,
                keyEquivalent: ""
            )
            bestTimeItem.isEnabled = false
            menu.addItem(bestTimeItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(menuOpenSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit PanicButton",
            action: #selector(menuQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuForceQuit(_ sender: Any?) {
        triggerPanic()
    }

    @objc private func menuOpenSettings(_ sender: Any?) {
        onOpenSettings()
    }

    @objc private func menuQuit(_ sender: Any?) {
        onQuitApp()
    }
}
