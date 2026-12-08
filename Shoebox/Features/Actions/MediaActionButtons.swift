import SwiftUI

// Buttons for the actions on one photo or video, ready for a toolbar, a `Menu`
// or a context menu. Copy, Duplicate and Delete go through the nearest
// `.mediaActionsHost()`; without one they still work, but Delete then
// presents its own confirmation (which only works outside menus).
//
// None of them reads `Library.revision`, so a menu built from them stays
// still while a drive is being scanned.

/// The system share sheet with the original file.
struct ShareButton: View {
    let item: MediaItem

    @Environment(Library.self) private var library

    var body: some View {
        if let url = library.url(for: item) {
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } else {
            Button("Share", systemImage: "square.and.arrow.up") {}
                .disabled(true)
        }
    }
}

/// Puts the original on the pasteboard, for this device only.
struct CopyButton: View {
    let item: MediaItem

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") {
            if let actions {
                actions.copy(item)
            } else {
                Task { try? await library.copyToPasteboard(item) }
            }
        }
    }
}

/// Writes "Name copy.ext" next to the original.
struct DuplicateButton: View {
    let item: MediaItem

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library

    var body: some View {
        Button("Duplicate", systemImage: "plus.square.on.square") {
            if let actions {
                actions.duplicate(item)
            } else {
                Task { try? await library.duplicate(item) }
            }
        }
        .disabled(!library.writeAccess(for: item.sourceID).isAllowed)
    }
}

/// Delete, in red, after the Photos-style confirmation.
struct DeleteButton: View {
    let item: MediaItem

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library
    @State private var pending: MediaItem?

    var body: some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            if let actions {
                actions.requestDelete(item)
            } else {
                pending = item
            }
        }
        .disabled(!library.writeAccess(for: item.sourceID).isAllowed)
        .deleteConfirmation(item: $pending) { item in
            Task { try? await library.moveToRecentlyDeleted(item) }
        }
    }
}

/// Copy, Duplicate, a divider and Delete (red), for a `Menu` or context menu,
/// plus a note when the drive cannot be changed.
struct MediaActionMenuItems: View {
    let item: MediaItem

    var body: some View {
        CopyButton(item: item)
        DuplicateButton(item: item)
        Divider()
        WriteAccessNote(sourceID: item.sourceID)
        DeleteButton(item: item)
    }
}

/// In a menu: why Duplicate and Delete are unavailable on this drive, and,
/// for a drive added with read-only access, the way to allow changes.
/// Nothing when changes are allowed.
struct WriteAccessNote: View {
    let sourceID: UUID

    @Environment(Library.self) private var library
    @Environment(\.mediaActions) private var actions
    @Environment(\.requestWriteGrant) private var requestWriteGrant

    var body: some View {
        let access = library.writeAccess(for: sourceID)
        let name = library.sources.first { $0.id == sourceID }?.name ?? ""
        switch access {
        case .allowed, .unavailable:
            EmptyView()
        case .needsGrant:
            Button {
                if let actions {
                    actions.explainWriteAccess(for: sourceID)
                } else {
                    requestWriteGrant?(sourceID)
                }
            } label: {
                Label {
                    Text("Allow Changes…")
                    Text("Shoebox can only read “\(name)”")
                } icon: {
                    Image(systemName: "lock")
                }
            }
        case .readOnly:
            Button {
                actions?.explainWriteAccess(for: sourceID)
            } label: {
                Label {
                    Text("“\(name)” Is Read-Only")
                    Text("Duplicate and Delete are unavailable")
                } icon: {
                    Image(systemName: "lock")
                }
            }
        }
    }

    static func title(for access: WriteAccess, sourceName: String) -> String {
        switch access {
        case .needsGrant: String(localized: "Allow Changes to “\(sourceName)”?")
        case .readOnly: String(localized: "“\(sourceName)” Is Read-Only")
        case .allowed, .unavailable: String(localized: "“\(sourceName)” Isn’t Connected")
        }
    }

    static func explanation(for access: WriteAccess, sourceName: String) -> String {
        switch access {
        case .needsGrant:
            String(localized: "Shoebox can now duplicate and delete photos and videos. Deleted items stay in Recently Deleted on the drive for 30 days. To allow this, choose the folder “\(sourceName)” again. Until then Shoebox only reads it.")
        case .readOnly:
            String(localized: "Files on “\(sourceName)” can’t be changed: the drive or folder is read-only (for example a locked SD card). Shoebox can still show and share them.")
        case .allowed, .unavailable:
            String(localized: "Connect the drive to change its files.")
        }
    }
}
