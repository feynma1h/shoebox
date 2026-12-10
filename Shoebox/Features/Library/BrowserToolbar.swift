import SwiftUI

/// Toolbar of a browser page: grouping control, zoom, and the sort menu at the
/// top right, which (as in Photos) also carries the filter and view options.
/// On iPhone and iPad, Select at the top right turns it into Photos' select-mode
/// toolbar: the sort menu and ⋯ in one capsule at the top right with the system's close
/// button beside it; Share, the count and Delete at the bottom.
/// On the Mac a Share button shares the grid's selection.
struct BrowserToolbar: ToolbarContent {
    @Binding var sort: MediaSort
    @Binding var grouping: GridGrouping
    @Binding var zoomLevel: Int
    @Binding var includeSubfolders: Bool
    @Binding var selection: GridSelection
    let selectedItems: [MediaItem]
    let allItems: [MediaItem]
    let isFolder: Bool

    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some ToolbarContent {
        #if os(iOS)
        if selection.isSelecting {
            selectModeItems
        } else {
            browseItems
        }
        #else
        browseItems
        #endif
    }

    #if os(iOS)
    @ToolbarContentBuilder
    private var selectModeItems: some ToolbarContent {
        // The sort menu stays, sharing a capsule with ⋯; the system's close button leaves.
        ToolbarItemGroup(placement: .topBarTrailing) {
            sortMenu
            moreMenu
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) { selection.endSelecting() }
        }
        ToolbarItem(placement: .bottomBar) {
            BulkShareButton(items: selectedItems)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Text(BulkActionText.selectionTitle(selectedItems))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            BulkDeleteButton(items: selectedItems, onConfirm: { selection.endSelecting() }, showsCount: false)
        }
    }

    /// ⋯ in select mode: Copy, Duplicate, Select All or Deselect All, and write-access notes.
    private var moreMenu: some View {
        Menu {
            Section {
                BulkCopyButton(items: selectedItems)
                BulkDuplicateButton(items: selectedItems) { selection.endSelecting() }
            }
            Section {
                if !allItems.isEmpty, selectedItems.count == allItems.count {
                    Button("Deselect All", systemImage: "circle.dashed") { selection.clear() }
                } else {
                    Button("Select All", systemImage: "checkmark.circle") { selection.selectAll(allItems) }
                }
            }
            Section {
                WriteAccessNotes(items: selectedItems)
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }
    #endif

    @ToolbarContentBuilder
    private var browseItems: some ToolbarContent {
        #if os(iOS)
        // Photos centres the control in the bottom bar, between its neighbours.
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            // Our own control: the system one gives each segment only a narrow margin, with no
            // option to widen it (see GroupingSwitch). The bar's glass behind it is its track.
            GroupingSwitch(selection: $grouping, title: groupingTitle)
                .fixedSize(horizontal: true, vertical: false)
                // Years and Months need a chronological order.
                .disabled(!sort.groupsByDate)
                .help("Show years, months or all photos")
        }
        #else
        ToolbarItem(placement: .principal) {
            Picker("Group By", selection: $grouping) {
                ForEach(GridGrouping.allCases) { grouping in
                    Text(grouping.title).tag(grouping)
                }
            }
            .pickerStyle(.segmented)
            // Years and Months need a chronological order.
            .disabled(!sort.groupsByDate)
            .help("Show years, months or all photos")
        }
        // No .sharedBackgroundVisibility(.hidden): a macOS toolbar's segmented control draws no
        // track, so the bar's glass is its track, and the segments share the bar's width.
        #endif

        #if os(iOS)
        if horizontalSizeClass == .compact {
            // iPhone: keep search within thumb reach, next to the grouping control.
            ToolbarSpacer(.flexible, placement: .bottomBar)
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
        } else {
            ToolbarSpacer(.flexible, placement: .bottomBar)
        }
        #endif

        #if os(macOS)
        ToolbarItem(placement: .primaryAction) {
            BulkShareButton(items: selectedItems)
                .help("Share the selected photos and videos")
        }
        ToolbarItem(placement: .primaryAction) {
            ControlGroup {
                Button("Zoom Out", systemImage: "minus") { stepZoom(-1) }
                    .disabled(zoomLevel <= 0 || grouping != .all)
                    .help("Show smaller thumbnails")
                Button("Zoom In", systemImage: "plus") { stepZoom(1) }
                    .disabled(zoomLevel >= GridZoom.maxLevel || grouping != .all)
                    .help("Show larger thumbnails")
            }
        }
        #endif

        #if os(iOS)
        // Photos' order: the sort menu, then Select (search follows on iPad).
        ToolbarItem(placement: .topBarTrailing) {
            sortMenu
        }
        if grouping == .all {
            // Photos has no Select in Years and Months.
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { selection.beginSelecting() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .fixedSize()
                    .disabled(allItems.isEmpty)
                    // A pushed page starts with no items, so Select starts disabled; the
                    // prominent glass then kept its disabled look (a blank white capsule)
                    // after the items arrived. A new button when that changes draws it afresh.
                    .id(allItems.isEmpty)
            }
        }
        if horizontalSizeClass != .compact {
            // iPad: search in its own circle after Select, as in Photos.
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
        }
        #else
        ToolbarItem(placement: .primaryAction) {
            sortMenu
        }
        #endif
    }

    #if os(iOS)
    /// Photos calls the last one "All Photos" on iPad, where the bar has room, and "All" on iPhone.
    private func groupingTitle(_ grouping: GridGrouping) -> LocalizedStringKey {
        grouping == .all && horizontalSizeClass != .compact ? "All Photos" : grouping.title
    }
    #endif

    private var sortMenu: some View {
        @Bindable var appState = appState
        return Menu {
            // Same layout as the Photos menu: sort choices as a row of icons on top,
            // then the filter with checkmarks, then a View Options submenu.
            ControlGroup {
                ForEach(MediaSort.allCases, id: \.self) { option in
                    Toggle(isOn: Binding(get: { sort == option }, set: { if $0 { sort = option } })) {
                        Label(option.shortTitle, systemImage: option.systemImage)
                    }
                }
            }
            .controlGroupStyle(.menu)

            Section("Filter:") {
                ForEach(MediaFilter.allCases, id: \.self) { filter in
                    Toggle(isOn: Binding(get: { appState.filter == filter }, set: { if $0 { appState.filter = filter } })) {
                        Label(filter.title, systemImage: filter.systemImage)
                    }
                }
            }

            if isFolder {
                Section {
                    Toggle("Include Subfolders", systemImage: "square.stack.3d.down.right", isOn: $includeSubfolders)
                }
            }

            #if os(iOS)
            if grouping == .all {
                Section {
                Menu("View Options") {
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { stepZoom(1) }
                        .disabled(zoomLevel >= GridZoom.maxLevel)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { stepZoom(-1) }
                        .disabled(zoomLevel <= 0)
                }
                }
            }
            Section {
                Button("Add Drive or Folder", systemImage: "externaldrive.badge.plus") { appState.presentFolderPicker() }
                Button("Settings", systemImage: "gear") { appState.isShowingSettings = true }
            }
            #endif
        } label: {
            // Filled while a filter is hiding part of the page.
            Label("Sort and Filter", systemImage: appState.filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Sort, filter and view options")
    }

    private func stepZoom(_ delta: Int) {
        let level = GridZoom.clamp(zoomLevel + delta)
        guard level != zoomLevel else { return }
        withAnimation(.snappy) { zoomLevel = level }
    }
}
