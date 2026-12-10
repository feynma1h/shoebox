import SwiftUI

/// The scrolling photo grid: optional folder tiles, then date sections of
/// square thumbnails. Renders purely from a prepared `GridSnapshot`.
struct MediaGridView: View {
    let snapshot: GridSnapshot
    let folders: [FolderNode]
    /// Width available to the grid content, measured by the parent.
    let width: CGFloat
    /// Open scrolled to the newest items (bottom), like the Photos library.
    let startsAtNewest: Bool
    @Binding var zoomLevel: Int
    /// The page's selection (see `GridSelection`).
    @Binding var selection: GridSelection
    /// The selection in grid order, kept by the page.
    let selectedItems: [MediaItem]
    let onOpenFolder: (FolderNode) -> Void
    /// Item to open scrolled to (its row at the top), if any: the month card tapped.
    var initialItem: Int? = nil
    /// The items on screen changed (by scrolling or zooming): the first and last visible
    /// item, and whether the grid rests at the end it opens at (the newest end of the
    /// Library, the top of a folder).
    var onVisibleItems: (VisibleItems) -> Void = { _ in }

    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    /// The default zoom level's cell width, and the gap between cells: both grow with the
    /// text size, so the grid keeps its proportions.
    @ScaledMetric(relativeTo: .body) private var defaultCell = Metrics.Library.Scaled.gridCell
    @ScaledMetric(relativeTo: .body) private var spacing = Metrics.Library.Scaled.gridSpacing
    /// Where the selection's lead was last found, so stepping it does not rescan the list.
    @State private var selectedIndexHint: Int?
    @State private var hitTester = GridHitTester()
    @State private var autoScroll: Task<Void, Never>?
    @State private var pinchReference: CGFloat = 1
    @State private var tracker = ScrollTracker()
    /// Tells this grid's cells apart from another page's showing the same items.
    @State private var gridID = UUID()
    /// The viewer session whose opening has been dealt with (iOS).
    @State private var followedSession: UUID?
    @State private var scrollPosition = ScrollPosition()
    @State private var foldersHeight: CGFloat = 0
    @State private var lastVisible: VisibleItems?
    @FocusState private var isFocused: Bool

    var body: some View {
        let columns = GridZoom.columns(forWidth: width, level: zoomLevel, defaultCell: defaultCell)
        let side = max(1, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        let pixelSize = ThumbnailTier.pixelSize(points: side, scale: displayScale)
        let layout = GridLayout(sections: snapshot.sections, columns: columns)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: spacing, pinnedViews: [.sectionHeaders]) {
                    if !folders.isEmpty {
                        FolderTilesView(folders: folders, onOpen: onOpenFolder)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foldersHeight = $0 }
                    }
                    ForEach(layout.blocks) { block in
                        Section {
                            ForEach(block.rows, id: \.self) { row in
                                GridRowView(
                                    items: snapshot.items[layout.itemRange(row: row, in: block)],
                                    columns: columns,
                                    side: side,
                                    spacing: spacing,
                                    pixelSize: pixelSize,
                                    gridID: gridID,
                                    selection: selection,
                                    selectedItems: selectedItems,
                                    hitTester: selection.isSelecting ? hitTester : nil,
                                    onOpen: open,
                                    onSelect: click,
                                    onToggle: { selection.toggle($0.id) },
                                    onEndSelection: { selection.endSelecting() }
                                )
                            }
                        } header: {
                            if !block.title.isEmpty {
                                GridSectionHeader(title: block.title, count: block.range.count)
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(startsAtNewest ? .bottom : .top, for: .initialOffset)
            .onScrollGeometryChange(for: ScrollTracker.Metrics.self) { geometry in
                ScrollTracker.Metrics(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    contentHeight: geometry.contentSize.height,
                    containerHeight: Self.visibleHeight(of: geometry)
                )
            } action: { old, new in
                // Within half a row of an end counts as at that end.
                tracker.record(old: old, new: new, tolerance: (side + spacing) / 2)
                reportVisibleItems(new, columns: columns, side: side)
                DebugHooks.trace("grid scroll offset=\(new.offset) content=\(new.contentHeight) container=\(new.containerHeight) viewerOpen=\(appState.isViewerOpen)")
            }
            .onAppear {
                guard let initialItem, let section = snapshot.sectionIndex(containing: initialItem) else { return }
                proxy.scrollTo(layout.row(forItem: initialItem, sectionIndex: section), anchor: .top)
            }
            .simultaneousGesture(pinchGesture)
            #if os(iOS)
            .gesture(SwipeToSelectGesture(
                isEnabled: selection.isSelecting,
                onBegan: { beginSwipe(at: $0) },
                onChanged: { continueSwipe(at: $0) },
                onEnded: endSwipe
            ))
            #endif
            .onChange(of: columns) {
                restorePosition(after: layout, proxy: proxy)
            }
            #if os(iOS)
            // The scroll view is laid out inside the bars (its content shows through
            // them): its frame is the part of the grid that nothing covers.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracker.unobscuredFrame = $0 }
            .scrollPosition($scrollPosition)
            .task(id: ViewerFollowKey(session: appState.viewer?.id, item: appState.viewerCurrentID, columns: columns, width: width)) {
                await followViewerItem(layout: layout, proxy: proxy)
            }
            #else
            .onChange(of: appState.viewerCurrentID) {
                revealViewerItem(layout: layout, proxy: proxy)
            }
            #endif
            .gridKeyboardNavigation(isEnabled: !appState.isViewerOpen, isFocused: $isFocused,
                                    onMove: { move($0, layout: layout, proxy: proxy) }, onOpen: openSelection,
                                    onClear: { selection.clear() })
        }
        .accessibilityAction(named: "Zoom In") { stepZoom(1) }
        .accessibilityAction(named: "Zoom Out") { stepZoom(-1) }
    }

    /// Height of the part of the scroll view that no bar covers.
    private static func visibleHeight(of geometry: ScrollGeometry) -> CGFloat {
        #if os(iOS)
        // The container is already the area inside the bars (the content merely shows
        // through them), although the insets are still reported.
        geometry.containerSize.height
        #else
        geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
        #endif
    }

    /// Works out which items are on screen from the offset alone (rows are all the same
    /// height), and tells the page when that changes.
    private func reportVisibleItems(_ metrics: ScrollTracker.Metrics, columns: Int, side: CGFloat) {
        let count = snapshot.items.count
        guard count > 0, metrics.contentHeight > 0 else { return }
        let header = folders.isEmpty ? 0 : foldersHeight + spacing
        let pitch = side + spacing
        let firstRow = Int(max(0, metrics.offset - header) / pitch)
        let lastRow = Int(max(0, metrics.offset + metrics.containerHeight - header - 1) / pitch)
        let first = min(count - 1, firstRow * columns)
        let last = min(count - 1, max(first, (lastRow + 1) * columns - 1))
        // Within half a row of the end the page opens at.
        let tolerance = pitch / 2
        let atRest = startsAtNewest
            ? metrics.offset + metrics.containerHeight >= metrics.contentHeight - tolerance
            : metrics.offset <= tolerance
        let visible = VisibleItems(range: first...last, isAtRest: atRest)
        guard visible != lastVisible else { return }
        lastVisible = visible
        onVisibleItems(visible)
    }

    // MARK: Opening and selecting

    private func open(_ item: MediaItem) {
        #if os(macOS)
        selection.selectOnly(item.id)
        #endif
        appState.openViewer(items: snapshot.items, at: item.id, fromGrid: gridID)
    }

    /// A click on the Mac: just this item, ⌘ toggles it, ⇧ extends the range to it.
    private func click(_ item: MediaItem) {
        #if os(macOS)
        let modifiers = Self.eventModifiers
        if modifiers.contains(.command) {
            selection.toggle(item.id)
        } else if modifiers.contains(.shift), let index = index(of: item.id) {
            selection.extend(to: index, in: snapshot.items)
        } else {
            selection.selectOnly(item.id)
        }
        isFocused = true
        #endif
    }

    #if os(macOS)
    /// The modifier keys of the click or key press being handled: those of the
    /// event itself, not the keyboard's state by the time SwiftUI reports it.
    private static var eventModifiers: NSEvent.ModifierFlags {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).intersection(.deviceIndependentFlagsMask)
    }
    #endif

    private func openSelection() {
        // The Mac viewer sits on top of the (still alive) grid: keys belong to it while it is open.
        guard !appState.isViewerOpen, let lead = selection.lead, let index = index(of: lead) else { return }
        open(snapshot.items[index])
    }

    #if os(iOS)
    // MARK: Swipe to select

    private func beginSwipe(at point: CGPoint) {
        guard let index = hitTester.index(at: point) else { return }
        selection.beginDrag(at: index, in: snapshot.items)
        hitTester.dragPoint = point
        autoScroll?.cancel()
        autoScroll = Task { await scrollWhileSwipingAtAnEdge() }
    }

    private func continueSwipe(at point: CGPoint) {
        hitTester.dragPoint = point
        guard let index = hitTester.index(at: point) else { return }
        if selection.isDragging {
            selection.updateDrag(to: index, in: snapshot.items)
        } else {
            // Began over a header: starts at the first cell it reaches.
            beginSwipe(at: point)
        }
    }

    private func endSwipe() {
        selection.endDrag()
        hitTester.dragPoint = nil
        autoScroll?.cancel()
        autoScroll = nil
    }

    /// While the finger rests near the top or bottom of the grid, the grid scrolls
    /// on (faster the closer it is), and the cells it brings under the finger are
    /// added, as in Photos.
    private func scrollWhileSwipingAtAnEdge() async {
        let edge = Metrics.Library.Gesture.autoScrollEdge
        let clock = ContinuousClock()
        var last = clock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: Metrics.Library.Gesture.autoScrollTick)
            let now = clock.now
            let elapsed = now - last
            last = now
            guard !Task.isCancelled, let point = hitTester.dragPoint,
                  let visible = tracker.unobscuredFrame, tracker.isScrollable else { continue }
            // The distance a full-speed tick covers, however long the tick really took.
            let step = Metrics.Library.Gesture.autoScrollSpeed * CGFloat(elapsed / .seconds(1))
            var delta: CGFloat = 0
            if point.y < visible.minY + edge {
                delta = -min(1, (visible.minY + edge - point.y) / edge) * step
            } else if point.y > visible.maxY - edge {
                delta = min(1, (point.y - (visible.maxY - edge)) / edge) * step
            }
            let target = tracker.clampedOffset(tracker.offset + delta)
            guard abs(target - tracker.offset) > 0.5 else { continue }
            scrollPosition.scrollTo(y: target)
            // Other cells are now under the still finger (once the rows have said where they are).
            if let index = hitTester.index(at: point) { selection.updateDrag(to: index, in: snapshot.items) }
        }
    }
    #endif

    #if os(macOS)
    /// Keeps the grid on the item the viewer is showing, so closing the viewer
    /// lands on the right cell.
    private func revealViewerItem(layout: GridLayout, proxy: ScrollViewProxy) {
        guard appState.isViewerOpen else { return }
        let id = appState.viewerCurrentID
        guard id != selection.lead, let row = row(ofItem: id, layout: layout) else { return }
        selection.selectOnly(id)
        proxy.scrollTo(row, anchor: .center)
    }
    #else
    private struct ViewerFollowKey: Hashable {
        var session: UUID?
        var item: MediaItem.ID
        /// A rotation or resize under the viewer lays the grid out afresh, which can
        /// leave the cell under a bar or off screen: it is looked for again.
        var columns: Int
        var width: CGFloat
    }

    /// Keeps the cell of the item the viewer is showing on screen and clear of the
    /// bars while the viewer covers the grid, as Photos does: a cell already in the
    /// clear is left alone, any other is brought to the middle. Swiping the viewer
    /// down (or closing it) then always finds the cell where the media can land.
    private func followViewerItem(layout: GridLayout, proxy: ScrollViewProxy) async {
        guard let session = appState.viewer?.id, appState.viewerGridID == nil || appState.viewerGridID == gridID else { return }
        let id = appState.viewerCurrentID
        // Just opened: not while the viewer is still zooming out of the cell. After
        // paging or a new layout: once the cell has had a chance to report where it is.
        let justOpened = followedSession != session
        try? await Task.sleep(for: justOpened ? Metrics.Library.Timing.viewerOpening : Metrics.Library.Timing.viewerCellReport)
        guard !Task.isCancelled, appState.viewer?.id == session, appState.viewerCurrentID == id else { return }
        followedSession = session
        guard let visible = tracker.unobscuredFrame, tracker.isScrollable else { return }
        if let cell = appState.viewerCellFrame {
            guard !visible.insetBy(dx: -1, dy: -1).contains(cell) else { return }
            // The cell is laid out, so where it has to go is known exactly. (Scrolling
            // to a row by anchor is avoided where possible: near the end of the grid it
            // comes to rest past the last row by the height of the bottom bar.)
            let offset = tracker.clampedOffset(tracker.offset + cell.midY - visible.midY)
            DebugHooks.trace("grid scrollTo y=\(offset) from=\(tracker.offset) cell=\(cell) clear=\(visible)")
            scrollPosition.scrollTo(y: offset)
        } else if let row = row(ofItem: id, layout: layout) {
            // Too far away to be laid out: jump to its row, then see where it landed.
            DebugHooks.trace("grid scrollTo row=\(row)")
            proxy.scrollTo(row, anchor: .center)
            try? await Task.sleep(for: Metrics.Library.Timing.gridRowLayout)
            guard !Task.isCancelled, tracker.offset > tracker.maximumOffset + 0.5 else { return }
            DebugHooks.trace("grid scrollTo corrected from=\(tracker.offset) to=\(tracker.maximumOffset)")
            scrollPosition.scrollTo(y: tracker.maximumOffset)
        }
    }
    #endif

    private func row(ofItem id: MediaItem.ID, layout: GridLayout) -> Int? {
        guard let index = index(of: id),
              let section = snapshot.sectionIndex(containing: index) else { return nil }
        return layout.row(forItem: index, sectionIndex: section)
    }

    // MARK: Zoom

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let ratio = value.magnification / pinchReference
                if ratio > Metrics.Library.Gesture.pinchIn {
                    pinchReference = value.magnification
                    stepZoom(1)
                } else if ratio < Metrics.Library.Gesture.pinchOut {
                    pinchReference = value.magnification
                    stepZoom(-1)
                }
            }
            .onEnded { _ in pinchReference = 1 }
    }

    private func stepZoom(_ delta: Int) {
        let level = GridZoom.clamp(zoomLevel + delta)
        guard level != zoomLevel else { return }
        withAnimation(.snappy) { zoomLevel = level }
    }

    /// After the column count changes, return to the same relative place.
    private func restorePosition(after layout: GridLayout, proxy: ScrollViewProxy) {
        guard layout.rowCount > 0 else { return }
        if tracker.isAtBottom {
            proxy.scrollTo(layout.rowCount - 1, anchor: .bottom)
        } else if !tracker.isAtTop {
            let row = min(layout.rowCount - 1, max(0, Int(tracker.centerFraction * Double(layout.rowCount))))
            proxy.scrollTo(row, anchor: .center)
        }
    }

    // MARK: Keyboard

    /// Position of an item in the snapshot; cheap for the selection and its neighbours.
    private func index(of id: MediaItem.ID) -> Int? {
        let found = ViewerMath.index(of: id, in: snapshot.items, near: selectedIndexHint)
        if let found { selectedIndexHint = found }
        return found
    }

    /// Arrow keys move a single selection; with ⇧ they extend it (macOS).
    private func move(_ direction: GridMoveDirection, layout: GridLayout, proxy: ScrollViewProxy) {
        let items = snapshot.items
        guard !items.isEmpty, !appState.isViewerOpen else { return }
        guard let lead = selection.lead, let current = index(of: lead) else {
            selection.selectOnly(items[items.count - 1].id)
            return
        }
        let offset = switch direction {
        case .left: -1
        case .right: 1
        case .up: -layout.columns
        case .down: layout.columns
        }
        let target = min(items.count - 1, max(0, current + offset))
        guard target != current else { return }
        #if os(macOS)
        if Self.eventModifiers.contains(.shift) {
            selection.extend(to: target, in: items)
        } else {
            selection.selectOnly(items[target].id)
        }
        #else
        selection.selectOnly(items[target].id)
        #endif
        selectedIndexHint = target
        if let section = snapshot.sectionIndex(containing: target) {
            proxy.scrollTo(layout.row(forItem: target, sectionIndex: section))
        }
    }
}

/// What part of the grid is on screen.
nonisolated struct VisibleItems: Equatable, Sendable {
    var range: ClosedRange<Int>
    var isAtRest: Bool
}

enum GridMoveDirection {
    case left, right, up, down
}

/// Remembers roughly where the user is in the grid without triggering view
/// updates while scrolling (deliberately not observable).
final class ScrollTracker {
    nonisolated struct Metrics: Equatable, Sendable {
        var offset: CGFloat
        var contentHeight: CGFloat
        var containerHeight: CGFloat
    }

    /// The part of the grid no bar covers, in window coordinates (iOS).
    var unobscuredFrame: CGRect?
    /// The content is taller than the viewport.
    private(set) var isScrollable = true
    /// How far the content is scrolled (0 at the top) and how far it can be.
    private(set) var offset: CGFloat = 0
    private(set) var maximumOffset: CGFloat = 0

    func clampedOffset(_ proposed: CGFloat) -> CGFloat { min(max(proposed, 0), maximumOffset) }

    private(set) var centerFraction = 1.0
    private(set) var isAtBottom = true
    private(set) var isAtTop = true

    /// - Parameter tolerance: how near an end counts as at it.
    func record(old: Metrics, new: Metrics, tolerance: CGFloat) {
        isScrollable = new.contentHeight > new.containerHeight + 1
        offset = new.offset
        maximumOffset = max(0, new.contentHeight - new.containerHeight)
        // A pure relayout (content height changed, offset did not) would give a
        // misleading fraction; keep the last scroll-driven value instead.
        if new.contentHeight != old.contentHeight, new.offset == old.offset, old.contentHeight > 0 { return }
        guard new.contentHeight > 0 else { return }
        centerFraction = Double((new.offset + new.containerHeight / 2) / new.contentHeight)
        isAtBottom = new.offset + new.containerHeight >= new.contentHeight - tolerance
        isAtTop = new.offset <= tolerance
    }
}

struct GridSectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer()
            Text(count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(count) items")
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background {
            // No hard-edged band when pinned over thumbnails (as in Photos): the bar
            // material fades out towards the bottom, still solid behind the text.
            Rectangle()
                .fill(.bar)
                .mask {
                    LinearGradient(
                        colors: [.black, .black, .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    /// macOS: arrow keys move the selection, Return / Space opens it, Esc clears it.
    @ViewBuilder
    func gridKeyboardNavigation(
        isEnabled: Bool,
        isFocused: FocusState<Bool>.Binding,
        onMove: @escaping (GridMoveDirection) -> Void,
        onOpen: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        self
            .focusable(isEnabled)
            .focused(isFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .left: onMove(.left)
                case .right: onMove(.right)
                case .up: onMove(.up)
                case .down: onMove(.down)
                @unknown default: break
                }
            }
            .onKeyPress(.return) { onOpen(); return .handled }
            .onKeyPress(.space) { onOpen(); return .handled }
            .onKeyPress(.escape) { onClear(); return .handled }
        #else
        self
        #endif
    }
}
