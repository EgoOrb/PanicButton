import CoreGraphics
import Foundation

public enum AppListSection: Hashable, Sendable {
    case excluded
    case open

    public var opposite: AppListSection {
        switch self {
        case .excluded:
            return .open
        case .open:
            return .excluded
        }
    }
}

public enum AppDragDropEvaluator {
    public static func isPointerOverTarget(
        pointer: CGPoint,
        sourceSection: AppListSection,
        sectionFrames: [AppListSection: CGRect],
        viewportFrame: CGRect,
        hitSlop: CGFloat = 8
    ) -> Bool {
        isPointer(
            pointer,
            overSection: sourceSection.opposite,
            sectionFrames: sectionFrames,
            viewportFrame: viewportFrame,
            hitSlop: hitSlop
        )
    }

    public static func hoveredSection(
        pointer: CGPoint,
        sectionFrames: [AppListSection: CGRect],
        viewportFrame: CGRect,
        hitSlop: CGFloat = 8
    ) -> AppListSection? {
        for section in [AppListSection.excluded, .open] {
            if isPointer(
                pointer,
                overSection: section,
                sectionFrames: sectionFrames,
                viewportFrame: viewportFrame,
                hitSlop: 0
            ) {
                return section
            }
        }
        for section in [AppListSection.excluded, .open] {
            if isPointer(
                pointer,
                overSection: section,
                sectionFrames: sectionFrames,
                viewportFrame: viewportFrame,
                hitSlop: hitSlop
            ) {
                return section
            }
        }
        return nil
    }

    private static func isPointer(
        _ pointer: CGPoint,
        overSection section: AppListSection,
        sectionFrames: [AppListSection: CGRect],
        viewportFrame: CGRect,
        hitSlop: CGFloat
    ) -> Bool {
        guard let rawTarget = sectionFrames[section] else {
            return false
        }

        let clippedTarget: CGRect
        if viewportFrame.isEmpty {
            clippedTarget = rawTarget
        } else {
            clippedTarget = rawTarget.intersection(viewportFrame)
        }

        guard !clippedTarget.isNull, !clippedTarget.isEmpty else {
            return false
        }

        return clippedTarget.insetBy(dx: -hitSlop, dy: -hitSlop).contains(pointer)
    }

    public static func autoScrollSection(
        pointer: CGPoint,
        sourceSection: AppListSection,
        sectionFrames: [AppListSection: CGRect],
        viewportFrame: CGRect,
        edgeThreshold: CGFloat = 56
    ) -> AppListSection? {
        guard !viewportFrame.isEmpty else {
            return nil
        }

        let target = sourceSection.opposite
        switch target {
        case .excluded:
            guard pointer.y <= viewportFrame.minY + edgeThreshold else {
                return nil
            }
            if let excludedFrame = sectionFrames[.excluded], excludedFrame.minY >= viewportFrame.minY - 4 {
                return nil
            }
            return .excluded

        case .open:
            guard pointer.y >= viewportFrame.maxY - edgeThreshold else {
                return nil
            }
            if let openFrame = sectionFrames[.open], openFrame.maxY <= viewportFrame.maxY + 4 {
                return nil
            }
            return .open
        }
    }

    public static func excludedApp(
        fromApplicationURL url: URL,
        excludingBundleIdentifier: String?
    ) -> ExcludedApp? {
        guard url.isFileURL,
              url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty,
              bundleID != excludingBundleIdentifier else {
            return nil
        }

        let displayName =
            (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
            (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
            url.deletingPathExtension().lastPathComponent

        return ExcludedApp(
            bundleIdentifier: bundleID,
            name: displayName,
            bundlePath: url.path
        )
    }

    public static func alphabeticalInsertionIndex(
        for appName: String,
        in existingNames: [String]
    ) -> Int {
        existingNames.firstIndex {
            appName.localizedCaseInsensitiveCompare($0) == .orderedAscending
        } ?? existingNames.count
    }

    public static func insertionIndex(
        forCardCenterY cardCenterY: CGFloat,
        listTop: CGFloat,
        slotHeight: CGFloat,
        itemCount: Int,
        currentIndex: Int?,
        hysteresis: CGFloat = 5
    ) -> Int? {
        guard itemCount > 0, slotHeight > 0 else {
            return nil
        }

        let relativeY = cardCenterY - listTop

        if let current = currentIndex, current >= 0, current <= itemCount {
            let upperBoundary = CGFloat(current) * slotHeight - hysteresis
            let lowerBoundary = CGFloat(current + 1) * slotHeight + hysteresis
            if relativeY >= upperBoundary && relativeY <= lowerBoundary {
                return current
            }
        }

        let rawIndex = Int(floor(relativeY / slotHeight))
        return min(max(rawIndex, 0), itemCount)
    }

    public static func mergeOpenApps(
        liveApps: [OpenAppInfo],
        previousOrder: [OpenAppInfo]
    ) -> [OpenAppInfo] {
        guard !previousOrder.isEmpty else {
            return liveApps
        }

        var remaining = liveApps
        var merged: [OpenAppInfo] = []

        for previous in previousOrder {
            if let matchIndex = remaining.firstIndex(where: { matchesOpenApp($0, previous) }) {
                merged.append(remaining.remove(at: matchIndex))
            }
        }

        for newApp in remaining {
            let insertionIndex = alphabeticalInsertionIndex(
                for: newApp.name,
                in: merged.map(\.name)
            )
            merged.insert(newApp, at: insertionIndex)
        }

        return merged
    }

    public static func moveOpenApp(
        in openApps: [OpenAppInfo],
        movingRowID: String,
        toVisibleIndex destinationIndex: Int,
        amongRemainingVisible remainingVisible: [OpenAppInfo]
    ) -> [OpenAppInfo] {
        guard let sourceIndex = openApps.firstIndex(where: { $0.id == movingRowID }) else {
            return openApps
        }

        var updated = openApps
        let movingApp = updated.remove(at: sourceIndex)
        let clampedDestination = min(max(destinationIndex, 0), remainingVisible.count)

        if clampedDestination < remainingVisible.count {
            let anchor = remainingVisible[clampedDestination]
            if let anchorIndex = updated.firstIndex(where: { $0.id == anchor.id }) {
                updated.insert(movingApp, at: anchorIndex)
                return updated
            }
        } else if let lastVisible = remainingVisible.last,
                  let lastIndex = updated.firstIndex(where: { $0.id == lastVisible.id }) {
            updated.insert(movingApp, at: lastIndex + 1)
            return updated
        }

        updated.append(movingApp)
        return updated
    }

    public static func placeOpenApp(
        in openApps: [OpenAppInfo],
        bundleIdentifier: String,
        atVisibleIndex destinationIndex: Int,
        amongVisible visible: [OpenAppInfo]
    ) -> [OpenAppInfo] {
        guard let sourceIndex = openApps.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return openApps
        }

        let movingApp = openApps[sourceIndex]
        let remainingVisible = visible.filter { $0.id != movingApp.id }
        return moveOpenApp(
            in: openApps,
            movingRowID: movingApp.id,
            toVisibleIndex: destinationIndex,
            amongRemainingVisible: remainingVisible
        )
    }

    private static func matchesOpenApp(_ lhs: OpenAppInfo, _ rhs: OpenAppInfo) -> Bool {
        if let lhsBundle = lhs.bundleIdentifier, let rhsBundle = rhs.bundleIdentifier,
           !lhsBundle.isEmpty, !rhsBundle.isEmpty {
            return lhsBundle == rhsBundle && lhs.processIdentifier == rhs.processIdentifier
        }
        return lhs.id == rhs.id
    }
}
