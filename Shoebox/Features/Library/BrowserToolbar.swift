import SwiftUI

/// Toolbar of a browser page: grouping control, zoom, and the sort menu at the
/// top right, which (as in Photos) also carries the filter and view options.
struct BrowserToolbar: ToolbarContent {
    @Binding var sort: MediaSort
    @Binding var grouping: GridGrouping
    @Binding var zoomLevel: Int
    @Binding var includeSubfolders: Bool
    let isFolder: Bool

    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some ToolbarContent {
        ToolbarItem(placement: groupingPlacement) {
            Picker("Group By", selection: $grouping) {
                ForEach(GridGrouping.allCases) { grouping in
                    Text(grouping.title).tag(grouping)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            // Date sections need a chronological order.
            .disabled(!sort.groupsByDate)
            .help("Group photos by date")
        }
        // The segmented control draws its own capsule; the bar's glass behind it
        // would add a second outline around it.
        .sharedBackgroundVisibility(.hidden)

        #if os(iOS)
        if horizontalSizeClass == .compact {
            // iPhone: keep search within thumb reach, next to the grouping control.
            ToolbarSpacer(.flexible, placement: .bottomBar)
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
        }
        #endif

        #if os(macOS)
        ToolbarItem(placement: .primaryAction) {
            ControlGroup {
                Button("Zoom Out", systemImage: "minus") { stepZoom(-1) }
                    .disabled(zoomLevel <= 0)
                    .help("Show smaller thumbnails")
                Button("Zoom In", systemImage: "plus") { stepZoom(1) }
                    .disabled(zoomLevel >= GridZoom.maxLevel)
                    .help("Show larger thumbnails")
            }
        }
        #endif

        ToolbarItem(placement: .primaryAction) {
            sortMenu
        }
    }

    private var groupingPlacement: ToolbarItemPlacement {
        #if os(iOS)
        horizontalSizeClass == .compact ? .bottomBar : .principal
        #else
        .principal
        #endif
    }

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
            Section {
                Menu("View Options") {
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { stepZoom(1) }
                        .disabled(zoomLevel >= GridZoom.maxLevel)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { stepZoom(-1) }
                        .disabled(zoomLevel <= 0)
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
        withAnimation(.snappy(duration: 0.3)) { zoomLevel = level }
    }
}
