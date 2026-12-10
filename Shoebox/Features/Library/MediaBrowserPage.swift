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
    /// The dates on screen, shown under the title in place of the item count once the
    /// grid has moved away from the end it opens at, as in Photos.
    @State private var visibleDates: String?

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
            // Photos shows no title over its Years and Months cards.
            if !selection.isSelecting, grouping == .all {
                ToolbarItem(placement: .topBarLeading) {
                    PageLargeTitle(title: title, subtitle: visibleDates ?? subtitle)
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
                        onVisibleItems: { visibleItemsChanged($0) }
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
                        onTopCard: { topItem.index = cards[$0].range.lowerBound }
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
        visibleDates = nil
        withAnimation(.smooth(duration: 0.4)) { storedGrouping = newGrouping }
    }

    // MARK: Dates on screen

    /// As in Photos: once the grid is away from the end it opens at, the subtitle gives the
    /// dates on screen ("21 Jul – 30 Aug 2026"), following the scrolling; back at that end
    /// it gives the item count again. The title never changes.
    private func visibleItemsChanged(_ visible: VisibleItems) {
        // A switch to Years or Months opens on what is in the middle of the screen.
        topItem.index = (visible.range.lowerBound + visible.range.upperBound) / 2
        let text = visible.isAtRest ? nil : VisibleDatesLabel.text(for: model.snapshot.items, in: visible.range, sort: sort)
        guard text != visibleDates else { return }
        // Cross-fades between the count and the dates; plain changes while scrolling.
        if (text == nil) != (visibleDates == nil) {
            withAnimation(.easeInOut(duration: 0.2)) { visibleDates = text }
        } else {
            visibleDates = text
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
/// Photos' page title: the name in large bold type over the item count, or over the
/// dates on screen once the grid has been scrolled away from where it opens.
private struct PageLargeTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.largeTitle.bold())
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
        .fixedSize()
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

/// The dates on screen, shown under the page title while the grid is scrolled.
nonisolated enum VisibleDatesLabel {
    /// "21 Jul – 30 Aug 2026", "3 – 9 Aug 2026", or "4 Aug 2026" when everything on screen
    /// is from one day, in the order's date (date taken, or modified). Nil in Name order.
    static func text(for items: [MediaItem], in range: ClosedRange<Int>, sort: MediaSort) -> String? {
        guard sort.groupsByDate, items.indices.contains(range.lowerBound), items.indices.contains(range.upperBound) else { return nil }
        let a = sort.sectionDate(of: items[range.lowerBound])
        let b = sort.sectionDate(of: items[range.upperBound])
        let (start, end) = a <= b ? (a, b) : (b, a)
        let calendar = Calendar.current
        if calendar.isDate(start, inSameDayAs: end) {
            return start.formatted(.dateTime.day().month(.abbreviated).year())
        }
        return (start..<end).formatted(.interval.day().month(.abbreviated).year())
    }
}
