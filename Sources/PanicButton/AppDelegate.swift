import AppKit
import PanicButtonCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ExclusionStore()
    private let terminator = AppTerminator()
    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep the app out of the Dock even if launched directly as a raw binary.
        NSApp.setActivationPolicy(.accessory)

        statusBarController = StatusBarController(
            store: store,
            terminator: terminator,
            onOpenSettings: { [weak self] in
                self?.openSettings()
            },
            onQuitApp: {
                NSApp.terminate(nil)
            }
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    private func openSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                store: store,
                terminator: terminator
            )
        }
        settingsWindowController?.showAndActivate()
    }
}
