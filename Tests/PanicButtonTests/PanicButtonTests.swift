import AppKit
import Foundation
import Testing
@testable import PanicButtonCore

final class MockRunningApp: RunningAppRepresentable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
    let bundleURL: URL?
    let activationPolicy: NSApplication.ActivationPolicy
    var isTerminated: Bool
    var forceTerminateReturnValue: Bool
    private(set) var forceTerminateCallCount = 0

    init(
        pid: pid_t,
        bundleID: String?,
        name: String?,
        bundlePath: String? = nil,
        policy: NSApplication.ActivationPolicy = .regular,
        isTerminated: Bool = false,
        forceTerminateReturnValue: Bool = true
    ) {
        self.processIdentifier = pid
        self.bundleIdentifier = bundleID
        self.localizedName = name
        self.bundleURL = bundlePath.map { URL(fileURLWithPath: $0) }
        self.activationPolicy = policy
        self.isTerminated = isTerminated
        self.forceTerminateReturnValue = forceTerminateReturnValue
    }

    func forceTerminate() -> Bool {
        forceTerminateCallCount += 1
        if forceTerminateReturnValue {
            isTerminated = true
        }
        return forceTerminateReturnValue
    }
}

struct MockWorkspace: WorkspaceProviding {
    let runningApplications: [any RunningAppRepresentable]
}

@Suite("AppTerminator Tests")
struct AppTerminatorTests {
    @Test("Force quits all open regular apps when no excluded apps are set")
    func forceQuitsAllRegularApps() {
        let selfApp = MockRunningApp(pid: 100, bundleID: "com.panicbutton.app", name: "PanicButton")
        let safari = MockRunningApp(pid: 101, bundleID: "com.apple.Safari", name: "Safari")
        let notes = MockRunningApp(pid: 102, bundleID: "com.apple.Notes", name: "Notes")
        let menuBarHelper = MockRunningApp(pid: 103, bundleID: "com.example.Helper", name: "Helper", policy: .accessory)
        let daemon = MockRunningApp(pid: 104, bundleID: "com.apple.daemon", name: "Daemon", policy: .prohibited)

        let terminator = AppTerminator(
            workspace: MockWorkspace(runningApplications: [selfApp, safari, notes, menuBarHelper, daemon]),
            selfPID: 100,
            selfBundleIdentifier: "com.panicbutton.app",
            closeFinderWindows: { true }
        )

        let result = terminator.forceQuitAll(excludedBundleIdentifiers: [])

        #expect(result.terminatedNames == ["Safari", "Notes"])
        #expect(result.failedNames.isEmpty)
        #expect(result.excludedCount == 0)
        #expect(selfApp.forceTerminateCallCount == 0)
        #expect(safari.forceTerminateCallCount == 1)
        #expect(notes.forceTerminateCallCount == 1)
        #expect(menuBarHelper.forceTerminateCallCount == 0)
        #expect(daemon.forceTerminateCallCount == 0)
    }

    @Test("Respects excluded bundle identifiers and tracks failed terminations")
    func respectsExcludedAppsAndTracksFailures() {
        let safari = MockRunningApp(pid: 201, bundleID: "com.apple.Safari", name: "Safari")
        let finder = MockRunningApp(pid: 202, bundleID: "com.apple.finder", name: "Finder")
        let stubborn = MockRunningApp(
            pid: 203,
            bundleID: "com.example.Stubborn",
            name: "Stubborn",
            forceTerminateReturnValue: false
        )

        let terminator = AppTerminator(
            workspace: MockWorkspace(runningApplications: [safari, finder, stubborn]),
            selfPID: 100,
            selfBundleIdentifier: "com.panicbutton.app",
            closeFinderWindows: { true }
        )

        let result = terminator.forceQuitAll(excludedBundleIdentifiers: ["com.apple.finder"])

        #expect(result.terminatedNames == ["Safari"])
        #expect(result.failedNames == ["Stubborn"])
        #expect(result.excludedCount == 1)
        #expect(finder.forceTerminateCallCount == 0)
        #expect(safari.forceTerminateCallCount == 1)
        #expect(stubborn.forceTerminateCallCount == 1)
    }

    @Test("Closes Finder windows whether or not Finder is excluded, before quitting it", arguments: [true, false])
    func closesFinderWindows(finderExcluded: Bool) {
        let finder = MockRunningApp(pid: 301, bundleID: "com.apple.finder", name: "Finder")
        let safari = MockRunningApp(pid: 302, bundleID: "com.apple.Safari", name: "Safari")
        var quitCountsAtClose: [[Int]] = []

        let terminator = AppTerminator(
            workspace: MockWorkspace(runningApplications: [finder, safari]),
            selfPID: 100,
            selfBundleIdentifier: "com.panicbutton.app",
            closeFinderWindows: {
                quitCountsAtClose.append([safari.forceTerminateCallCount, finder.forceTerminateCallCount])
                return false
            }
        )

        let result = terminator.forceQuitAll(excludedBundleIdentifiers: finderExcluded ? ["com.apple.finder"] : [])

        #expect(quitCountsAtClose == [[1, 0]])
        #expect(finder.forceTerminateCallCount == (finderExcluded ? 0 : 1))
        #expect(result.finderWindowsFailed)
    }

    @Test("openApplications excludes self, non-regular, and already terminated apps")
    func openApplicationsFiltering() {
        let selfApp = MockRunningApp(pid: 100, bundleID: "com.panicbutton.app", name: "PanicButton")
        let terminated = MockRunningApp(pid: 105, bundleID: "com.apple.TextEdit", name: "TextEdit", isTerminated: true)
        let safari = MockRunningApp(pid: 101, bundleID: "com.apple.Safari", name: "Safari")
        let calendar = MockRunningApp(pid: 102, bundleID: "com.apple.iCal", name: "Calendar")

        let terminator = AppTerminator(
            workspace: MockWorkspace(runningApplications: [selfApp, terminated, safari, calendar]),
            selfPID: 100,
            selfBundleIdentifier: "com.panicbutton.app"
        )

        let open = terminator.openApplications()
        #expect(open.map(\.name) == ["Calendar", "Safari"])
    }
}

@Suite("ExclusionStore Tests")
@MainActor
struct ExclusionStoreTests {
    @Test("Persists added, removed, and cleared excluded apps in UserDefaults")
    func persistenceRoundTrip() {
        let suiteName = "com.panicbutton.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)
        #expect(store.excludedApps.isEmpty)

        let safari = ExcludedApp(bundleIdentifier: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app")
        let finder = ExcludedApp(bundleIdentifier: "com.apple.finder", name: "Finder")

        store.add(safari)
        store.add(finder)

        #expect(store.excludedApps.map(\.name) == ["Finder", "Safari"])
        #expect(store.isExcluded(bundleIdentifier: "com.apple.Safari"))

        let reloaded = ExclusionStore(defaults: defaults)
        #expect(reloaded.excludedApps.map(\.bundleIdentifier) == ["com.apple.finder", "com.apple.Safari"])

        reloaded.remove(bundleIdentifier: "com.apple.Safari")
        #expect(!reloaded.isExcluded(bundleIdentifier: "com.apple.Safari"))

        reloaded.clearAll()
        #expect(reloaded.excludedApps.isEmpty)
    }

    @Test("Supports reordering and inserting excluded apps at custom indices and persists order")
    func customOrderPersistenceAndReordering() {
        let suiteName = "com.panicbutton.tests.reorder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)
        let finder = ExcludedApp(bundleIdentifier: "com.apple.finder", name: "Finder")
        let notes = ExcludedApp(bundleIdentifier: "com.apple.Notes", name: "Notes")
        let safari = ExcludedApp(bundleIdentifier: "com.apple.Safari", name: "Safari")
        let terminal = ExcludedApp(bundleIdentifier: "com.apple.Terminal", name: "Terminal")

        store.add(finder)
        store.add(notes)
        store.add(safari)
        #expect(store.excludedApps.map(\.name) == ["Finder", "Notes", "Safari"])

        // Reorder within list: move Safari to index 0
        store.move(bundleIdentifier: "com.apple.Safari", to: 0)
        #expect(store.excludedApps.map(\.name) == ["Safari", "Finder", "Notes"])

        // Insert new app at explicit index 1
        store.add(terminal, at: 1)
        #expect(store.excludedApps.map(\.name) == ["Safari", "Terminal", "Finder", "Notes"])

        // Reorder down: move Safari (0) to index 2 (after Finder)
        store.move(bundleIdentifier: "com.apple.Safari", to: 2)
        #expect(store.excludedApps.map(\.name) == ["Terminal", "Finder", "Safari", "Notes"])

        // Custom order persists across reloads
        let reloaded = ExclusionStore(defaults: defaults)
        #expect(reloaded.excludedApps.map(\.name) == ["Terminal", "Finder", "Safari", "Notes"])
    }

    @Test("Migrates legacy apps key to excluded apps key")
    func migratesLegacyKey() throws {
        let suiteName = "com.panicbutton.tests.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyApps = [
            ExcludedApp(bundleIdentifier: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app"),
            ExcludedApp(bundleIdentifier: "com.apple.finder", name: "Finder")
        ]
        let encoded = try JSONEncoder().encode(legacyApps)
        defaults.set(encoded, forKey: ExclusionStore.legacyExcludedAppsKey)

        let store = ExclusionStore(defaults: defaults)
        #expect(store.excludedApps.map(\.name) == ["Finder", "Safari"])
        #expect(defaults.data(forKey: ExclusionStore.excludedAppsKey) == encoded)
        #expect(defaults.object(forKey: ExclusionStore.legacyExcludedAppsKey) == nil)
    }

    @Test("Persists and clamps hold duration including 0s instant mode")
    func holdDurationPersistence() {
        let suiteName = "com.panicbutton.tests.hold.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)
        #expect(store.holdDuration == ExclusionStore.defaultHoldDuration)

        store.holdDuration = 0.0
        let reloadedInstant = ExclusionStore(defaults: defaults)
        #expect(reloadedInstant.holdDuration == 0.0)

        reloadedInstant.holdDuration = 3.5
        let reloadedHold = ExclusionStore(defaults: defaults)
        #expect(reloadedHold.holdDuration == 3.5)

        reloadedHold.holdDuration = 99.0
        #expect(reloadedHold.holdDuration == ExclusionStore.holdDurationRange.upperBound)

        reloadedHold.holdDuration = -5.0
        #expect(reloadedHold.holdDuration == 0.0)
    }

    @Test("Unlocks Best time easter egg after 10 consecutive cancels and tracks lowest remaining time")
    func bestTimeEasterEgg() {
        let suiteName = "com.panicbutton.tests.easteregg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)

        // 5 cancels then a panic trigger should reset the streak
        for _ in 0..<5 {
            store.recordHoldCancel(remainingTime: 1.2)
        }
        #expect(store.consecutiveCancelCount == 5)
        #expect(store.bestTimeEasterEggUnlocked == false)

        store.recordPanicTriggered()
        #expect(store.consecutiveCancelCount == 0)

        // 9 consecutive cancels should not unlock yet
        for i in 0..<9 {
            let outcome = store.recordHoldCancel(remainingTime: 1.0 - Double(i) * 0.05)
            #expect(outcome == .none)
        }
        #expect(store.consecutiveCancelCount == 9)
        #expect(store.bestTimeEasterEggUnlocked == false)

        // 10th consecutive cancel unlocks the easter egg
        let outcomeOnTenth = store.recordHoldCancel(remainingTime: 0.042)
        #expect(outcomeOnTenth == .unlockedEasterEgg)
        #expect(store.consecutiveCancelCount == 10)
        #expect(store.bestTimeEasterEggUnlocked == true)
        #expect(store.bestRemainingTime == 0.042)

        // Slower cancel does not overwrite best time; faster cancel sets a new record
        #expect(store.recordHoldCancel(remainingTime: 0.5) == .none)
        #expect(store.bestRemainingTime == 0.042)
        #expect(store.recordHoldCancel(remainingTime: 0.015) == .newRecord)
        #expect(store.bestRemainingTime == 0.015)

        // Failing (triggering panic) disables the easter egg and clears the best time
        store.recordPanicTriggered()
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)
        #expect(store.consecutiveCancelCount == 0)

        // Does not persist across restarts
        let reloaded = ExclusionStore(defaults: defaults)
        #expect(reloaded.bestTimeEasterEggUnlocked == false)
        #expect(reloaded.bestRemainingTime == nil)
        #expect(reloaded.consecutiveCancelCount == 0)
    }

    @Test("Completes and disables easter egg on exact or rounded 0.0s while active")
    func completesEasterEggAtZeroSeconds() {
        let suiteName = "com.panicbutton.tests.easteregg.zero.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)
        for _ in 0..<9 {
            #expect(store.recordHoldCancel(remainingTime: 0.5) == .none)
        }
        #expect(store.recordHoldCancel(remainingTime: 0.25) == .unlockedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == true)

        // Exact 0.0s while active completes and resets easter egg state
        #expect(store.recordHoldCancel(remainingTime: 0.0) == .completedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)
        #expect(store.consecutiveCancelCount == 0)

        // Requires 10 consecutive cancels again to unlock
        for _ in 0..<9 {
            #expect(store.recordHoldCancel(remainingTime: 0.4) == .none)
        }
        #expect(store.consecutiveCancelCount == 9)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.recordHoldCancel(remainingTime: 0.3) == .unlockedEasterEgg)

        // Sub-0.0005s values (rounds to 0.000s) also complete and disable
        #expect(store.recordHoldCancel(remainingTime: 0.0004) == .completedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)
        #expect(store.consecutiveCancelCount == 0)

        // Negative values clamp to 0.0s and complete when active
        for _ in 0..<9 {
            #expect(store.recordHoldCancel(remainingTime: 0.4) == .none)
        }
        #expect(store.recordHoldCancel(remainingTime: 0.3) == .unlockedEasterEgg)
        #expect(store.recordHoldCancel(remainingTime: -0.01) == .completedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)
        #expect(store.consecutiveCancelCount == 0)
    }

    @Test("Keeps easter egg active for non-zero millisecond times and ignores 0.0s before unlock")
    func nonZeroTimesAndPreUnlockZero() {
        let suiteName = "com.panicbutton.tests.easteregg.thresholds.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ExclusionStore(defaults: defaults)

        // Achieving 0.0s before unlocking should NOT complete or reset the streak
        #expect(store.recordHoldCancel(remainingTime: 0.0) == .none)
        #expect(store.consecutiveCancelCount == 1)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == 0.0)

        for _ in 0..<8 {
            #expect(store.recordHoldCancel(remainingTime: 0.5) == .none)
        }
        #expect(store.recordHoldCancel(remainingTime: 0.2) == .unlockedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == true)
        #expect(store.bestRemainingTime == 0.0)

        // Achieving 0.0s while active completes even when bestRemainingTime was already 0.0
        #expect(store.recordHoldCancel(remainingTime: 0.0) == .completedEasterEgg)
        #expect(store.bestTimeEasterEggUnlocked == false)
        #expect(store.bestRemainingTime == nil)
        #expect(store.consecutiveCancelCount == 0)

        // Unlock again and verify 0.001 and 0.0005 remain active as normal new records
        for _ in 0..<9 {
            #expect(store.recordHoldCancel(remainingTime: 0.5) == .none)
        }
        #expect(store.recordHoldCancel(remainingTime: 0.1) == .unlockedEasterEgg)
        #expect(store.recordHoldCancel(remainingTime: 0.001) == .newRecord)
        #expect(store.bestTimeEasterEggUnlocked == true)
        #expect(store.bestRemainingTime == 0.001)
        #expect(store.recordHoldCancel(remainingTime: ExclusionStore.perfectZeroThreshold) == .newRecord)
        #expect(store.bestTimeEasterEggUnlocked == true)
        #expect(store.bestRemainingTime == ExclusionStore.perfectZeroThreshold)
    }
}

@Suite("SettingsDragLogic Tests")
struct SettingsDragLogicTests {
    @Test("Evaluates drop target hits, misses, hit slop, and viewport clipping")
    func pointerOverTargetEvaluation() {
        let viewport = CGRect(x: 0, y: 0, width: 520, height: 420)
        let frames: [AppListSection: CGRect] = [
            .excluded: CGRect(x: 20, y: 20, width: 480, height: 140),
            .open: CGRect(x: 20, y: 200, width: 480, height: 320)
        ]

        // Open -> Excluded: direct hit, hit slop, and miss
        #expect(AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 90),
            sourceSection: .open,
            sectionFrames: frames,
            viewportFrame: viewport
        ))
        #expect(AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 166),
            sourceSection: .open,
            sectionFrames: frames,
            viewportFrame: viewport,
            hitSlop: 8
        ))
        #expect(!AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 175),
            sourceSection: .open,
            sectionFrames: frames,
            viewportFrame: viewport,
            hitSlop: 8
        ))

        // Excluded -> Open: direct hit and miss
        #expect(AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 260),
            sourceSection: .excluded,
            sectionFrames: frames,
            viewportFrame: viewport
        ))
        #expect(!AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 120),
            sourceSection: .excluded,
            sectionFrames: frames,
            viewportFrame: viewport
        ))

        // Viewport clipping: pointer inside raw .open frame (y=470 <= 520) but below viewportFrame.maxY (420)
        #expect(!AppDragDropEvaluator.isPointerOverTarget(
            pointer: CGPoint(x: 200, y: 470),
            sourceSection: .excluded,
            sectionFrames: frames,
            viewportFrame: viewport,
            hitSlop: 8
        ))
    }

    @Test("Triggers auto-scroll only when target section extends outside viewport edge")
    func autoScrollEvaluation() {
        let viewport = CGRect(x: 0, y: 0, width: 520, height: 420)

        // Excluded scrolled above viewport, pointer near top edge
        let scrolledDownFrames: [AppListSection: CGRect] = [
            .excluded: CGRect(x: 20, y: -120, width: 480, height: 140),
            .open: CGRect(x: 20, y: 40, width: 480, height: 420)
        ]
        #expect(AppDragDropEvaluator.autoScrollSection(
            pointer: CGPoint(x: 200, y: 20),
            sourceSection: .open,
            sectionFrames: scrolledDownFrames,
            viewportFrame: viewport
        ) == .excluded)

        // Middle of viewport should not trigger auto-scroll
        #expect(AppDragDropEvaluator.autoScrollSection(
            pointer: CGPoint(x: 200, y: 210),
            sourceSection: .open,
            sectionFrames: scrolledDownFrames,
            viewportFrame: viewport
        ) == nil)

        // Excluded already fully visible should not trigger auto-scroll
        let fullyVisibleFrames: [AppListSection: CGRect] = [
            .excluded: CGRect(x: 20, y: 16, width: 480, height: 120),
            .open: CGRect(x: 20, y: 160, width: 480, height: 180)
        ]
        #expect(AppDragDropEvaluator.autoScrollSection(
            pointer: CGPoint(x: 200, y: 10),
            sourceSection: .open,
            sectionFrames: fullyVisibleFrames,
            viewportFrame: viewport
        ) == nil)

        // Open scrolled below viewport, pointer near bottom edge
        let scrolledUpFrames: [AppListSection: CGRect] = [
            .excluded: CGRect(x: 20, y: 20, width: 480, height: 220),
            .open: CGRect(x: 20, y: 260, width: 480, height: 320)
        ]
        #expect(AppDragDropEvaluator.autoScrollSection(
            pointer: CGPoint(x: 200, y: 390),
            sourceSection: .excluded,
            sectionFrames: scrolledUpFrames,
            viewportFrame: viewport
        ) == .open)
    }

    @Test("Parses valid .app bundles and rejects self or non-application URLs")
    func excludedAppFromApplicationURL() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanicButtonDragTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appURL = tempDir.appendingPathComponent("SampleTool.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.SampleTool",
            "CFBundleDisplayName": "Sample Tool",
            "CFBundleName": "SampleTool"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let parsed = AppDragDropEvaluator.excludedApp(
            fromApplicationURL: appURL,
            excludingBundleIdentifier: "com.panicbutton.app"
        )
        #expect(parsed == ExcludedApp(
            bundleIdentifier: "com.example.SampleTool",
            name: "Sample Tool",
            bundlePath: appURL.path
        ))

        #expect(AppDragDropEvaluator.excludedApp(
            fromApplicationURL: appURL,
            excludingBundleIdentifier: "com.example.SampleTool"
        ) == nil)

        let textFileURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: textFileURL)
        #expect(AppDragDropEvaluator.excludedApp(
            fromApplicationURL: textFileURL,
            excludingBundleIdentifier: "com.panicbutton.app"
        ) == nil)
    }

    @Test("Computes alphabetical insertion index using case-insensitive ordering")
    func alphabeticalInsertionIndexEvaluation() {
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "Alpha", in: []) == 0)

        let existing = ["Calendar", "finder", "Notes"]
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "Activity Monitor", in: existing) == 0)
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "discord", in: existing) == 1)
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "Mail", in: existing) == 2)
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "safari", in: existing) == 3)
        #expect(AppDragDropEvaluator.alphabeticalInsertionIndex(for: "finder", in: existing) == 2)
    }

    @Test("Continuously computes live insertion index with hysteresis dead zone")
    func liveInsertionIndexEvaluation() {
        let listTop: CGFloat = 100
        let slotHeight: CGFloat = 46

        // Empty list returns nil
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 120,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 0,
            currentIndex: nil
        ) == nil)

        // Initial entry maps above-top, each slot, and below-bottom cleanly
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 60,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: nil
        ) == 0)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 120,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: nil
        ) == 0)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 160,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: nil
        ) == 1)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 210,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: nil
        ) == 2)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 320,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: nil
        ) == 3)

        // Hysteresis holds current index (1: relativeY 46...92, ±5 => 41...97)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 142,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 5
        ) == 1)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 196,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 5
        ) == 1)

        // Moving past hysteresis transitions cleanly
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 140,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 5
        ) == 0)
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 198,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 5
        ) == 2)

        // Fast jump across multiple slots updates immediately
        #expect(AppDragDropEvaluator.insertionIndex(
            forCardCenterY: 260,
            listTop: listTop,
            slotHeight: slotHeight,
            itemCount: 3,
            currentIndex: 0,
            hysteresis: 5
        ) == 3)
    }

    @Test("Identifies hovered section across both lists with direct hit priority")
    func hoveredSectionEvaluation() {
        let viewport = CGRect(x: 0, y: 0, width: 520, height: 420)
        let frames: [AppListSection: CGRect] = [
            .excluded: CGRect(x: 20, y: 20, width: 480, height: 140),
            .open: CGRect(x: 20, y: 178, width: 480, height: 220)
        ]

        #expect(AppDragDropEvaluator.hoveredSection(
            pointer: CGPoint(x: 200, y: 100),
            sectionFrames: frames,
            viewportFrame: viewport
        ) == .excluded)
        #expect(AppDragDropEvaluator.hoveredSection(
            pointer: CGPoint(x: 200, y: 250),
            sectionFrames: frames,
            viewportFrame: viewport
        ) == .open)
        #expect(AppDragDropEvaluator.hoveredSection(
            pointer: CGPoint(x: 200, y: 169),
            sectionFrames: frames,
            viewportFrame: viewport,
            hitSlop: 4
        ) == nil)
    }

    @Test("Preserves custom open-app order across refreshes, reorders, and cross-list placement")
    func openAppsCustomOrdering() {
        let calendar = OpenAppInfo(processIdentifier: 1, bundleIdentifier: "com.apple.iCal", name: "Calendar", bundlePath: nil)
        let finder = OpenAppInfo(processIdentifier: 2, bundleIdentifier: "com.apple.finder", name: "Finder", bundlePath: nil)
        let notes = OpenAppInfo(processIdentifier: 3, bundleIdentifier: "com.apple.Notes", name: "Notes", bundlePath: nil)
        let safari = OpenAppInfo(processIdentifier: 4, bundleIdentifier: "com.apple.Safari", name: "Safari", bundlePath: nil)

        // Move Safari to index 0 among [Calendar, Finder, Notes]
        let reordered = AppDragDropEvaluator.moveOpenApp(
            in: [calendar, finder, notes, safari],
            movingRowID: safari.id,
            toVisibleIndex: 0,
            amongRemainingVisible: [calendar, finder, notes]
        )
        #expect(reordered.map(\.name) == ["Safari", "Calendar", "Finder", "Notes"])

        // Refreshing with a newly launched app preserves custom order and inserts the new app alphabetically
        let terminal = OpenAppInfo(processIdentifier: 5, bundleIdentifier: "com.apple.Terminal", name: "Terminal", bundlePath: nil)
        let merged = AppDragDropEvaluator.mergeOpenApps(
            liveApps: [calendar, finder, notes, safari, terminal],
            previousOrder: reordered
        )
        #expect(merged.map(\.name) == ["Safari", "Calendar", "Finder", "Notes", "Terminal"])

        // Placing an excluded app back into visible list at index 1 (between Safari and Finder when Calendar is filtered/hidden)
        let placed = AppDragDropEvaluator.placeOpenApp(
            in: merged,
            bundleIdentifier: "com.apple.Notes",
            atVisibleIndex: 1,
            amongVisible: [safari, finder, terminal]
        )
        #expect(placed.filter { $0.id != calendar.id }.map(\.name) == ["Safari", "Notes", "Finder", "Terminal"])
    }
}
