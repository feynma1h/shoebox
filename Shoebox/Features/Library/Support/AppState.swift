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
    var viewerCurrentID: MediaItem.ID = ""

    var isViewerOpen: Bool { viewer != nil }

    func presentFolderPicker(startingAt directory: URL? = nil) {
        pickerDirectory = directory
        isPickingFolder = true
    }

    func openViewer(items: [MediaItem], at id: MediaItem.ID) {
        viewerCurrentID = id
        viewer = ViewerSession(items: items)
    }

    func closeViewer() {
        viewer = nil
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
