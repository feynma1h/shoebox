import SwiftUI

/// One page of the detail column: the whole library, a drive, or a folder.
struct MediaBrowserPage: View {
    let target: BrowseTarget

    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState
    @AppStorage(StorageKeys.grouping) private var grouping: GridGrouping = .all
    @AppStorage(StorageKeys.sort) private var sort: MediaSort = .oldestFirst
    @AppStorage(GridZoom.storageKey) private var zoomLevel = GridZoom.defaultLevel
    @AppStorage(StorageKeys.includeSubfolders) private var includeSubfolders = false
    @State private var model = GridModel()
    @State private var folders: [FolderNode] = []
    @State private var searchText = ""
    @State private var contentWidth: CGFloat = 0

    private struct LoadKey: Hashable {
        var revision: Int
        var query: GridQuery
        var status: SourceStatus?
    }

    private var query: GridQuery {
        GridQuery(
            scope: target.scope(recursive: includeSubfolders),
            filter: appState.filter,
            sort: sort,
            grouping: grouping,
            search: searchText
        )
    }

    private var sourceStatus: SourceStatus? {
        target.folder.map { library.status(of: $0.sourceID) }
    }

    var body: some View {
        ZStack {
            // Measures the width available to the grid (inside the safe area).
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            content
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        #if os(iOS)
        .searchable(text: $searchText, prompt: "Search names and folders")
        .searchToolbarBehavior(.minimize)
        #else
        // The Mac viewer replaces the grid in place and puts its own controls in the window
        // toolbar, so the browser's title and search field step aside while it is open.
        // The field hangs off a background view so removing it leaves the grid untouched.
        .background {
            if !appState.isViewerOpen {
                Color.clear.searchable(text: $searchText, prompt: "Search names and folders")
            }
        }
        .toolbar(removing: appState.isViewerOpen ? .title : nil)
        #endif
        .toolbar {
            if showsBrowserToolbar {
                BrowserToolbar(
                    sort: $sort,
                    grouping: $grouping,
                    zoomLevel: $zoomLevel,
                    includeSubfolders: $includeSubfolders,
                    isFolder: target.folder != nil
                )
            }
        }
        .task(id: LoadKey(revision: library.revision, query: query, status: sourceStatus)) {
            await reload()
        }
    }

    /// The Mac viewer takes over the window toolbar. On iOS the viewer covers the page,
    /// and its swipe down reveals the grid as it was, bars included.
    private var showsBrowserToolbar: Bool {
        #if os(macOS)
        !appState.isViewerOpen
        #else
        true
        #endif
    }

    private func reload() async {
        if !searchText.isEmpty, model.snapshot.query?.search != searchText {
            // Debounce typing.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        if let folder = target.folder {
            folders = library.subfolders(of: folder.sourceID, path: folder.path)
        } else {
            folders = []
        }
        await model.reload(from: library, query: query)
    }

    // MARK: Content

    private var visibleFolders: [FolderNode] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return folders }
        return folders.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    @ViewBuilder
    private var content: some View {
        let folders = visibleFolders
        if let placeholder = placeholder(hasFolders: !folders.isEmpty) {
            BrowserPlaceholderView(placeholder: placeholder)
        } else if contentWidth > 0 {
            MediaGridView(
                snapshot: model.snapshot,
                folders: folders,
                width: contentWidth,
                startsAtNewest: target == .library && sort.endsAtNewest,
                zoomLevel: $zoomLevel,
                onOpenFolder: { appState.path.append(FolderRef(sourceID: $0.sourceID, path: $0.path)) }
            )
            .id(model.snapshot.resetToken)
        }
    }

    private func placeholder(hasFolders: Bool) -> BrowserPlaceholder? {
        if library.sources.isEmpty { return .welcome }
        if let folder = target.folder {
            guard let source = library.source(folder.sourceID) else { return .welcome }
            switch library.status(of: source.id) {
            case .disconnected: return .disconnected(name: source.name)
            case .failed(let message): return .failed(name: source.name, message: message)
            case .connected, .scanning: break
            }
        }
        guard model.isLoaded else { return .loading }
        guard model.snapshot.items.isEmpty, !hasFolders else { return nil }

        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .noSearchResults(searchText)
        }
        if let found = library.scanningFound(in: target.folder?.sourceID) {
            return .scanning(found: found)
        }
        if target == .library, library.sources.allSatisfy({ library.status(of: $0.id) == .disconnected }) {
            return .allDisconnected
        }
        if appState.filter != .all { return .noFilterResults(appState.filter) }
        return .empty
    }

    // MARK: Titles

    private var title: String {
        switch target {
        case .library:
            String(localized: "Library")
        case .folder(let ref):
            ref.path.isEmpty ? (library.source(ref.sourceID)?.name ?? String(localized: "Drive")) : ref.name
        }
    }

    private var subtitle: String {
        if let found = library.scanningFound(in: target.folder?.sourceID) {
            return String(localized: "Scanning… \(found) found")
        }
        guard model.isLoaded, !library.sources.isEmpty else { return "" }
        let count = model.snapshot.items.count
        switch appState.filter {
        case .all: return String(localized: "\(count) Items")
        case .photos: return String(localized: "\(count) Photos")
        case .videos: return String(localized: "\(count) Videos")
        }
    }
}
