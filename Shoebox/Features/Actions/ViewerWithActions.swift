import SwiftUI

/// The viewer as the library presents it: `MediaViewerView` with Photos' actions in its
/// chrome (Share at the bottom left, Edit beside Info, Delete at the bottom right, and
/// Copy / Duplicate / Delete in the ⋯ menu), the share sheet and the editor.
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

    init(session: ViewerSession, currentID: Binding<MediaItem.ID>, onClose: @escaping () -> Void) {
        _currentID = currentID
        self.onClose = onClose
        _items = State(initialValue: session.items)
    }

    var body: some View {
        MediaViewerView(items: items, currentID: $currentID, actions: actions, onClose: onClose)
            .onChange(of: library.revision) { dropVanishedItems() }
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
            #else
            .sheet(item: $editing) { item in
                EditorView(item: item) { editing = nil }
                    .environment(library)
            }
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
        // The trash button asks in a pop-up that grows out of it, as Photos' does.
        var trash = delete
        trash.deletesWithPopUp = true
        return ViewerActions(leading: share, center: [edit], trailing: trash, menu: [copy, duplicate, delete])
        #else
        return ViewerActions(center: [edit])
        #endif
    }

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
