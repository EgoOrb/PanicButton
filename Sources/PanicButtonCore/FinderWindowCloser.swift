import Foundation

public enum FinderWindowCloser {
    public static let bundleIdentifier = "com.apple.finder"

    /// Asks Finder to close all of its windows. Returns `false` if the Apple event failed,
    /// e.g. because Automation permission was denied or Finder did not respond in time.
    public static func closeAllWindows() -> Bool {
        let source = """
        with timeout of 5 seconds
            tell application id "\(bundleIdentifier)" to close every window
        end timeout
        """
        guard let script = NSAppleScript(source: source) else { return false }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        return error == nil
    }
}
