import SwiftUI

/// One page of the detail column: the whole library, a drive, or a folder.
struct MediaBrowserPage: View {
    let target: BrowseTarget

    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState
    @AppStorage(StorageKeys.grouping) private var storedGrouping: GridGrouping = .all
    @AppStorage(StorageKeys.sort) private var librarySort: MediaSort = StorageKeys.defaultLibrarySort
    @AppStorage(StorageKeys.folderSort) private var folderSort: MediaSort = StorageKeys.defaultFolderSort
    @AppStorage(GridZoom.storageKey) private var zoomLevel = GridZoom.defaultLevel
    @AppStorage(StorageKeys.includeSubfolders) private var includeSubfolders = false
    @State private var model = GridModel()
    @State private var folders: [FolderNode] = []
    @State private var searchText = ""
    @State private var contentWidth: CGFloat = 0
    @State private var selection = GridSelection()
    /// The selection in grid order, refreshed when either changes.
    @State private var selectedItems: [MediaItem] = []
    /// Where the view showing now opens: a card or item index, and whether the view is
    /// one level finer than the last (a card was tapped) or coarser, for the transition.
    @State private var entry = ViewEntry()
    /// Index of the item at the top of the visible area, kept up to date while scrolling
    /// without redrawing the page (it is not observed).
    @State private var topItem = TopItemBox()
    /// The date of the top visible row, shown in place of the title while scrolling.
    @State private var scrollDate: String?
    @State private var showsScrollDate = false
    @State private var hideScrollDate: Task<Void, Never>?

    init(target: BrowseTarget) {
        self.target = target
        _ = Self.migration
    }

    private static let migration: Void = StorageKeys.migrate()

    /// The Library page keeps its own order; every folder page shares another.
    private var sortBinding: Binding<MediaSort> {
        target == .library ? $librarySort : $folderSort
    }

    private var sort: MediaSort { target == .library ? librarySort : folderSort }

    /// Years and Months need a chronological order; with any other the page shows All.
    private var grouping: GridGrouping { sort.groupsByDate ? storedGrouping : .all }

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
        .navigationTitle(selection.isSelecting ? BulkActionText.selectionTitle(selectedItems) : title)
        .navigationSubtitle(selection.isSelecting ? "" : subtitle)
        #if os(iOS)
        // Photos keeps a large title at the top left, with the item count under it, even
        // while the grid is scrolled (a system large title would collapse, and the grid
        // opens scrolled to the newest items). It is drawn in the bar's leading spot; the
        // centred system title only shows in select mode ("3 Photos Selected").
        .toolbarTitleDisplayMode(.inline)
        .toolbar(removing: selection.isSelecting ? nil : .title)
        .toolbar {
            if !selection.isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    PageLargeTitle(title: title, subtitle: subtitle, date: showsScrollDate ? scrollDate : nil)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .navigationBarBackButtonHidden(selection.isSelecting)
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
                    sort: sortBinding,
                    grouping: Binding(get: { grouping }, set: { switchGrouping(to: $0) }),
                    zoomLevel: $zoomLevel,
                    includeSubfolders: $includeSubfolders,
                    selection: $selection,
                    selectedItems: selectedItems,
                    allItems: model.snapshot.items,
                    isFolder: target.folder != nil
                )
            }
        }
        .onChange(of: selection) { refreshSelectedItems() }
        .selectionPublishing(isActive: isTopPage, items: selectedItems) {
            selection.selectAll(model.snapshot.items)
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
            let rule = FolderCoverRule(sort: folderSort, includesSubfolders: includeSubfolders)
            folders = library.subfolders(of: folder.sourceID, path: folder.path, covers: rule)
        } else {
            folders = []
        }
        let token = model.snapshot.resetToken
        await model.reload(from: library, query: query)
        if model.snapshot.resetToken != token {
            // Another order, filter or search: the views open where they do by default.
            entry.index = nil
            topItem.index = nil
        }
        // Items that are gone (deleted, their drive disconnected, or hidden by a
        // filter or search) leave the selection; the rest stay selected.
        if selection.prune(keeping: model.snapshot.items) == false { refreshSelectedItems() }
    }

    private func refreshSelectedItems() {
        let items = selection.selectedItems(in: model.snapshot.items)
        if items.map(\.id) != selectedItems.map(\.id) { selectedItems = items }
    }

    /// The page on top of the navigation stack, the one the menu commands act on.
    private var isTopPage: Bool {
        appState.path.last.map { BrowseTarget.folder($0) == target } ?? true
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
            ZStack {
                switch grouping {
                case .all:
                    MediaGridView(
                        snapshot: model.snapshot,
                        folders: folders,
                        width: contentWidth,
                        startsAtNewest: startsAtNewest,
                        zoomLevel: $zoomLevel,
                        selection: $selection,
                        selectedItems: selectedItems,
                        onOpenFolder: openFolder,
                        initialItem: entry.grouping == .all ? entry.index : nil,
                        onTopItem: { scrolled(toItem: $0) },
                        onScrollPhase: scrollPhaseChanged
                    )
                    .id(ViewKey(grouping: .all, reset: model.snapshot.resetToken))
                    .transition(entry.transition)
                case .years, .months:
                    let cards = model.snapshot.cards(for: grouping)
                    DateCardsView(
                        grouping: grouping,
                        cards: cards,
                        items: model.snapshot.items,
                        folders: folders,
                        width: contentWidth,
                        startsAtNewest: startsAtNewest,
                        initialCard: entry.grouping == grouping ? entry.index : nil,
                        onOpenFolder: openFolder,
                        onOpen: { openCard($0) },
                        onTopCard: { scrolled(toItem: cards[$0].range.lowerBound) },
                        onScrollPhase: scrollPhaseChanged
                    )
                    .id(ViewKey(grouping: grouping, reset: model.snapshot.resetToken))
                    .transition(entry.transition)
                }
            }
        }
    }

    private var startsAtNewest: Bool { target == .library && sort.endsAtNewest }

    private func openFolder(_ folder: FolderNode) {
        appState.path.append(FolderRef(sourceID: folder.sourceID, path: folder.path))
    }

    // MARK: Years, Months and All

    private struct ViewKey: Hashable {
        var grouping: GridGrouping
        var reset: Int
    }

    /// Tapping a year opens Months at that year; tapping a month opens All at that month.
    private func openCard(_ card: DateCard) {
        guard let finer = grouping.finer else { return }
        show(finer, at: card.range.lowerBound)
    }

    /// The pill: the new view opens where the user was in the old one.
    private func switchGrouping(to newValue: GridGrouping) {
        guard newValue != grouping else { return }
        show(newValue, at: topItem.index)
    }

    /// Shows `grouping`, scrolled to the card (or row) holding item `item`.
    private func show(_ newGrouping: GridGrouping, at item: Int?) {
        let order = GridGrouping.allCases
        let isFiner = (order.firstIndex(of: newGrouping) ?? 0) > (order.firstIndex(of: grouping) ?? 0)
        var index: Int?
        if let item {
            index = newGrouping == .all ? item : GridSnapshot.cardIndex(containing: item, in: model.snapshot.cards(for: newGrouping))
        }
        entry = ViewEntry(grouping: newGrouping, index: index, isFiner: isFiner)
        if let item { topItem.index = item }
        showsScrollDate = false
        withAnimation(.smooth(duration: 0.4)) { storedGrouping = newGrouping }
    }

    // MARK: Date while scrolling

    private func scrolled(toItem index: Int) {
        topItem.index = index
        let label = ScrollDateLabel.text(
            for: model.snapshot.items, at: index, sort: sort, grouping: grouping, zoomLevel: zoomLevel
        )
        if label != scrollDate { scrollDate = label }
    }

    /// As in Photos: the date replaces the title as soon as the user scrolls, stays a
    /// moment after the scrolling stops, then the title comes back, cross-fading each way.
    private func scrollPhaseChanged(_ isScrolling: Bool) {
        hideScrollDate?.cancel()
        if isScrolling {
            guard !showsScrollDate else { return }
            withAnimation(.easeInOut(duration: ScrollDateLabel.fade)) { showsScrollDate = true }
        } else if showsScrollDate {
            hideScrollDate = Task {
                try? await Task.sleep(for: ScrollDateLabel.hold)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: ScrollDateLabel.fade)) { showsScrollDate = false }
            }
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
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return BrowserSubtitle.text(
            itemCount: model.snapshot.items.count,
            filter: appState.filter,
            folders: visibleFolders,
            // A folder's count is unfiltered and ignores the search: shown only when
            // nothing narrows the page, so it never sits next to filtered numbers.
            showsFolderContents: appState.filter == .all && !searching
        )
    }
}

/// The page subtitle: what the page really holds, items and subfolders.
nonisolated enum BrowserSubtitle {
    /// - "40 Items", "12 Photos", "3 Videos" for a page without subfolders;
    /// - "40 Items · 3 Folders" for items and subfolders;
    /// - "3 Folders · 128 Items" for subfolders only, the items being everything
    ///   inside them (when `showsFolderContents`), else just "3 Folders".
    static func text(itemCount: Int, filter: MediaFilter, folders: [FolderNode], showsFolderContents: Bool) -> String {
        let folderCount = folders.count
        guard folderCount > 0 else { return items(itemCount, filter: filter) }
        let foldersText = inflected("^[\(folderCount) Folder](inflect: true)")
        if itemCount > 0 {
            return "\(items(itemCount, filter: filter)) · \(foldersText)"
        }
        let inside = folders.reduce(0) { $0 + $1.itemCount }
        guard showsFolderContents, inside > 0 else { return foldersText }
        return "\(foldersText) · \(items(inside, filter: .all))"
    }

    private static func items(_ count: Int, filter: MediaFilter) -> String {
        switch filter {
        case .all: inflected("^[\(count) Item](inflect: true)")
        case .photos: inflected("^[\(count) Photo](inflect: true)")
        case .videos: inflected("^[\(count) Video](inflect: true)")
        }
    }

    /// Applies the `^[…](inflect: true)` grammar agreement ("1 Item", "2 Items").
    private static func inflected(_ value: String.LocalizationValue) -> String {
        String(AttributedString(localized: value).characters)
    }
}

private extension View {
    /// Tells the menu commands what the grid has selected and how to select all
    /// (macOS: Edit ▸ Copy, Select All, the Image menu).
    @ViewBuilder
    func selectionPublishing(isActive: Bool, items: [MediaItem], selectAll: @escaping () -> Void) -> some View {
        #if os(macOS)
        self
            .focusedSceneValue(\.selectedMediaItems, isActive ? items : nil)
            .focusedSceneValue(\.selectAllMedia, isActive ? SelectAllAction(perform: selectAll) : nil)
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Photos' page title: the name in large bold type over the item count; while the
/// user scrolls, the date of the top row in its place.
private struct PageLargeTitle: View {
    let title: String
    let subtitle: String
    /// Shown instead of the title and count while scrolling.
    let date: String?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var titleWidth: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.largeTitle.bold())
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
        .opacity(date == nil ? 1 : 0)
        // Drawn over the title, so a date wider than the name never pushes the bar's
        // buttons into an overflow menu; a long one shrinks a little instead.
        .overlay(alignment: .leading) {
            if let date {
                Text(date)
                    .font(.title.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: max(titleWidth, horizontalSizeClass == .compact ? 150 : 320), alignment: .leading)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
#endif

/// How the page's views change: where the new one opens, and which way it zooms.
struct ViewEntry {
    var grouping: GridGrouping?
    /// Card index in Years or Months, item index in All.
    var index: Int?
    var isFiner = true

    /// Tapping into a finer view zooms in (the new view grows into place); going back to
    /// a coarser one zooms out.
    var transition: AnyTransition {
        let small = AnyTransition.scale(scale: 0.88).combined(with: .opacity)
        let large = AnyTransition.scale(scale: 1.12).combined(with: .opacity)
        return isFiner ? .asymmetric(insertion: small, removal: large) : .asymmetric(insertion: large, removal: small)
    }
}

/// The top visible item, written on every scrolled row without redrawing anything.
final class TopItemBox {
    var index: Int?
}

/// The date shown in place of the page title while scrolling.
nonisolated enum ScrollDateLabel {
    /// How long the date stays after scrolling stops, and the cross-fade each way.
    static let hold: Duration = .milliseconds(1200)
    static let fade: Double = 0.25

    /// "14 Jun 2024" in All at the larger sizes, "June 2024" at the smallest (where a row
    /// spans days) and in Months, "2024" in Years. Nil in an order without dates (Name).
    static func text(for items: [MediaItem], at index: Int, sort: MediaSort, grouping: GridGrouping, zoomLevel: Int) -> String? {
        guard sort.groupsByDate, items.indices.contains(index) else { return nil }
        let date = sort.sectionDate(of: items[index])
        switch grouping {
        case .years:
            return date.formatted(.dateTime.year())
        case .months:
            return date.formatted(.dateTime.month(.wide).year())
        case .all:
            return zoomLevel <= 1
                ? date.formatted(.dateTime.month(.wide).year())
                : date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }
}
