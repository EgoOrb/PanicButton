import AppKit
import Foundation

public protocol RunningAppRepresentable {
    var processIdentifier: pid_t { get }
    var bundleIdentifier: String? { get }
    var localizedName: String? { get }
    var bundleURL: URL? { get }
    var activationPolicy: NSApplication.ActivationPolicy { get }
    var isTerminated: Bool { get }
    @discardableResult
    func forceTerminate() -> Bool
}

extension NSRunningApplication: RunningAppRepresentable {}

public protocol WorkspaceProviding {
    var runningApplications: [any RunningAppRepresentable] { get }
}

public struct LiveWorkspaceProvider: WorkspaceProviding {
    public init() {}

    public var runningApplications: [any RunningAppRepresentable] {
        NSWorkspace.shared.runningApplications
    }
}

public struct AppTerminator {
    private let workspace: any WorkspaceProviding
    private let selfPID: pid_t
    private let selfBundleIdentifier: String?
    private let closeFinderWindows: () -> Bool

    public init(
        workspace: any WorkspaceProviding = LiveWorkspaceProvider(),
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        selfBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        closeFinderWindows: @escaping () -> Bool = FinderWindowCloser.closeAllWindows
    ) {
        self.workspace = workspace
        self.selfPID = selfPID
        self.selfBundleIdentifier = selfBundleIdentifier
        self.closeFinderWindows = closeFinderWindows
    }

    /// Returns all currently open regular (GUI) applications, excluding PanicButton itself.
    public func openApplications() -> [OpenAppInfo] {
        openRunningApplications()
            .map { app in
                OpenAppInfo(
                    processIdentifier: app.processIdentifier,
                    bundleIdentifier: app.bundleIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? "Unknown App",
                    bundlePath: app.bundleURL?.path
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Force quits every currently open regular application that is not in `excludedBundleIdentifiers`,
    /// and closes all Finder windows even if Finder is excluded.
    @discardableResult
    public func forceQuitAll(excludedBundleIdentifiers: Set<String>) -> ForceQuitResult {
        var candidates = openRunningApplications()
        // Finder goes last: its windows are closed after the other apps are gone, so a slow
        // Apple event cannot delay them, and before Finder itself is terminated.
        let finder = candidates.firstIndex { $0.bundleIdentifier == FinderWindowCloser.bundleIdentifier }
            .map { candidates.remove(at: $0) }
        var terminatedNames: [String] = []
        var failedNames: [String] = []
        var excludedCount = 0

        func quit(_ app: any RunningAppRepresentable) {
            let name = app.localizedName ?? app.bundleIdentifier ?? "Unknown App"
            if let bundleID = app.bundleIdentifier, excludedBundleIdentifiers.contains(bundleID) {
                excludedCount += 1
                return
            }

            if app.forceTerminate() {
                terminatedNames.append(name)
            } else {
                failedNames.append(name)
            }
        }

        candidates.forEach(quit)

        var finderWindowsFailed = false
        if let finder {
            finderWindowsFailed = !closeFinderWindows()
            quit(finder)
        }

        return ForceQuitResult(
            terminatedNames: terminatedNames,
            failedNames: failedNames,
            excludedCount: excludedCount,
            finderWindowsFailed: finderWindowsFailed
        )
    }

    private func openRunningApplications() -> [any RunningAppRepresentable] {
        workspace.runningApplications.filter { app in
            guard app.activationPolicy == .regular else { return false }
            guard !app.isTerminated else { return false }
            guard app.processIdentifier != selfPID else { return false }
            if let selfBundleIdentifier,
               !selfBundleIdentifier.isEmpty,
               app.bundleIdentifier == selfBundleIdentifier {
                return false
            }
            return true
        }
    }
}
