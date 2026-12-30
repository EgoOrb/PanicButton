import Foundation
import Combine

public enum HoldCancelOutcome: Equatable, Sendable {
    case none
    case unlockedEasterEgg
    case newRecord
    case completedEasterEgg
}

@MainActor
public final class ExclusionStore: ObservableObject {
    public static let excludedAppsKey = "com.panicbutton.excludedApps"
    static let legacyExcludedAppsKey = "com.panicbutton.exemptApps"
    public static let holdDurationKey = "com.panicbutton.holdDuration"

    public static let defaultHoldDuration: Double = 2.0
    public static let holdDurationRange: ClosedRange<Double> = 0.0...5.0
    public static let easterEggCancelThreshold: Int = 10
    public static let perfectZeroThreshold: Double = 0.0005

    @Published public private(set) var excludedApps: [ExcludedApp] = []
    @Published public private(set) var consecutiveCancelCount: Int = 0
    @Published public private(set) var bestRemainingTime: Double?
    @Published public private(set) var bestTimeEasterEggUnlocked: Bool = false
    @Published public var holdDuration: Double {
        didSet {
            let clamped = Self.clampHoldDuration(holdDuration)
            if clamped != holdDuration {
                holdDuration = clamped
                return
            }
            defaults.set(clamped, forKey: Self.holdDurationKey)
        }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.holdDurationKey) != nil {
            self.holdDuration = Self.clampHoldDuration(defaults.double(forKey: Self.holdDurationKey))
        } else {
            self.holdDuration = Self.defaultHoldDuration
        }
        self.excludedApps = Self.loadExcludedApps(from: defaults)
    }

    @discardableResult
    public func recordHoldCancel(remainingTime: Double) -> HoldCancelOutcome {
        let clampedRemaining = max(0.0, remainingTime)
        let wasUnlocked = bestTimeEasterEggUnlocked

        if wasUnlocked && clampedRemaining < Self.perfectZeroThreshold {
            disableEasterEgg()
            return .completedEasterEgg
        }

        consecutiveCancelCount += 1

        let beatPreviousBest: Bool
        if let currentBest = bestRemainingTime {
            if clampedRemaining < currentBest {
                bestRemainingTime = clampedRemaining
                beatPreviousBest = true
            } else {
                beatPreviousBest = false
            }
        } else {
            bestRemainingTime = clampedRemaining
            beatPreviousBest = true
        }

        if consecutiveCancelCount >= Self.easterEggCancelThreshold && !wasUnlocked {
            bestTimeEasterEggUnlocked = true
            return .unlockedEasterEgg
        }

        if wasUnlocked && beatPreviousBest {
            return .newRecord
        }

        return .none
    }

    public func recordPanicTriggered() {
        disableEasterEgg()
    }

    private func disableEasterEgg() {
        consecutiveCancelCount = 0
        bestTimeEasterEggUnlocked = false
        bestRemainingTime = nil
    }

    private static func clampHoldDuration(_ value: Double) -> Double {
        min(max(value, holdDurationRange.lowerBound), holdDurationRange.upperBound)
    }

    public var excludedBundleIdentifiers: Set<String> {
        Set(excludedApps.map(\.bundleIdentifier))
    }

    public func isExcluded(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return excludedApps.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    public func add(_ app: ExcludedApp, at index: Int? = nil) {
        guard !app.bundleIdentifier.isEmpty else { return }
        if let existingIndex = excludedApps.firstIndex(where: { $0.bundleIdentifier == app.bundleIdentifier }) {
            if let index {
                excludedApps.remove(at: existingIndex)
                let clamped = min(max(index, 0), excludedApps.count)
                excludedApps.insert(app, at: clamped)
            } else {
                excludedApps[existingIndex] = app
            }
        } else {
            let insertionIndex: Int
            if let index {
                insertionIndex = min(max(index, 0), excludedApps.count)
            } else {
                insertionIndex = AppDragDropEvaluator.alphabeticalInsertionIndex(
                    for: app.name,
                    in: excludedApps.map(\.name)
                )
            }
            excludedApps.insert(app, at: insertionIndex)
        }
        save()
    }

    public func move(bundleIdentifier: String, to destinationIndex: Int) {
        guard let sourceIndex = excludedApps.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        let item = excludedApps.remove(at: sourceIndex)
        let clampedDestination = min(max(destinationIndex, 0), excludedApps.count)
        excludedApps.insert(item, at: clampedDestination)
        save()
    }

    public func remove(bundleIdentifier: String) {
        excludedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
        save()
    }

    public func toggle(_ app: ExcludedApp) {
        if isExcluded(bundleIdentifier: app.bundleIdentifier) {
            remove(bundleIdentifier: app.bundleIdentifier)
        } else {
            add(app)
        }
    }

    public func clearAll() {
        excludedApps.removeAll()
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(excludedApps) else { return }
        defaults.set(data, forKey: Self.excludedAppsKey)
    }

    private static func loadExcludedApps(from defaults: UserDefaults) -> [ExcludedApp] {
        if let data = defaults.data(forKey: excludedAppsKey) {
            guard let decoded = try? JSONDecoder().decode([ExcludedApp].self, from: data) else {
                return []
            }
            return decoded
        }

        if let legacyData = defaults.data(forKey: legacyExcludedAppsKey),
           let decoded = try? JSONDecoder().decode([ExcludedApp].self, from: legacyData) {
            defaults.set(legacyData, forKey: excludedAppsKey)
            defaults.removeObject(forKey: legacyExcludedAppsKey)
            return decoded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        return []
    }
}
