import Foundation

public struct ExcludedApp: Codable, Identifiable, Hashable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public var name: String
    public var bundlePath: String?

    public init(bundleIdentifier: String, name: String, bundlePath: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.bundlePath = bundlePath
    }
}

public struct OpenAppInfo: Identifiable, Hashable, Sendable {
    public var id: String { "\(processIdentifier)-\(bundleIdentifier ?? name)" }
    public let processIdentifier: pid_t
    public let bundleIdentifier: String?
    public let name: String
    public let bundlePath: String?

    public init(
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        name: String,
        bundlePath: String?
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.bundlePath = bundlePath
    }
}

public struct ForceQuitResult: Equatable, Sendable {
    public let terminatedNames: [String]
    public let failedNames: [String]
    public let excludedCount: Int
    public let finderWindowsFailed: Bool

    public init(terminatedNames: [String], failedNames: [String], excludedCount: Int, finderWindowsFailed: Bool) {
        self.finderWindowsFailed = finderWindowsFailed
        self.terminatedNames = terminatedNames
        self.failedNames = failedNames
        self.excludedCount = excludedCount
    }

    public var terminatedCount: Int { terminatedNames.count }
    public var failedCount: Int { failedNames.count }
}
