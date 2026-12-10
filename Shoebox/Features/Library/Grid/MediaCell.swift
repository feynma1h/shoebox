import SwiftUI

/// One row of square thumbnails. Rows (not cells) are the lazy unit, which
/// keeps the number of lazily managed views small for very large libraries.
struct GridRowView: View {
    let items: ArraySlice<MediaItem>
    let columns: Int
    let side: CGFloat
    /// The gap between cells.
    let spacing: CGFloat
    let pixelSize: Int
    let gridID: UUID
    let selection: GridSelection
    /// The selection in grid order, for the menu of a selected cell.
    let selectedItems: [MediaItem]
    /// Where rows say where they are, for swipe to select (iOS select mode only).
    let hitTester: GridHitTester?
    let onOpen: (MediaItem) -> Void
    let onSelect: (MediaItem) -> Void
    let onToggle: (MediaItem) -> Void
    let onEndSelection: () -> Void

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(items) { item in
                let isSelected = selection.contains(item.id)
                MediaCell(
                    item: item,
                    pixelSize: pixelSize,
                    gridID: gridID,
                    isSelected: isSelected,
                    isSelecting: selection.isSelecting,
                    // Right-clicking (long-pressing) a selected item acts on the whole
                    // selection; any other item, on just that item.
                    menuItems: isSelected && selectedItems.count > 1 ? selectedItems : [item],
                    onOpen: { onOpen(item) },
                    onSelect: { onSelect(item) },
                    onToggle: { onToggle(item) },
                    onEndSelection: onEndSelection
                )
                .frame(width: side, height: side)
            }
        }
        .frame(maxWidth: .infinity, minHeight: side, maxHeight: side, alignment: .leading)
        .gridRowHitTesting(hitTester, start: items.startIndex, count: items.count, pitch: side + spacing, spacing: spacing)
    }
}

struct MediaCell: View {
    let item: MediaItem
    let pixelSize: Int
    let gridID: UUID
    let isSelected: Bool
    /// iOS select mode: a tap toggles the cell instead of opening it.
    let isSelecting: Bool
    /// What the context menu acts on: this item, or the selection it belongs to.
    let menuItems: [MediaItem]
    let onOpen: () -> Void
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onEndSelection: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(Library.self) private var library
    @Environment(\.thumbnailNamespace) private var namespace
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var selectionOutline = Metrics.Library.Scaled.selectionOutline

    var body: some View {
        let isInViewer = appState.isViewerItem(item.id, inGrid: gridID)
        thumbnail
            .zoomTransitionSource(id: item.id, in: namespace)
            .overlay {
                // The viewer has taken the item out of its cell, as in Photos: the cell is
                // empty while the viewer shows the item. The zoom transition hides the cell
                // it opened from by itself, and goes on hiding it after the viewer has
                // paged elsewhere. From then on the grid takes over: the current item's
                // cell is covered (covered, not hidden: the transition will not zoom back
                // into a source it cannot see), and the cell left behind gets its picture
                // back as a copy laid over it. (With Reduce Motion the viewer fades in and
                // out over the grid, and nothing is emptied.)
                if isInViewer, appState.viewerHasPaged, !reduceMotion {
                    Rectangle().fill(.background)
                } else if appState.isLeftBehindByViewer(item.id, inGrid: gridID) {
                    thumbnail
                }
            }
            .overlay { highlight }
            .contentShape(.rect)
            .viewerCellFrameReporting(isActive: isInViewer) { frame, reporter in
                appState.reportViewerCell(frame: frame, for: item.id, reporter: reporter)
            }
            .cellGestures(isSelecting: isSelecting, onOpen: onOpen, onSelect: onSelect, onToggle: onToggle)
            #if os(macOS)
            .onHover { isHovering = $0 }
            #endif
            .cellContextMenu(item: item, menuItems: menuItems, library: library, onOpen: onOpen, onEndSelection: onEndSelection)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(isSelected ? [.isButton, .isImage, .isSelected] : [.isButton, .isImage])
            .accessibilityAction { isSelecting ? onToggle() : onOpen() }
    }

    private var thumbnail: some View {
        ThumbnailView(item: item, pixelSize: pixelSize)
            .overlay {
                if item.kind == .video { BottomScrim() }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .video { VideoBadge(duration: videoDuration) }
            }
    }

    @ViewBuilder
    private var highlight: some View {
        #if os(macOS)
        if isSelected {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: selectionOutline)
        } else if isHovering {
            Rectangle().fill(.white.quinary)
        }
        #else
        if isSelected {
            // As in Photos: the picture a little veiled, a blue checkmark in the corner.
            Rectangle().fill(.white.quaternary)
                .overlay(alignment: .bottomTrailing) { SelectionCheckmark() }
        }
        #endif
    }

    /// The trimmed length of a trimmed video (re-read after any edit is saved).
    private var videoDuration: TimeInterval? {
        _ = EditActivity.shared.revision
        return EditStore.shared.playbackDuration(of: item)
    }

    private var accessibilityLabel: String {
        let date = item.date.formatted(date: .long, time: .shortened)
        switch item.kind {
        case .photo:
            return String(localized: "Photo, \(item.filename), \(date)")
        case .video:
            if let duration = videoDuration {
                let length = Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
                return String(localized: "Video, \(length), \(item.filename), \(date)")
            }
            return String(localized: "Video, \(item.filename), \(date)")
        }
    }
}

/// The cell's long-press / right-click menu, in Photos' order: Share, Copy,
/// Duplicate, then where the item lives, then Delete in red. For a cell in a
/// selection of several items: Share, Copy, Duplicate and Delete for all of them.
///
/// Its own view, with only the items as input, so that the many updates a
/// scanning drive sends through the grid leave an open menu alone.
private struct MediaCellMenu: View, Equatable {
    let item: MediaItem
    let menuItems: [MediaItem]
    let onOpen: () -> Void
    let onEndSelection: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(Library.self) private var library

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.menuItems.map(\.id) == rhs.menuItems.map(\.id)
    }

    var body: some View {
        if menuItems.count > 1 {
            BulkActionMenuItems(items: menuItems, onDone: onEndSelection)
        } else {
            singleItemMenu
        }
    }

    @ViewBuilder
    private var singleItemMenu: some View {
        Section {
            ShareButton(item: item)
            CopyButton(item: item)
            DuplicateButton(item: item)
        }
        Section {
            Button("Open", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpen)
            Button("Show in Folder", systemImage: "folder") {
                let folder = item.folderPath
                appState.show(folder.isEmpty ? .source(item.sourceID) : .folder(sourceID: item.sourceID, path: folder))
            }
            #if os(macOS)
            if let url = library.url(for: item) {
                Button("Show in Finder", systemImage: "finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            #endif
        }
        Section {
            WriteAccessNote(sourceID: item.sourceID)
            DeleteButton(item: item)
        }
    }
}

#if os(iOS)
/// The selection mark: the system's filled checkmark circle in the accent colour, on a
/// white disc that shows as a ring around it.
struct SelectionCheckmark: View {
    @ScaledMetric(relativeTo: .body) private var inset = Metrics.Library.Scaled.badgeInset

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color.accentColor)
            .font(.body)
            .background(.white, in: .circle)
            .padding(inset)
            .accessibilityHidden(true)
    }
}
#endif

#if os(iOS)
/// The photo or video, uncropped, above the long-press menu.
private struct MediaCellMenuPreview: View {
    let item: MediaItem

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let aspect = item.pixelWidth.flatMap { width in item.pixelHeight.map { CGFloat(width) / CGFloat(max($0, 1)) } } ?? 1
        // The largest thumbnail at its own size (one image pixel per screen pixel); the system
        // shrinks the preview further if the screen needs it.
        let pixels = ThumbnailTier.all[ThumbnailTier.all.count - 1]
        let longSide = CGFloat(pixels) / displayScale
        let size = aspect >= 1
            ? CGSize(width: longSide, height: longSide / aspect)
            : CGSize(width: longSide * aspect, height: longSide)
        ThumbnailView(item: item, pixelSize: pixels)
            .frame(width: size.width, height: size.height)
            .onAppear { CellMenuPresence.menuDidOpen() }
            .onDisappear { CellMenuPresence.menuDidClose() }
    }
}
#endif

/// Whether a cell's context menu is open. While it is, grids hold back new
/// snapshots (see `GridModel.reload`): a scan inserting items would otherwise
/// move the pressed cell to another row, which rebuilds it under the menu and
/// takes its lifted preview away.
enum CellMenuPresence {
    private(set) static var isOpen = false

    static func menuDidOpen() {
        DebugHooks.trace("cell menu open")
        isOpen = true
    }

    static func menuDidClose() {
        DebugHooks.trace("cell menu close")
        isOpen = false
    }

    /// Suspends while a cell menu is open. Returns false if the task was cancelled meanwhile.
    static func waitUntilClosed() async -> Bool {
        while isOpen {
            try? await Task.sleep(for: Metrics.Library.Timing.menuClosedPoll)
            if Task.isCancelled { return false }
        }
        return !Task.isCancelled
    }
}

/// Duration (or a video glyph when the duration is unknown) in the cell corner.
struct VideoBadge: View {
    let duration: TimeInterval?

    @ScaledMetric(relativeTo: .caption2) private var inset = Metrics.Library.Scaled.badgeInset

    var body: some View {
        Group {
            if let duration {
                Text(Duration.seconds(duration.rounded()).formatted(.time(pattern: duration >= Self.hour ? .hourMinuteSecond : .minuteSecond)))
                    .monospacedDigit()
            } else {
                Image(systemName: "video.fill")
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(inset)
        .lineLimit(1)
    }

    private static let hour = Measurement(value: 1, unit: UnitDuration.hours).converted(to: .seconds).value
}

/// Darkens the lower half of a thumbnail, so white type over it (a video's length, the days
/// left) reads on a light photo.
struct BottomScrim: View {
    var body: some View {
        Rectangle()
            .fill(.black.tertiary)
            .mask(LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom))
            .allowsHitTesting(false)
    }
}

#if os(iOS)
private struct ViewerCellFrameReporter: View {
    let report: (CGRect?, UUID) -> Void
    @State private var id = UUID()

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in report(frame, id) }
                .onDisappear { report(nil, id) }
        }
    }
}
#endif

private extension View {
    /// iOS: tap opens, or in select mode toggles. macOS: click selects (the grid
    /// reads ⌘ and ⇧), double-click opens (like Photos).
    @ViewBuilder
    func cellGestures(
        isSelecting: Bool,
        onOpen: @escaping () -> Void,
        onSelect: @escaping () -> Void,
        onToggle: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        self
            .gesture(TapGesture(count: 2).onEnded { onOpen() })
            .simultaneousGesture(TapGesture().onEnded { onSelect() })
        #else
        self.onTapGesture { isSelecting ? onToggle() : onOpen() }
        #endif
    }

    /// While the viewer shows this cell's item, keeps it told where the cell is in the
    /// window, so a swiped-down photo can fly back into it (iOS).
    @ViewBuilder
    func viewerCellFrameReporting(isActive: Bool, report: @escaping (CGRect?, UUID) -> Void) -> some View {
        #if os(iOS)
        self.background {
            if isActive { ViewerCellFrameReporter(report: report) }
        }
        #else
        self
        #endif
    }

    /// iOS: the long-press menu lifts the whole photo, as Photos does. The preview
    /// is its own view (not the cell), so it stays put however much a scan
    /// rearranges the grid underneath, and its appearing and disappearing tell
    /// the grid when to hold still.
    @ViewBuilder
    func cellContextMenu(
        item: MediaItem,
        menuItems: [MediaItem],
        library: Library,
        onOpen: @escaping () -> Void,
        onEndSelection: @escaping () -> Void
    ) -> some View {
        #if os(iOS)
        self.contextMenu {
            MediaCellMenu(item: item, menuItems: menuItems, onOpen: onOpen, onEndSelection: onEndSelection)
        } preview: {
            // The preview is hosted apart from the window's views and inherits no environment.
            MediaCellMenuPreview(item: item)
                .environment(library)
        }
        #else
        self.contextMenu { MediaCellMenu(item: item, menuItems: menuItems, onOpen: onOpen, onEndSelection: onEndSelection) }
        #endif
    }

    /// Marks the cell as the origin of the viewer's zoom transition (iOS).
    @ViewBuilder
    func zoomTransitionSource(id: MediaItem.ID, in namespace: Namespace.ID?) -> some View {
        #if os(iOS)
        if let namespace {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
