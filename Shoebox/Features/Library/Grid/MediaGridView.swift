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
    let onOpenFolder: (FolderNode) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    @State private var selectedID: MediaItem.ID?
    /// Where `selectedID` was last found, so stepping the selection does not rescan the list.
    @State private var selectedIndexHint: Int?
    @State private var pinchReference: CGFloat = 1
    @State private var tracker = ScrollTracker()
    @FocusState private var isFocused: Bool

    var body: some View {
        let columns = GridZoom.columns(forWidth: width, level: zoomLevel)
        let side = max(1, (width - CGFloat(columns - 1) * GridMetrics.spacing) / CGFloat(columns))
        let pixelSize = ThumbnailTier.pixelSize(points: side, scale: displayScale)
        let layout = GridLayout(sections: snapshot.sections, columns: columns)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: GridMetrics.spacing, pinnedViews: [.sectionHeaders]) {
                    if !folders.isEmpty {
                        FolderTilesView(folders: folders, onOpen: onOpenFolder)
                    }
                    ForEach(layout.blocks) { block in
                        Section {
                            ForEach(block.rows, id: \.self) { row in
                                GridRowView(
                                    items: snapshot.items[layout.itemRange(row: row, in: block)],
                                    columns: columns,
                                    side: side,
                                    pixelSize: pixelSize,
                                    selectedID: Self.showsSelection ? selectedID : nil,
                                    onOpen: open,
                                    onSelect: select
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
                    containerHeight: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
                )
            } action: { old, new in
                tracker.record(old: old, new: new)
            }
            .simultaneousGesture(pinchGesture)
            .onChange(of: columns) {
                restorePosition(after: layout, proxy: proxy)
            }
            .onChange(of: appState.viewerCurrentID) {
                revealViewerItem(layout: layout, proxy: proxy)
            }
            .gridKeyboardNavigation(isEnabled: !appState.isViewerOpen, isFocused: $isFocused,
                                    onMove: { move($0, layout: layout, proxy: proxy) }, onOpen: openSelection)
        }
        .accessibilityAction(named: "Zoom In") { stepZoom(1) }
        .accessibilityAction(named: "Zoom Out") { stepZoom(-1) }
    }

    /// A selection ring only makes sense with a pointer and keyboard.
    private static var showsSelection: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    // MARK: Opening

    private func open(_ item: MediaItem) {
        selectedID = item.id
        appState.openViewer(items: snapshot.items, at: item.id)
    }

    private func select(_ item: MediaItem) {
        selectedID = item.id
        isFocused = true
    }

    private func openSelection() {
        // The Mac viewer sits on top of the (still alive) grid: keys belong to it while it is open.
        guard !appState.isViewerOpen, let selectedID, let index = index(of: selectedID) else { return }
        open(snapshot.items[index])
    }

    /// Keeps the grid on the item the viewer is showing, so closing the viewer
    /// (and its zoom transition) lands on the right cell.
    private func revealViewerItem(layout: GridLayout, proxy: ScrollViewProxy) {
        guard appState.isViewerOpen else { return }
        let id = appState.viewerCurrentID
        guard id != selectedID, let row = row(ofItem: id, layout: layout) else { return }
        selectedID = id
        proxy.scrollTo(row, anchor: .center)
    }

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
                if ratio > 1.35 {
                    pinchReference = value.magnification
                    stepZoom(1)
                } else if ratio < 0.74 {
                    pinchReference = value.magnification
                    stepZoom(-1)
                }
            }
            .onEnded { _ in pinchReference = 1 }
    }

    private func stepZoom(_ delta: Int) {
        let level = GridZoom.clamp(zoomLevel + delta)
        guard level != zoomLevel else { return }
        withAnimation(.snappy(duration: 0.3)) { zoomLevel = level }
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

    private func move(_ direction: GridMoveDirection, layout: GridLayout, proxy: ScrollViewProxy) {
        let items = snapshot.items
        guard !items.isEmpty, !appState.isViewerOpen else { return }
        guard let selectedID, let current = index(of: selectedID) else {
            self.selectedID = items[items.count - 1].id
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
        self.selectedID = items[target].id
        selectedIndexHint = target
        if let section = snapshot.sectionIndex(containing: target) {
            proxy.scrollTo(layout.row(forItem: target, sectionIndex: section))
        }
    }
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

    private(set) var centerFraction = 1.0
    private(set) var isAtBottom = true
    private(set) var isAtTop = true

    func record(old: Metrics, new: Metrics) {
        // A pure relayout (content height changed, offset did not) would give a
        // misleading fraction; keep the last scroll-driven value instead.
        if new.contentHeight != old.contentHeight, new.offset == old.offset, old.contentHeight > 0 { return }
        guard new.contentHeight > 0 else { return }
        centerFraction = Double((new.offset + new.containerHeight / 2) / new.contentHeight)
        isAtBottom = new.offset + new.containerHeight >= new.contentHeight - 24
        isAtTop = new.offset <= 24
    }
}

struct GridSectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer(minLength: 8)
            Text(count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(count) items")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    /// macOS: arrow keys move the selection, Return / Space opens it.
    @ViewBuilder
    func gridKeyboardNavigation(
        isEnabled: Bool,
        isFocused: FocusState<Bool>.Binding,
        onMove: @escaping (GridMoveDirection) -> Void,
        onOpen: @escaping () -> Void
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
        #else
        self
        #endif
    }
}
