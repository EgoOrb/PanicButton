import AppKit

@MainActor
enum AppIconHelper {
    private static var cache: [String: NSImage] = [:]

    static func icon(bundlePath: String?, bundleIdentifier: String?) -> NSImage {
        let key = "\(bundlePath ?? "")|\(bundleIdentifier ?? "")"
        if let cached = cache[key] {
            return cached
        }

        let image: NSImage
        if let bundlePath, FileManager.default.fileExists(atPath: bundlePath) {
            image = NSWorkspace.shared.icon(forFile: bundlePath)
        } else if let bundleIdentifier,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        }

        cache[key] = image
        return image
    }
}
