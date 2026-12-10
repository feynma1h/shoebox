import SwiftUI

/// The viewer as the library presents it: `MediaViewerView` with Photos' actions in its
/// bars (Share at the bottom left, Edit beside Info, Delete at the bottom right, and
/// Copy / Duplicate in the ⋯ menu), the share sheet and the editor.
///
/// It also keeps the viewer's list honest: an item deleted, or whose drive is
/// disconnected, leaves the viewer (which moves to the nearest remaining item, or
/// closes when nothing is left).
///
/// Needs a `.mediaActionsHost()` above it (inside the full-screen cover on iOS).
struct ViewerWithActions: View {
    @Binding var currentID: MediaItem.ID
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @Environment(\.mediaActions) private var mediaActions
    @State private var items: [MediaItem]
    @State private var editing: MediaItem?
    #if os(iOS)
    @State private var sharing: SharedFile?
    #endif
    #if os(macOS)
    @State private var handoff = EditorHandoff()
    #endif

    init(session: ViewerSession, currentID: Binding<MediaItem.ID>, onClose: @escaping () -> Void) {
        _currentID = currentID
        self.onClose = onClose
        _items = State(initialValue: session.items)
    }

    var body: some View {
        content
            .onChange(of: library.revision) { dropVanishedItems() }
            #if DEBUG
            .task {
                guard EditorDebugLaunch.editsInViewer else { return }
                // After a moment, as a click on Edit would, so the opening can be watched.
                try? await Task.sleep(for: .seconds(EditorDebugLaunch.editInViewerDelay))
                editing = items.first { $0.id == currentID }
            }
            #endif
            #if os(iOS)
            .fullScreenCover(item: $editing) { item in
                EditorView(item: item) { editing = nil }
                    .environment(library)
            }
            .sheet(item: $sharing) { file in
                ShareSheet(url: file.url)
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            #endif
    }

    /// The viewer, or on the Mac the editor in its place (Photos for Mac edits in the window).
    /// Neither fades: the editor starts with the photo exactly where the viewer's page had it
    /// (`EditorHandoff`) and moves it to its place as the sidebar slides in; only the bars change.
    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        Group {
            if let item = editing {
                EditorView(item: item, placeholder: Self.picture(of: item, in: library),
                           handoffFrame: handoff.frames[item.id]) { editing = nil }
                .transition(.identity)
            } else {
                MediaViewerView(items: items, currentID: $currentID, actions: actions, onClose: onClose)
                    .transition(.identity)
            }
        }
        .environment(\.editorHandoff, handoff)
        #else
        MediaViewerView(items: items, currentID: $currentID, actions: actions, onClose: onClose)
        #endif
    }

    private var actions: ViewerActions {
        let library = library
        let mediaActions = mediaActions
        let canChange: (MediaItem) -> Bool = { library.writeAccess(for: $0.sourceID).isAllowed }
        let delete = ViewerAction(id: "delete", title: String(localized: "Delete"), systemImage: "trash",
                                  role: .destructive, isEnabled: canChange) { mediaActions?.requestDelete($0) }
        #if os(iOS)
        let share = ViewerAction(id: "share", title: String(localized: "Share"), systemImage: "square.and.arrow.up",
                                 isEnabled: { library.url(for: $0) != nil }) { item in
            if let url = library.url(for: item) { sharing = SharedFile(url: url) }
        }
        #endif
        let edit = ViewerAction(id: "edit", title: String(localized: "Edit"), systemImage: "slider.horizontal.3",
                                isEnabled: { library.url(for: $0) != nil }) { editing = $0 }
        let copy = ViewerAction(id: "copy", title: String(localized: "Copy"), systemImage: "doc.on.doc") {
            mediaActions?.copy($0)
        }
        let duplicate = ViewerAction(id: "duplicate", title: String(localized: "Duplicate"),
                                     systemImage: "plus.square.on.square", isEnabled: canChange) {
            mediaActions?.duplicate($0)
        }
        #if os(iOS)
        // The trash button asks in a confirmation that grows out of it, as Photos' does.
        var trash = delete
        trash.confirmsDeletion = true
        return ViewerActions(leading: share, center: [edit], trailing: trash, menu: [copy, duplicate])
        #else
        // A word, as Photos for Mac's Edit button is.
        var editAsText = edit
        editAsText.showsTitleOnly = true
        return ViewerActions(center: [editAsText])
        #endif
    }

    #if os(macOS)
    /// The largest decoded picture of `item` already in memory (edits applied), for the editor
    /// to show while it decodes its own.
    private static func picture(of item: MediaItem, in library: Library) -> CGImage? {
        Metrics.Pixels.thumbnailTiers.reversed().lazy.compactMap { library.cachedThumbnail(for: item, maxPixelSize: $0) }.first
    }
    #endif

    /// Takes out items that are no longer in the library (deleted) or whose drive is gone.
    private func dropVanishedItems() {
        let kept = items.filter { item in
            library.status(of: item.sourceID) != .disconnected && library.indexEntry(for: item) != nil
        }
        if kept.count != items.count { items = kept }
    }
}

#if os(iOS)
import UIKit

/// A file handed to the share sheet.
private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet for one file (Photos' bottom-left Share button).
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
