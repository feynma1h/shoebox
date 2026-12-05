import SwiftUI

/// The viewer being shown: the exact array the grid displayed when it was opened.
nonisolated struct ViewerSession: Identifiable, Sendable {
    let id = UUID()
    let items: [MediaItem]
}

/// Per-window UI state shared by the sidebar, browser pages and menu commands.
@Observable
final class AppState {
    var selection: SidebarItem? = .library
    /// Folders pushed on top of the sidebar selection in the detail column.
    var path: [FolderRef] = []
    var filter: MediaFilter = .all

    var isPickingFolder = false
    /// Where the folder picker opens (macOS volume suggestions).
    var pickerDirectory: URL?
    var errorMessage: String?
    var sourcePendingRemoval: MediaSource?
    var isShowingSettings = false

    private(set) var viewer: ViewerSession?
    var viewerCurrentID: MediaItem.ID = "" {
        didSet { viewerDidPage() }
    }

    /// The grid the viewer was opened from; only its cells answer for the current item.
    private(set) var viewerGridID: UUID?
    /// Window frames of the current item's cell in that grid, kept up to date by the cell.
    @ObservationIgnored private var viewerCells: [UUID: (id: MediaItem.ID, frame: CGRect)] = [:]

    var isViewerOpen: Bool { viewer != nil }

    /// Whether `id`, shown by the grid `gridID`, is the item the open viewer is showing.
    func isViewerItem(_ id: MediaItem.ID, inGrid gridID: UUID) -> Bool {
        viewer != nil && viewerCurrentID == id && (viewerGridID == nil || viewerGridID == gridID)
    }

    /// The item the viewer was opened on, and whether it has since moved to another.
    /// The zoom transition hides the cell it opened from for as long as the viewer is
    /// up, even after the viewer has paged elsewhere; the grid then covers that cell
    /// with a copy of its thumbnail and blanks the current item's cell on its own.
    @ObservationIgnored private var viewerOpenedID: MediaItem.ID = ""
    private(set) var viewerHasPaged = false
    /// The cell the viewer opened from and has since left, in `viewerGridID`'s grid. It
    /// outlives the viewer by a moment: the transition takes that long to stop hiding
    /// the cell, which would otherwise flash empty.
    private var leftBehindID: MediaItem.ID?
    @ObservationIgnored private var leftBehindExpiry: Task<Void, Never>?

    /// Whether the cell of `id` in the grid `gridID` is the one the viewer opened from
    /// and has since left (or, once the viewer has closed, was away from at some point).
    func isLeftBehindByViewer(_ id: MediaItem.ID, inGrid gridID: UUID) -> Bool {
        leftBehindID == id && (viewer == nil || viewerCurrentID != id) && (viewerGridID == nil || viewerGridID == gridID)
    }

    private func viewerDidPage() {
        guard viewer != nil, viewerCurrentID != viewerOpenedID else { return }
        viewerHasPaged = true
        leftBehindID = viewerOpenedID
    }

    /// - Parameter reporter: identifies the view doing the reporting. A cell that is
    ///   rebuilt can briefly report from two views, which come and go in no fixed order:
    ///   each is kept track of separately, so one leaving does not lose the other's frame.
    func reportViewerCell(frame: CGRect?, for id: MediaItem.ID, reporter: UUID) {
        DebugHooks.trace("cell report \(id.suffix(14)) \(String(describing: frame))")
        viewerCells[reporter] = frame.map { (id, $0) }
    }

    /// Where the viewer's current item sits in the grid, if its cell is laid out.
    var viewerCellFrame: CGRect? {
        viewerCells.values.first { $0.id == viewerCurrentID }?.frame
    }

    func presentFolderPicker(startingAt directory: URL? = nil) {
        pickerDirectory = directory
        isPickingFolder = true
    }

    func openViewer(items: [MediaItem], at id: MediaItem.ID, fromGrid gridID: UUID? = nil) {
        leftBehindExpiry?.cancel()
        leftBehindID = nil
        viewerOpenedID = id
        viewerHasPaged = false
        viewerCurrentID = id
        viewerGridID = gridID
        viewerCells = [:]
        viewer = ViewerSession(items: items)
        DebugHooks.trace("viewer open \(id)")
    }

    /// - Parameter animated: false takes the viewer off screen at once, for a viewer
    ///   that has already animated itself away.
    func closeViewer(animated: Bool = true) {
        DebugHooks.trace("viewer close animated=\(animated) wasOpen=\(viewer != nil) cell=\(String(describing: viewerCellFrame))")
        if viewer != nil, leftBehindID != nil {
            leftBehindExpiry?.cancel()
            leftBehindExpiry = Task {
                try? await Task.sleep(for: .milliseconds(1500))
                if !Task.isCancelled { leftBehindID = nil }
            }
        }
        if animated {
            viewer = nil
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { viewer = nil }
        }
    }

    /// Binding for presentation modifiers; only ever written with nil (dismissal).
    var viewerBinding: Binding<ViewerSession?> {
        Binding(get: { self.viewer }, set: { self.viewer = $0 })
    }

    func show(_ item: SidebarItem) {
        selection = item
        path = []
    }

    /// Rescans the selected drive, or every drive when the whole library is showing.
    func rescan(in library: Library) {
        switch selection {
        case .source(let id), .folder(let id, _):
            library.rescan(id)
        case .library, nil:
            for source in library.sources { library.rescan(source.id) }
        }
    }

    func addSource(at url: URL, to library: Library) async {
        do {
            let source = try await library.addSource(at: url)
            show(.source(source.id))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func remove(_ source: MediaSource, from library: Library) {
        switch selection {
        case .source(let id), .folder(let id, _):
            if id == source.id { show(.library) }
        case .library, nil:
            break
        }
        library.removeSource(source.id)
    }
}

extension FocusedValues {
    /// The focused window's state, for menu commands.
    @Entry var appState: AppState?
}
