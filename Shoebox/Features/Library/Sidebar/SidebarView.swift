import SwiftUI

struct SidebarView: View {
    /// Whether the sidebar column shows; its toolbar items are only there while it does (a hidden
    /// column's items would fall into the bar's overflow menu).
    var isColumnShown = true
    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState
    #if os(macOS)
    @State private var volumeMonitor = MountedVolumeMonitor()
    #endif

    var body: some View {
        @Bindable var appState = appState
        List(selection: $appState.selection) {
            Section {
                Label("Library", systemImage: "photo.on.rectangle.angled")
                    .tag(SidebarItem.library)
                if !library.sources.isEmpty {
                    RecentlyDeletedSidebarRow()
                        .tag(SidebarItem.recentlyDeleted)
                }
            }
            Section("Drives") {
                ForEach(library.sources) { source in
                    SourceSidebarRow(source: source)
                }
                Button {
                    appState.presentFolderPicker()
                } label: {
                    Label("Add Drive or Folder…", systemImage: "plus.circle")
                }
                #if os(macOS)
                .buttonStyle(.borderless)
                #endif
            }
            #if os(macOS)
            AvailableVolumesSection(monitor: volumeMonitor)
            #endif
        }
        #if os(macOS)
        .task {
            // Keeps watching whether or not any volume is listed (and while the sidebar is collapsed).
            volumeMonitor.start()
        }
        .onChange(of: volumeMonitor.changeCount) {
            library.refreshAvailability()
        }
        #endif
        .navigationTitle("Shoebox")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gear") { appState.isShowingSettings = true }
            }
            #endif
            // The Mac has no + here: at the window's smallest the sidebar's part of the bar holds
            // only its own toggle, and the + would fall into the bar's overflow menu. The list's
            // own row and File ▸ Add Drive or Folder… (⌘O) do the same.
            #if os(iOS)
            if isColumnShown {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Drive or Folder", systemImage: "plus") { appState.presentFolderPicker() }
                        .help("Add a drive or folder to browse")
                }
            }
            #endif
        }
    }
}

/// "Recently Deleted", with how many items it holds on the connected drives.
struct RecentlyDeletedSidebarRow: View {
    @Environment(Library.self) private var library

    var body: some View {
        let count = library.recentlyDeletedItems.count
        Label {
            HStack {
                Text("Recently Deleted")
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count, format: .number)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: "trash")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recently Deleted")
        .accessibilityValue(count > 0 ? String(localized: "\(count) items") : "")
    }
}

/// A drive in the sidebar: name, live status, expandable into its folders.
struct SourceSidebarRow: View {
    let source: MediaSource

    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState
    @State private var isExpanded = false
    @State private var children: [FolderNode] = []
    @State private var itemCount: Int?

    private struct LoadKey: Hashable {
        var revision: Int
        var status: SourceStatus
    }

    var body: some View {
        let status = library.status(of: source.id)
        Group {
            if children.isEmpty {
                SourceLabel(source: source, status: status, itemCount: itemCount)
            } else {
                DisclosureGroup(isExpanded: $isExpanded) {
                    ForEach(children) { FolderSidebarRow(node: $0) }
                } label: {
                    SourceLabel(source: source, status: status, itemCount: itemCount)
                }
            }
        }
        .tag(SidebarItem.source(source.id))
        .contextMenu { actions }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "minus.circle", role: .destructive) { appState.sourcePendingRemoval = source }
            Button("Rescan", systemImage: "arrow.clockwise") { library.rescan(source.id) }
                .tint(.blue)
        }
        .task(id: LoadKey(revision: library.revision, status: status)) {
            children = library.subfolders(of: source.id, path: "")
            itemCount = status == .connected ? library.items(in: .source(source.id)).count : nil
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Rescan", systemImage: "arrow.clockwise") { library.rescan(source.id) }
        #if os(macOS)
        if let url = library.rootURL(of: source.id) {
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        #endif
        Divider()
        Button("Remove from Shoebox…", systemImage: "minus.circle", role: .destructive) {
            appState.sourcePendingRemoval = source
        }
    }
}

struct SourceLabel: View {
    let source: MediaSource
    let status: SourceStatus
    let itemCount: Int?

    var body: some View {
        Label {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.name)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                trailing
            }
        } icon: {
            Image(systemName: icon)
        }
        .opacity(status == .disconnected ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.name)
        .accessibilityValue(accessibilityStatus)
    }

    private var icon: String {
        switch status {
        case .connected, .scanning: "externaldrive"
        case .disconnected: "externaldrive.badge.xmark"
        case .failed: "externaldrive.badge.exclamationmark"
        }
    }

    private var detail: String? {
        switch status {
        case .scanning(let found): String(localized: "Scanning… \(found) found")
        case .disconnected: String(localized: "Not connected")
        case .failed(let message): message
        case .connected: nil
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch status {
        case .scanning:
            ProgressView().controlSize(.small)
        case .connected:
            if let itemCount {
                Text(itemCount, format: .number)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    // Never wraps: at large text sizes the name gives way instead.
                    .fixedSize()
            }
        case .disconnected, .failed:
            EmptyView()
        }
    }

    private var accessibilityStatus: String {
        switch status {
        case .connected: itemCount.map { String(localized: "\($0) items") } ?? String(localized: "Connected")
        case .scanning(let found): String(localized: "Scanning, \(found) found")
        case .disconnected: String(localized: "Not connected")
        case .failed(let message): message
        }
    }
}

/// A folder inside a drive; loads its own children when it appears.
struct FolderSidebarRow: View {
    let node: FolderNode

    @Environment(Library.self) private var library
    @State private var isExpanded = false
    @State private var children: [FolderNode] = []

    var body: some View {
        Group {
            if children.isEmpty {
                label
            } else {
                DisclosureGroup(isExpanded: $isExpanded) {
                    ForEach(children) { FolderSidebarRow(node: $0) }
                } label: {
                    label
                }
            }
        }
        .tag(SidebarItem.folder(sourceID: node.sourceID, path: node.path))
        .task(id: library.revision) {
            children = library.subfolders(of: node.sourceID, path: node.path)
        }
    }

    private var label: some View {
        Label {
            HStack {
                Text(node.name).lineLimit(1)
                Spacer(minLength: 0)
                Text(node.itemCount, format: .number)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "folder")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Folder \(node.name), \(node.itemCount) items")
    }
}
