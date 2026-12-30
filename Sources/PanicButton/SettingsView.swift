import AppKit
import PanicButtonCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var openApps: [OpenAppInfo] = []
    private let terminator: AppTerminator
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isDragActive = false
    private var hasPendingRefresh = false

    init(terminator: AppTerminator) {
        self.terminator = terminator
        refreshOpenApps()
        subscribeToWorkspaceNotifications()
    }

    func refreshOpenApps() {
        openApps = AppDragDropEvaluator.mergeOpenApps(
            liveApps: terminator.openApplications(),
            previousOrder: openApps
        )
    }

    func moveOpenApp(
        id: String,
        toVisibleIndex destinationIndex: Int,
        amongRemainingVisible remainingVisible: [OpenAppInfo]
    ) {
        openApps = AppDragDropEvaluator.moveOpenApp(
            in: openApps,
            movingRowID: id,
            toVisibleIndex: destinationIndex,
            amongRemainingVisible: remainingVisible
        )
    }

    func placeOpenApp(
        bundleIdentifier: String,
        atVisibleIndex destinationIndex: Int,
        amongVisible visible: [OpenAppInfo]
    ) {
        openApps = AppDragDropEvaluator.placeOpenApp(
            in: openApps,
            bundleIdentifier: bundleIdentifier,
            atVisibleIndex: destinationIndex,
            amongVisible: visible
        )
    }

    func setDragActive(_ active: Bool) {
        isDragActive = active
        if !active && hasPendingRefresh {
            hasPendingRefresh = false
            refreshOpenApps()
        }
    }

    func tearDown() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func subscribeToWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.isDragActive {
                        self.hasPendingRefresh = true
                    } else {
                        self.refreshOpenApps()
                    }
                }
            }
            workspaceObservers.append(token)
        }
    }
}

private let settingsDragSpace = "settingsDragSpace"

private struct RowFrameID: Hashable, Sendable {
    let section: AppListSection
    let id: String
}

private struct SectionFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [AppListSection: CGRect] = [:]

    static func reduce(value: inout [AppListSection: CGRect], nextValue: () -> [AppListSection: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ListCardFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [AppListSection: CGRect] = [:]

    static func reduce(value: inout [AppListSection: CGRect], nextValue: () -> [AppListSection: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct RowFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [RowFrameID: CGRect] = [:]

    static func reduce(value: inout [RowFrameID: CGRect], nextValue: () -> [RowFrameID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ScrollViewportPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

private enum PendingDropAction {
    case reorderExcluded(bundleIdentifier: String, destinationIndex: Int)
    case reorderOpen(rowID: String, destinationIndex: Int, remainingVisible: [OpenAppInfo])
    case moveOpenToExcluded(app: ExcludedApp, destinationIndex: Int)
    case moveExcludedToOpen(bundleIdentifier: String, destinationIndex: Int, visibleOpen: [OpenAppInfo])
    case cancel
}

private struct ActiveAppDrag {
    let id: UUID
    let app: ExcludedApp
    let sourceRowID: String
    let sourceSection: AppListSection
    let sourceIndex: Int
    let sourceRect: CGRect
    let grabOffset: CGSize
    var pointerLocation: CGPoint
    var lastPointerX: CGFloat
    var tiltAngle: Double
    var hoveredSection: AppListSection?
    var isSettling: Bool
    var pendingAction: PendingDropAction?
}

struct SettingsView: View {
    @ObservedObject var store: ExclusionStore
    @ObservedObject var viewModel: SettingsViewModel

    @State private var searchText: String = ""
    @State private var sectionFrames: [AppListSection: CGRect] = [:]
    @State private var listCardFrames: [AppListSection: CGRect] = [:]
    @State private var rowFrames: [RowFrameID: CGRect] = [:]
    @State private var scrollViewportFrame: CGRect = .zero
    @State private var activeDrag: ActiveAppDrag?
    @State private var isExternalDropTargeted: Bool = false
    @State private var lastAutoScrollSection: AppListSection?
    @State private var excludedGapIndex: Int?
    @State private var openGapIndex: Int?
    @State private var animateGapChange: Bool = true
    @Namespace private var appRowNamespace

    private var nonExcludedOpenApps: [OpenAppInfo] {
        viewModel.openApps.filter { !store.isExcluded(bundleIdentifier: $0.bundleIdentifier) }
    }

    private var filteredOpenApps: [OpenAppInfo] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nonExcludedOpenApps
        }
        return nonExcludedOpenApps.filter { app in
            app.name.localizedCaseInsensitiveContains(searchText) ||
            (app.bundleIdentifier?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    private var isExcludedTargetHovered: Bool {
        if isExternalDropTargeted {
            return true
        }
        guard let drag = activeDrag, !drag.isSettling else { return false }
        return drag.sourceSection == .open && drag.hoveredSection == .excluded
    }

    private var isOpenTargetHovered: Bool {
        guard let drag = activeDrag, !drag.isSettling else { return false }
        return drag.sourceSection == .excluded && drag.hoveredSection == .open
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            excludedAppsSection(scrollProxy: scrollProxy)
                                .id(AppListSection.excluded)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: SectionFramesPreferenceKey.self,
                                            value: [.excluded: geo.frame(in: .named(settingsDragSpace))]
                                        )
                                    }
                                )
                                .dropDestination(for: URL.self) { urls, _ in
                                    handleExternalDrop(urls: urls)
                                } isTargeted: { targeted in
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        isExternalDropTargeted = targeted
                                    }
                                }

                            openAppsSection(scrollProxy: scrollProxy)
                                .id(AppListSection.open)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: SectionFramesPreferenceKey.self,
                                            value: [.open: geo.frame(in: .named(settingsDragSpace))]
                                        )
                                    }
                                )
                        }
                        .padding(20)
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: ScrollViewportPreferenceKey.self,
                                value: geo.frame(in: .named(settingsDragSpace))
                            )
                        }
                    )
                }

                Divider()

                optionsSection
                    .padding(20)
            }

            if let drag = activeDrag {
                Color.clear
                    .overlay(alignment: .topLeading) {
                        floatingDragCard(for: drag)
                    }
                    .allowsHitTesting(false)
                    .zIndex(100)
            }
        }
        .coordinateSpace(name: settingsDragSpace)
        .onPreferenceChange(SectionFramesPreferenceKey.self) { frames in
            sectionFrames = frames
        }
        .onPreferenceChange(ListCardFramesPreferenceKey.self) { frames in
            listCardFrames = frames
        }
        .onPreferenceChange(RowFramesPreferenceKey.self) { frames in
            rowFrames = frames
        }
        .onPreferenceChange(ScrollViewportPreferenceKey.self) { frame in
            scrollViewportFrame = frame
        }
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 580)
        .onAppear {
            viewModel.refreshOpenApps()
        }
        .onDisappear {
            commitPendingDropIfNeeded()
            activeDrag = nil
            lastAutoScrollSection = nil
            excludedGapIndex = nil
            openGapIndex = nil
            animateGapChange = true
            viewModel.setDragActive(false)
        }
    }

    private func excludedAppsSection(scrollProxy: ScrollViewProxy) -> some View {
        let draggedIndex = activeDrag?.sourceSection == .excluded
            ? store.excludedApps.firstIndex(where: { $0.bundleIdentifier == activeDrag?.sourceRowID })
            : nil
        let lastVisibleID = store.excludedApps.last(where: { app in
            !(activeDrag?.sourceSection == .excluded && activeDrag?.sourceRowID == app.bundleIdentifier)
        })?.id
        let trailingSlotIndex = draggedIndex != nil ? (store.excludedApps.count - 1) : store.excludedApps.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Excluded Applications")
                    .font(.headline)
                Spacer()
                if !store.excludedApps.isEmpty {
                    Button("Clear All") {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            store.clearAll()
                        }
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
                Button {
                    presentAddAppPanel()
                } label: {
                    Label("Add App…", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if store.excludedApps.isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 4) {
                        Text("No excluded applications")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Drag an open app here, click \"Exclude\" below, or use \"Add App…\".")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 16)
                    Spacer()
                }
                .background(sectionCardBackground(for: .excluded))
                .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.excludedApps.enumerated()), id: \.element.id) { arrayIndex, app in
                        let rowFrameID = RowFrameID(section: .excluded, id: app.bundleIdentifier)
                        let isBeingDragged = activeDrag?.sourceSection == .excluded && activeDrag?.sourceRowID == app.bundleIdentifier
                        let slotIndex = (draggedIndex != nil && arrayIndex > draggedIndex!) ? (arrayIndex - 1) : arrayIndex
                        let geometryID = isBeingDragged ? "placeholder-\(app.bundleIdentifier)" : app.bundleIdentifier

                        if !isBeingDragged {
                            insertionGap(isOpen: excludedGapIndex == slotIndex, height: activeGapHeight)
                        }

                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                HStack(spacing: 10) {
                                    Image(nsImage: AppIconHelper.icon(bundlePath: app.bundlePath, bundleIdentifier: app.bundleIdentifier))
                                        .resizable()
                                        .frame(width: 24, height: 24)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.body)
                                            .lineLimit(1)
                                        Text(app.bundleIdentifier)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)
                                }
                                .contentShape(Rectangle())
                                .gesture(
                                    makeDragGesture(
                                        app: app,
                                        sourceRowID: app.bundleIdentifier,
                                        sourceIndex: arrayIndex,
                                        sourceSection: .excluded,
                                        scrollProxy: scrollProxy
                                    )
                                )

                                Button {
                                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                        store.remove(bundleIdentifier: app.bundleIdentifier)
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(app.name) from excluded applications")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: RowFramesPreferenceKey.self,
                                        value: [rowFrameID: geo.frame(in: .named(settingsDragSpace))]
                                    )
                                }
                            )

                            if !isBeingDragged && app.id != lastVisibleID {
                                Divider().padding(.leading, 46)
                            }
                        }
                        .frame(height: isBeingDragged ? 0 : nil)
                        .clipped()
                        .opacity(isBeingDragged ? 0 : 1)
                        .matchedGeometryEffect(id: geometryID, in: appRowNamespace)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.98)),
                            removal: .opacity
                        ))
                    }

                    insertionGap(isOpen: excludedGapIndex == trailingSlotIndex, height: activeGapHeight)
                }
                .frame(minHeight: activeDrag?.sourceSection == .excluded && store.excludedApps.count == 1 ? activeGapHeight : 0)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .background(sectionCardBackground(for: .excluded))
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ListCardFramesPreferenceKey.self,
                            value: [.excluded: geo.frame(in: .named(settingsDragSpace))]
                        )
                    }
                )
            }
        }
    }

    private func openAppsSection(scrollProxy: ScrollViewProxy) -> some View {
        let draggedIndex = activeDrag?.sourceSection == .open
            ? filteredOpenApps.firstIndex(where: { $0.id == activeDrag?.sourceRowID })
            : nil
        let lastVisibleID = filteredOpenApps.last(where: { app in
            !(activeDrag?.sourceSection == .open && activeDrag?.sourceRowID == app.id)
        })?.id
        let trailingSlotIndex = draggedIndex != nil ? (filteredOpenApps.count - 1) : filteredOpenApps.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Currently Open Applications")
                    .font(.headline)
                Spacer()
                TextField("Filter…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 160)
            }

            if filteredOpenApps.isEmpty {
                HStack {
                    Spacer()
                    Text(emptyOpenAppsMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                    Spacer()
                }
                .background(sectionCardBackground(for: .open))
                .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredOpenApps.enumerated()), id: \.element.id) { arrayIndex, app in
                        let rowFrameID = RowFrameID(section: .open, id: app.id)
                        let isBeingDragged = activeDrag?.sourceSection == .open && activeDrag?.sourceRowID == app.id
                        let slotIndex = (draggedIndex != nil && arrayIndex > draggedIndex!) ? (arrayIndex - 1) : arrayIndex
                        let geometryID = isBeingDragged ? "placeholder-\(app.id)" : (app.bundleIdentifier ?? app.id)

                        if !isBeingDragged {
                            insertionGap(isOpen: openGapIndex == slotIndex, height: activeGapHeight)
                        }

                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                if let bundleID = app.bundleIdentifier {
                                    let excludedApp = ExcludedApp(
                                        bundleIdentifier: bundleID,
                                        name: app.name,
                                        bundlePath: app.bundlePath
                                    )

                                    HStack(spacing: 10) {
                                        Image(nsImage: AppIconHelper.icon(bundlePath: app.bundlePath, bundleIdentifier: app.bundleIdentifier))
                                            .resizable()
                                            .frame(width: 24, height: 24)

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(app.name)
                                                .font(.body)
                                                .lineLimit(1)
                                            Text(bundleID)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 8)
                                    }
                                    .contentShape(Rectangle())
                                    .gesture(
                                        makeDragGesture(
                                            app: excludedApp,
                                            sourceRowID: app.id,
                                            sourceIndex: arrayIndex,
                                            sourceSection: .open,
                                            scrollProxy: scrollProxy
                                        )
                                    )

                                    Button("Exclude") {
                                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                            store.add(excludedApp)
                                        }
                                    }
                                    .controlSize(.small)
                                } else {
                                    Image(nsImage: AppIconHelper.icon(bundlePath: app.bundlePath, bundleIdentifier: nil))
                                        .resizable()
                                        .frame(width: 24, height: 24)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.body)
                                            .lineLimit(1)
                                        Text("No bundle identifier")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)

                                    Text("Cannot exclude")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: RowFramesPreferenceKey.self,
                                        value: [rowFrameID: geo.frame(in: .named(settingsDragSpace))]
                                    )
                                }
                            )

                            if !isBeingDragged && app.id != lastVisibleID {
                                Divider().padding(.leading, 46)
                            }
                        }
                        .frame(height: isBeingDragged ? 0 : nil)
                        .clipped()
                        .opacity(isBeingDragged ? 0 : 1)
                        .matchedGeometryEffect(id: geometryID, in: appRowNamespace)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.98)),
                            removal: .opacity
                        ))
                    }

                    insertionGap(isOpen: openGapIndex == trailingSlotIndex, height: activeGapHeight)
                }
                .frame(minHeight: activeDrag?.sourceSection == .open && filteredOpenApps.count == 1 ? activeGapHeight : 0)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .background(sectionCardBackground(for: .open))
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ListCardFramesPreferenceKey.self,
                            value: [.open: geo.frame(in: .named(settingsDragSpace))]
                        )
                    }
                )
                .animation(.spring(response: 0.32, dampingFraction: 0.84), value: searchText)
            }
        }
    }

    private var emptyOpenAppsMessage: String {
        if viewModel.openApps.isEmpty {
            return "No other applications are currently open."
        }
        if nonExcludedOpenApps.isEmpty {
            return "All currently open applications are excluded."
        }
        return "No matching open applications."
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hold Duration")
                .font(.headline)

            HStack(spacing: 12) {
                Slider(
                    value: $store.holdDuration,
                    in: ExclusionStore.holdDurationRange,
                    step: 0.5
                )
                Text(holdDurationLabel)
                    .font(.callout.monospacedDigit())
                    .frame(width: 82, alignment: .trailing)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(sectionBackground)
        }
    }

    private var holdDurationLabel: String {
        if store.holdDuration <= 0 {
            return "0s (Instant)"
        }
        return String(format: "%.1f s", store.holdDuration)
    }

    private var sectionBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }

    private var activeGapHeight: CGFloat {
        (activeDrag?.sourceRect.height ?? 44) + 1
    }

    private func willAppearInFilteredOpenApps(_ app: ExcludedApp) -> Bool {
        guard viewModel.openApps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) else {
            return false
        }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return app.name.localizedCaseInsensitiveContains(searchText) ||
                app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
        return true
    }

    private func liveInsertionIndex(
        for drag: ActiveAppDrag,
        in section: AppListSection,
        pointerLocation: CGPoint
    ) -> Int? {
        let totalCount = section == .excluded ? store.excludedApps.count : filteredOpenApps.count
        let nonDraggedCount = (section == drag.sourceSection) ? max(0, totalCount - 1) : totalCount
        guard nonDraggedCount > 0 || section == drag.sourceSection else {
            return nil
        }
        if nonDraggedCount == 0 {
            return 0
        }

        let currentIndex = section == .excluded ? excludedGapIndex : openGapIndex
        let listTop = listCardFrames[section]?.minY ?? ((sectionFrames[section]?.minY ?? 0) + 28)
        let cardCenterY = pointerLocation.y - drag.grabOffset.height

        return AppDragDropEvaluator.insertionIndex(
            forCardCenterY: cardCenterY,
            listTop: listTop,
            slotHeight: drag.sourceRect.height + 1,
            itemCount: nonDraggedCount,
            currentIndex: currentIndex
        )
    }

    private func slotPointerLocation(
        for drag: ActiveAppDrag,
        in section: AppListSection,
        slotIndex: Int,
        compensateClosingExcludedGap: Bool = false
    ) -> CGPoint {
        let slotHeight = drag.sourceRect.height + 1
        let targetCenterX: CGFloat
        let targetCenterY: CGFloat

        if let listFrame = listCardFrames[section] {
            let yOffset: CGFloat = (compensateClosingExcludedGap && section == .open && excludedGapIndex != nil)
                ? activeGapHeight
                : 0
            targetCenterX = listFrame.midX
            targetCenterY = (listFrame.minY - yOffset) + CGFloat(slotIndex) * slotHeight + drag.sourceRect.height / 2
        } else {
            targetCenterX = drag.sourceRect.midX
            targetCenterY = drag.sourceRect.midY
        }

        return CGPoint(
            x: targetCenterX + drag.grabOffset.width,
            y: targetCenterY + drag.grabOffset.height
        )
    }

    private func insertionGap(isOpen: Bool, height: CGFloat) -> some View {
        Color.clear
            .frame(height: isOpen ? height : 0)
            .transaction { transaction in
                if !animateGapChange {
                    transaction.animation = nil
                }
            }
    }

    private func sectionCardBackground(for section: AppListSection) -> some View {
        let isActiveTarget = section == .excluded ? isExcludedTargetHovered : isOpenTargetHovered

        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(isActiveTarget ? 0.05 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isActiveTarget ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isActiveTarget ? 1.5 : 1
                    )
            )
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isActiveTarget)
    }

    private func floatingDragCard(for drag: ActiveAppDrag) -> some View {
        let originX = drag.pointerLocation.x - drag.grabOffset.width - drag.sourceRect.width / 2
        let originY = drag.pointerLocation.y - drag.grabOffset.height - drag.sourceRect.height / 2

        return HStack(spacing: 10) {
            Image(nsImage: AppIconHelper.icon(bundlePath: drag.app.bundlePath, bundleIdentifier: drag.app.bundleIdentifier))
                .resizable()
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(drag.app.name)
                    .font(.body)
                    .lineLimit(1)
                Text(drag.app.bundleIdentifier)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: drag.sourceRect.width, height: drag.sourceRect.height)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            Color(nsColor: .separatorColor).opacity(drag.isSettling ? 0 : 0.9),
                            lineWidth: 1
                        )
                )
        )
        .shadow(
            color: Color.black.opacity(drag.isSettling ? 0 : 0.2),
            radius: drag.isSettling ? 0 : 14,
            x: 0,
            y: drag.isSettling ? 0 : 6
        )
        .scaleEffect(drag.isSettling ? 1.0 : 1.02)
        .rotationEffect(.degrees(drag.isSettling ? 0 : drag.tiltAngle))
        .matchedGeometryEffect(id: drag.app.bundleIdentifier, in: appRowNamespace)
        .padding(.leading, originX)
        .padding(.top, originY)
        .transition(.asymmetric(
            insertion: .identity,
            removal: .opacity.combined(with: .scale(scale: 0.92))
        ))
    }

    private func makeDragGesture(
        app: ExcludedApp,
        sourceRowID: String,
        sourceIndex: Int,
        sourceSection: AppListSection,
        scrollProxy: ScrollViewProxy
    ) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(settingsDragSpace))
            .onChanged { value in
                handleDragChanged(
                    value: value,
                    app: app,
                    sourceRowID: sourceRowID,
                    sourceIndex: sourceIndex,
                    sourceSection: sourceSection,
                    scrollProxy: scrollProxy
                )
            }
            .onEnded { value in
                handleDragEnded(value: value)
            }
    }

    private func handleDragChanged(
        value: DragGesture.Value,
        app: ExcludedApp,
        sourceRowID: String,
        sourceIndex: Int,
        sourceSection: AppListSection,
        scrollProxy: ScrollViewProxy
    ) {
        if activeDrag == nil || activeDrag?.isSettling == true {
            if activeDrag?.isSettling == true {
                commitPendingDropIfNeeded()
            }

            let lookupID = RowFrameID(section: sourceSection, id: sourceRowID)
            let fallbackRect = CGRect(
                x: value.startLocation.x - 200,
                y: value.startLocation.y - 22,
                width: 400,
                height: 44
            )
            let sourceRect = rowFrames[lookupID] ?? fallbackRect
            let grabOffset = CGSize(
                width: value.startLocation.x - sourceRect.midX,
                height: value.startLocation.y - sourceRect.midY
            )
            let hovered = AppDragDropEvaluator.hoveredSection(
                pointer: value.location,
                sectionFrames: sectionFrames,
                viewportFrame: scrollViewportFrame
            )

            lastAutoScrollSection = nil
            viewModel.setDragActive(true)
            let newDrag = ActiveAppDrag(
                id: UUID(),
                app: app,
                sourceRowID: sourceRowID,
                sourceSection: sourceSection,
                sourceIndex: sourceIndex,
                sourceRect: sourceRect,
                grabOffset: grabOffset,
                pointerLocation: value.location,
                lastPointerX: value.location.x,
                tiltAngle: 0,
                hoveredSection: hovered,
                isSettling: false,
                pendingAction: nil
            )

            // Instantaneously swap the collapsed source row with an open gap of identical height.
            animateGapChange = false
            var noAnim = Transaction(animation: nil)
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                activeDrag = newDrag
                excludedGapIndex = sourceSection == .excluded ? sourceIndex : nil
                openGapIndex = sourceSection == .open ? sourceIndex : nil
            }
            return
        }

        guard var drag = activeDrag else { return }
        let deltaX = value.location.x - drag.lastPointerX
        let targetTilt = min(max(deltaX * 0.35, -2.5), 2.5)
        let smoothedTilt = drag.tiltAngle * 0.65 + targetTilt * 0.35

        drag.pointerLocation = value.location
        drag.lastPointerX = value.location.x
        drag.tiltAngle = abs(smoothedTilt) < 0.05 ? 0 : smoothedTilt

        let hovered = AppDragDropEvaluator.hoveredSection(
            pointer: value.location,
            sectionFrames: sectionFrames,
            viewportFrame: scrollViewportFrame
        )
        drag.hoveredSection = hovered
        activeDrag = drag

        let nextExcludedGap = hovered == .excluded
            ? liveInsertionIndex(for: drag, in: .excluded, pointerLocation: value.location)
            : nil
        let nextOpenGap = hovered == .open
            ? liveInsertionIndex(for: drag, in: .open, pointerLocation: value.location)
            : nil

        if nextExcludedGap != excludedGapIndex || nextOpenGap != openGapIndex {
            animateGapChange = true
            withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                excludedGapIndex = nextExcludedGap
                openGapIndex = nextOpenGap
            }
        }

        updateAutoScroll(for: drag, pointerLocation: value.location, scrollProxy: scrollProxy)
    }

    private func updateAutoScroll(
        for drag: ActiveAppDrag,
        pointerLocation: CGPoint,
        scrollProxy: ScrollViewProxy
    ) {
        guard !scrollViewportFrame.isEmpty else { return }
        let edgeThreshold: CGFloat = 56
        var scrollTarget: (section: AppListSection, anchor: UnitPoint)?

        if pointerLocation.y <= scrollViewportFrame.minY + edgeThreshold {
            if let excludedFrame = sectionFrames[.excluded], excludedFrame.minY < scrollViewportFrame.minY - 4 {
                scrollTarget = (.excluded, .top)
            } else if drag.sourceSection == .open,
                      let openFrame = sectionFrames[.open],
                      openFrame.minY < scrollViewportFrame.minY - 4 {
                scrollTarget = (.open, .top)
            }
        } else if pointerLocation.y >= scrollViewportFrame.maxY - edgeThreshold {
            if let openFrame = sectionFrames[.open], openFrame.maxY > scrollViewportFrame.maxY + 4 {
                scrollTarget = (.open, .bottom)
            }
        }

        if let scrollTarget {
            if scrollTarget.section != lastAutoScrollSection {
                lastAutoScrollSection = scrollTarget.section
                withAnimation(.easeInOut(duration: 0.35)) {
                    scrollProxy.scrollTo(scrollTarget.section, anchor: scrollTarget.anchor)
                }
            }
        } else {
            lastAutoScrollSection = nil
        }
    }

    private func handleDragEnded(value: DragGesture.Value) {
        guard let drag = activeDrag, !drag.isSettling else { return }

        let hovered = AppDragDropEvaluator.hoveredSection(
            pointer: value.location,
            sectionFrames: sectionFrames,
            viewportFrame: scrollViewportFrame
        )
        lastAutoScrollSection = nil

        // Same-list reorder
        if hovered == drag.sourceSection {
            let destinationIndex: Int
            let action: PendingDropAction
            if drag.sourceSection == .excluded {
                destinationIndex = excludedGapIndex ?? drag.sourceIndex
                action = .reorderExcluded(
                    bundleIdentifier: drag.app.bundleIdentifier,
                    destinationIndex: destinationIndex
                )
            } else {
                destinationIndex = openGapIndex ?? drag.sourceIndex
                let remainingVisible = filteredOpenApps.filter { $0.id != drag.sourceRowID }
                action = .reorderOpen(
                    rowID: drag.sourceRowID,
                    destinationIndex: destinationIndex,
                    remainingVisible: remainingVisible
                )
            }

            settleDrag(
                drag,
                into: drag.sourceSection,
                slotIndex: destinationIndex,
                action: action,
                reopenGap: false
            )
            return
        }

        // Cross-list move: Open -> Excluded
        if drag.sourceSection == .open && hovered == .excluded {
            if let gapIndex = excludedGapIndex, listCardFrames[.excluded] != nil {
                settleDrag(
                    drag,
                    into: .excluded,
                    slotIndex: gapIndex,
                    action: .moveOpenToExcluded(app: drag.app, destinationIndex: gapIndex),
                    reopenGap: false
                )
            } else {
                animateGapChange = true
                withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
                    excludedGapIndex = nil
                    openGapIndex = nil
                    activeDrag = nil
                    store.add(drag.app, at: 0)
                }
                viewModel.setDragActive(false)
            }
            return
        }

        // Cross-list move: Excluded -> Open
        if drag.sourceSection == .excluded && hovered == .open {
            if let gapIndex = openGapIndex,
               listCardFrames[.open] != nil,
               willAppearInFilteredOpenApps(drag.app) {
                settleDrag(
                    drag,
                    into: .open,
                    slotIndex: gapIndex,
                    action: .moveExcludedToOpen(
                        bundleIdentifier: drag.app.bundleIdentifier,
                        destinationIndex: gapIndex,
                        visibleOpen: filteredOpenApps
                    ),
                    reopenGap: false
                )
            } else {
                animateGapChange = true
                withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
                    excludedGapIndex = nil
                    openGapIndex = nil
                    activeDrag = nil
                    store.remove(bundleIdentifier: drag.app.bundleIdentifier)
                }
                viewModel.setDragActive(false)
            }
            return
        }

        // Cancel: released outside both lists -> reopen source gap and glide back home
        settleDrag(
            drag,
            into: drag.sourceSection,
            slotIndex: drag.sourceIndex,
            action: .cancel,
            reopenGap: true
        )
    }

    private func settleDrag(
        _ drag: ActiveAppDrag,
        into section: AppListSection,
        slotIndex: Int,
        action: PendingDropAction,
        reopenGap: Bool
    ) {
        let dragID = drag.id
        let destinationPoint = slotPointerLocation(
            for: drag,
            in: section,
            slotIndex: slotIndex,
            compensateClosingExcludedGap: reopenGap
        )
        let duration: Double = reopenGap ? 0.28 : 0.24

        if reopenGap {
            animateGapChange = true
        }

        withAnimation(.spring(response: duration, dampingFraction: 0.82)) {
            if reopenGap {
                excludedGapIndex = section == .excluded ? slotIndex : nil
                openGapIndex = section == .open ? slotIndex : nil
            }
            activeDrag?.isSettling = true
            activeDrag?.hoveredSection = nil
            activeDrag?.tiltAngle = 0
            activeDrag?.pendingAction = action
            activeDrag?.pointerLocation = destinationPoint
        }

        let sleepNanoseconds = UInt64(duration * 1_000_000_000)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: sleepNanoseconds)
            guard activeDrag?.id == dragID else { return }
            commitPendingDropIfNeeded()
        }
    }

    private func commitPendingDropIfNeeded() {
        guard let drag = activeDrag, let action = drag.pendingAction else { return }

        animateGapChange = false
        var noAnim = Transaction(animation: nil)
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            switch action {
            case let .reorderExcluded(bundleIdentifier, destinationIndex):
                store.move(bundleIdentifier: bundleIdentifier, to: destinationIndex)
            case let .reorderOpen(rowID, destinationIndex, remainingVisible):
                viewModel.moveOpenApp(
                    id: rowID,
                    toVisibleIndex: destinationIndex,
                    amongRemainingVisible: remainingVisible
                )
            case let .moveOpenToExcluded(app, destinationIndex):
                store.add(app, at: destinationIndex)
            case let .moveExcludedToOpen(bundleIdentifier, destinationIndex, visibleOpen):
                viewModel.placeOpenApp(
                    bundleIdentifier: bundleIdentifier,
                    atVisibleIndex: destinationIndex,
                    amongVisible: visibleOpen
                )
                store.remove(bundleIdentifier: bundleIdentifier)
            case .cancel:
                break
            }
            excludedGapIndex = nil
            openGapIndex = nil
            activeDrag = nil
        }
        viewModel.setDragActive(false)
    }

    private func handleExternalDrop(urls: [URL]) -> Bool {
        let appsToAdd = urls.compactMap {
            AppDragDropEvaluator.excludedApp(
                fromApplicationURL: $0,
                excludingBundleIdentifier: Bundle.main.bundleIdentifier
            )
        }
        guard !appsToAdd.isEmpty else {
            return false
        }

        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
            for app in appsToAdd {
                store.add(app)
            }
        }
        return true
    }

    private func presentAddAppPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Applications to Exclude"
        panel.prompt = "Exclude"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        guard panel.runModal() == .OK else { return }

        for url in panel.urls {
            guard let app = AppDragDropEvaluator.excludedApp(
                fromApplicationURL: url,
                excludingBundleIdentifier: Bundle.main.bundleIdentifier
            ) else {
                continue
            }

            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                store.add(app)
            }
        }
    }
}
