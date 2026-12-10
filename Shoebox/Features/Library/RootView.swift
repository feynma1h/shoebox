import SwiftUI
import UniformTypeIdentifiers

/// Window root: sidebar + browser. Collapses to a stack on iPhone, opening on
/// the library grid with the sidebar one step back.
struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState()
    @State private var compactColumn = NavigationSplitViewColumn.detail
    /// Whether the sidebar shows. The Mac editor hides it while editing, as Photos for Mac does,
    /// and gives back whatever it was (see `librarySidebar`).
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @Namespace private var thumbnailNamespace

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            SidebarView()
        } detail: {
            DetailView()
                .environment(\.librarySidebar, $columnVisibility)
        }
        .mediaActionsHost()
        .environment(\.requestWriteGrant, WriteGrantRequest(owner: appState) { [appState, library] id in
            appState.presentWriteGrantPicker(for: id, in: library)
        })
        .environment(appState)
        .environment(\.thumbnailNamespace, thumbnailNamespace)
        .focusedSceneValue(\.appState, appState)
        .sourceManagement(appState: appState, library: library)
        .writeGrantPrompt(appState: appState, library: library)
        .viewerPresentation(appState: appState, library: library, namespace: thumbnailNamespace)
        #if os(iOS)
        .sheet(isPresented: $appState.isShowingSettings) {
            SettingsSheet()
        }
        #endif
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { library.refreshAvailability() }
        }
        .driveDisconnectionHandling(appState: appState, library: library)
        .onChange(of: appState.selection) {
            appState.path = appState.takePendingPath()
            // Picking another place in the sidebar leaves the viewer, as in Photos
            // (on the Mac it would otherwise stay over the new page).
            if appState.isViewerOpen { appState.closeViewer(animated: false) }
        }
        #if DEBUG
        // Test hook: SHOEBOX_DEBUG_OPEN=<filename fragment> opens the viewer on the
        // first matching item once the library has loaded (for scripted screenshots).
        .task {
            guard let fragment = ProcessInfo.processInfo.environment["SHOEBOX_DEBUG_OPEN"] else { return }
            try? await Task.sleep(for: .seconds(2))
            await library.waitUntilIdle()
            let items = library.items(in: .everything)
            if let item = items.first(where: { $0.relativePath.contains(fragment) }) {
                appState.openViewer(items: items, at: item.id)
            }
        }
        #endif
    }
}

/// Detail column: a stack of browser pages rooted at the sidebar selection.
/// On macOS the viewer replaces this content in place (like Photos); the
/// browser stays alive underneath so its scroll position survives.
struct DetailView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        #if os(macOS)
        ZStack(alignment: .bottom) {
            BrowserStack()
                .opacity(appState.isViewerOpen ? 0 : 1)
                .allowsHitTesting(!appState.isViewerOpen)
                .accessibilityHidden(appState.isViewerOpen)
            if let session = appState.viewer {
                @Bindable var appState = appState
                ViewerWithActions(session: session, currentID: $appState.viewerCurrentID) {
                    appState.closeViewer()
                }
                .id(session.id)
            }
            DriveNoticeBanner()
                .padding(.bottom)
        }
        #else
        // Each page shows the notice itself, so it sits clear of the page's bottom bar.
        BrowserStack()
        #endif
    }
}

struct BrowserStack: View {
    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        if library.sources.isEmpty {
            // First run: nothing to browse, search or group yet, so no browser chrome.
            BrowserPlaceholderView(placeholder: .welcome)
        } else if appState.selection == .recentlyDeleted {
            NavigationStack {
                RecentlyDeletedView()
                    .driveNoticeOverPage()
            }
        } else {
            let root = BrowseTarget(appState.selection ?? .library)
            NavigationStack(path: $appState.path) {
                MediaBrowserPage(target: root)
                    .id(root)
                    .driveNoticeOverPage()
                    .navigationDestination(for: FolderRef.self) { folder in
                        MediaBrowserPage(target: .folder(folder))
                            .driveNoticeOverPage()
                    }
            }
        }
    }
}

private extension View {
    /// iOS: the drive notice over a page, inside its safe area, so above its bottom bar.
    @ViewBuilder
    func driveNoticeOverPage() -> some View {
        #if os(iOS)
        overlay(alignment: .bottom) {
            DriveNoticeBanner().padding(.bottom)
        }
        #else
        self
        #endif
    }

    /// Folder picker, add errors and the remove confirmation.
    func sourceManagement(appState: AppState, library: Library) -> some View {
        @Bindable var appState = appState
        return self
            .fileImporter(isPresented: $appState.isPickingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    Task { await appState.pickedFolder(url, library: library) }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        appState.errorMessage = error.localizedDescription
                    }
                }
            }
            .fileDialogDefaultDirectory(appState.pickerDirectory)
            .fileDialogMessage(pickerMessage(appState: appState, library: library))
            .fileDialogConfirmationLabel(appState.folderPickerPurpose == .addSource ? "Add" : "Allow Changes")
            .alert(
                appState.folderPickerPurpose == .addSource ? "Couldn’t Add Folder" : "Couldn’t Allow Changes",
                isPresented: Binding(get: { appState.errorMessage != nil }, set: { if !$0 { appState.errorMessage = nil } }),
                presenting: appState.errorMessage
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .confirmationDialog(
                "Remove “\(appState.sourcePendingRemoval?.name ?? "")” from Shoebox?",
                isPresented: Binding(get: { appState.sourcePendingRemoval != nil }, set: { if !$0 { appState.sourcePendingRemoval = nil } }),
                titleVisibility: .visible,
                presenting: appState.sourcePendingRemoval
            ) { source in
                Button("Remove from Shoebox", role: .destructive) {
                    appState.remove(source, from: library)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Shoebox will forget this drive. Nothing on the drive is deleted or changed, and you can add it again at any time.")
            }
    }

    private func pickerMessage(appState: AppState, library: Library) -> String {
        switch appState.folderPickerPurpose {
        case .addSource:
            String(localized: "Choose a drive or folder of photos and videos.")
        case .grantWriteAccess(let id):
            String(localized: "Choose “\(library.sources.first { $0.id == id }?.name ?? "")” again to allow Shoebox to duplicate and delete files in it.")
        }
    }

    /// Once per drive: a drive added by a build that only asked for read access
    /// is offered the folder picker again, which grants write access.
    func writeGrantPrompt(appState: AppState, library: Library) -> some View {
        let waiting = library.sourcesAwaitingWriteGrantPrompt
        return self
            .onChange(of: waiting.map(\.id), initial: true) {
                if appState.writeGrantPrompt == nil, !appState.isPickingFolder { appState.writeGrantPrompt = waiting.first }
            }
            .alert(
                WriteAccessNote.title(for: .needsGrant, sourceName: appState.writeGrantPrompt?.name ?? ""),
                isPresented: Binding(get: { appState.writeGrantPrompt != nil }, set: { if !$0 { appState.writeGrantPrompt = nil } }),
                presenting: appState.writeGrantPrompt
            ) { source in
                Button("Choose Folder…") { appState.presentWriteGrantPicker(for: source.id, in: library) }
                Button("Not Now", role: .cancel) { library.markAskedForWriteGrant(source.id) }
            } message: { source in
                Text(WriteAccessNote.explanation(for: .needsGrant, sourceName: source.name))
            }
    }

    /// iOS / iPadOS: the viewer covers the screen, zooming out of the tapped cell.
    @ViewBuilder
    func viewerPresentation(appState: AppState, library: Library, namespace: Namespace.ID) -> some View {
        #if os(iOS)
        @Bindable var appState = appState
        self.fullScreenCover(item: appState.viewerBinding) { session in
            ViewerWithActions(session: session, currentID: $appState.viewerCurrentID) {
                appState.closeViewer()
            }
            // A full-screen cover is its own presentation context: its delete confirmation
            // and alerts must come from inside it.
            .mediaActionsHost()
            .environment(library)
            .environment(\.viewerDismissDestination, ViewerDismissDestination(
                cellFrame: { appState.viewerCellFrame },
                removeImmediately: { appState.closeViewer(animated: false) }
            ))
            // The viewer has its own swipe down; the system's pull-down (which shrinks the
            // whole viewer into a card) would run on top of it.
            .interactiveDismissDisabled()
            .navigationTransition(.zoom(sourceID: appState.viewerCurrentID, in: namespace))
        }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    /// The window's sidebar visibility, for views in the detail column that hide the sidebar
    /// for a while (the Mac editor). nil outside a `RootView`.
    @Entry var librarySidebar: Binding<NavigationSplitViewVisibility>? = nil
}
