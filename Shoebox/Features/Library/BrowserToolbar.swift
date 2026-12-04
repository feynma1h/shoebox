import SwiftUI

/// Toolbar of a browser page: grouping control, view options, zoom.
struct BrowserToolbar: ToolbarContent {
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
            .help("Group photos by date")
        }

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
            optionsMenu
        }
    }

    private var groupingPlacement: ToolbarItemPlacement {
        #if os(iOS)
        horizontalSizeClass == .compact ? .bottomBar : .principal
        #else
        .principal
        #endif
    }

    private var optionsMenu: some View {
        @Bindable var appState = appState
        return Menu {
            Picker("Show", selection: $appState.filter) {
                ForEach(MediaFilter.allCases, id: \.self) { filter in
                    Label(filter.title, systemImage: filter.systemImage).tag(filter)
                }
            }
            .pickerStyle(.inline)

            if isFolder {
                Toggle("Include Subfolders", systemImage: "square.stack.3d.down.right", isOn: $includeSubfolders)
            }

            #if os(iOS)
            Section {
                Button("Zoom In", systemImage: "plus.magnifyingglass") { stepZoom(1) }
                    .disabled(zoomLevel >= GridZoom.maxLevel)
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { stepZoom(-1) }
                    .disabled(zoomLevel <= 0)
            }
            Section {
                Button("Add Drive or Folder", systemImage: "externaldrive.badge.plus") { appState.presentFolderPicker() }
                Button("Settings", systemImage: "gear") { appState.isShowingSettings = true }
            }
            #endif
        } label: {
            Label("View Options", systemImage: appState.filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter and view options")
    }

    private func stepZoom(_ delta: Int) {
        let level = GridZoom.clamp(zoomLevel + delta)
        guard level != zoomLevel else { return }
        withAnimation(.snappy(duration: 0.3)) { zoomLevel = level }
    }
}
