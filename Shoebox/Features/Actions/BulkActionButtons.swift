import SwiftUI

// Share, Copy, Duplicate and Delete for several photos and videos at once (a
// grid selection), for toolbars, `Menu`s and context menus. Like the single-item
// buttons, they go through the nearest `.mediaActionsHost()`.

/// Several items waiting for the user to confirm their deletion.
struct BulkDeletion: Identifiable {
    let id = UUID()
    let items: [MediaItem]
    let onConfirm: () -> Void
}

/// One share sheet with every original file.
struct BulkShareButton: View {
    let items: [MediaItem]

    @Environment(Library.self) private var library

    var body: some View {
        let urls = items.compactMap { library.url(for: $0) }
        if urls.isEmpty {
            Button("Share", systemImage: "square.and.arrow.up") {}
                .disabled(true)
        } else {
            ShareLink(items: urls) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// Every original on the pasteboard, this device only.
struct BulkCopyButton: View {
    let items: [MediaItem]

    @Environment(\.mediaActions) private var actions

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") { actions?.copy(items) }
            .disabled(items.isEmpty || actions == nil)
    }
}

/// A copy of each item next to its original.
struct BulkDuplicateButton: View {
    let items: [MediaItem]
    /// Runs once the duplicates are on their way (the grid ends its selection).
    var onDone: () -> Void = {}

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library

    var body: some View {
        Button("Duplicate", systemImage: "plus.square.on.square") {
            actions?.duplicate(items)
            onDone()
        }
        .disabled(!library.canChange(items) || actions == nil)
    }
}

/// "Delete 12 Photos", in red, after the Photos-style confirmation.
struct BulkDeleteButton: View {
    let items: [MediaItem]
    /// Runs when the user confirms (the grid leaves select mode).
    var onConfirm: () -> Void = {}
    /// A toolbar shows only the trash; a menu says what will be deleted.
    var showsCount = true

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library

    var body: some View {
        Button(role: .destructive) {
            actions?.requestDelete(items, onConfirm: onConfirm)
        } label: {
            Label(showsCount ? BulkActionText.deleteButton(items) : String(localized: "Delete"), systemImage: "trash")
        }
        .disabled(!library.canChange(items) || actions == nil)
    }
}

/// Share, Copy, Duplicate, then any drive that cannot be changed, then Delete:
/// the context menu of a selected cell.
struct BulkActionMenuItems: View {
    let items: [MediaItem]
    var onDone: () -> Void = {}

    var body: some View {
        Section {
            BulkShareButton(items: items)
            BulkCopyButton(items: items)
            BulkDuplicateButton(items: items, onDone: onDone)
        }
        Section {
            WriteAccessNotes(items: items)
            BulkDeleteButton(items: items, onConfirm: onDone)
        }
    }
}

/// A `WriteAccessNote` for each drive of `items` that Shoebox cannot change.
struct WriteAccessNotes: View {
    let items: [MediaItem]

    @Environment(Library.self) private var library

    var body: some View {
        ForEach(library.blockedSources(of: items), id: \.self) { sourceID in
            WriteAccessNote(sourceID: sourceID)
        }
    }
}

extension Library {
    /// Duplicate and Delete are possible for every one of `items` (and there is at least one).
    func canChange(_ items: [MediaItem]) -> Bool {
        !items.isEmpty && blockedSources(of: items).isEmpty
    }

    /// The drives of `items` that cannot be changed, in order of appearance.
    func blockedSources(of items: [MediaItem]) -> [UUID] {
        var seen: Set<UUID> = []
        var blocked: [UUID] = []
        for item in items where seen.insert(item.sourceID).inserted {
            if !writeAccess(for: item.sourceID).isAllowed { blocked.append(item.sourceID) }
        }
        return blocked
    }

    /// Names of the drives of `items`, in order of appearance.
    func sourceNames(of items: [MediaItem]) -> [String] {
        var seen: Set<UUID> = []
        return items.compactMap { item in
            guard seen.insert(item.sourceID).inserted else { return nil }
            return sources.first { $0.id == item.sourceID }?.name
        }
    }
}

extension View {
    /// The Photos-style confirmation for deleting several items: "Delete 12 Photos".
    func bulkDeleteConfirmation(_ deletion: Binding<BulkDeletion?>, onDelete: @escaping (BulkDeletion) -> Void) -> some View {
        modifier(BulkDeleteConfirmation(deletion: deletion, onDelete: onDelete))
    }
}

private struct BulkDeleteConfirmation: ViewModifier {
    @Binding var deletion: BulkDeletion?
    let onDelete: (BulkDeletion) -> Void
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        content.confirmationDialog(
            deletion.map { BulkActionText.deleteTitle($0.items) } ?? "",
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            titleVisibility: titleVisibility,
            presenting: deletion
        ) { deletion in
            Button(BulkActionText.deleteButton(deletion.items), role: .destructive) { onDelete(deletion) }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text(BulkActionText.deleteMessage(deletion.items, drives: library.sourceNames(of: deletion.items)))
        }
    }

    /// iOS action sheets lead with the message, as Photos' does; Mac alerts need the title.
    private var titleVisibility: Visibility {
        #if os(macOS)
        .visible
        #else
        .hidden
        #endif
    }
}

/// The words for a selection and what is done to it, with "Photos" or "Videos"
/// when every item is one kind, as Photos says it.
nonisolated enum BulkActionText {
    enum Action: Sendable { case delete, duplicate }

    /// "Select Items", or "1 Photo Selected", "12 Videos Selected", "12 Items Selected".
    static func selectionTitle(_ items: [MediaItem]) -> String {
        guard !items.isEmpty else { return String(localized: "Select Items") }
        return String(localized: "\(noun(items)) Selected")
    }

    /// "12 Photos", "1 Video", "12 Items".
    static func noun(_ items: [MediaItem]) -> String {
        let count = items.count
        switch uniformKind(items) {
        case .photo: return inflected("^[\(count) Photo](inflect: true)")
        case .video: return inflected("^[\(count) Video](inflect: true)")
        case nil: return inflected("^[\(count) Item](inflect: true)")
        }
    }

    /// "Delete 12 Photos"; "Delete Photo" for one, as the single-item confirmation says.
    static func deleteButton(_ items: [MediaItem]) -> String {
        if items.count == 1 {
            return items[0].kind == .video ? String(localized: "Delete Video") : String(localized: "Delete Photo")
        }
        return String(localized: "Delete \(noun(items))")
    }

    static func deleteTitle(_ items: [MediaItem]) -> String {
        switch (items.count, uniformKind(items)) {
        case (1, .video): String(localized: "Are you sure you want to delete this video?")
        case (1, _): String(localized: "Are you sure you want to delete this photo?")
        case (_, .photo): String(localized: "Are you sure you want to delete these \(items.count) photos?")
        case (_, .video): String(localized: "Are you sure you want to delete these \(items.count) videos?")
        case (_, nil): String(localized: "Are you sure you want to delete these \(items.count) items?")
        }
    }

    /// "These 12 photos will be moved to Recently Deleted on “Card”. They will be
    /// deleted permanently after 30 days."
    static func deleteMessage(_ items: [MediaItem], drives: [String]) -> String {
        let where_ = drives.isEmpty
            ? String(localized: "the drive")
            : drives.map { "“\($0)”" }.formatted(.list(type: .and))
        switch (items.count, uniformKind(items)) {
        case (1, .video):
            return String(localized: "This video will be moved to Recently Deleted on \(where_). It will be deleted permanently after 30 days.")
        case (1, _):
            return String(localized: "This photo will be moved to Recently Deleted on \(where_). It will be deleted permanently after 30 days.")
        case (_, .photo):
            return String(localized: "These \(items.count) photos will be moved to Recently Deleted on \(where_). They will be deleted permanently after 30 days.")
        case (_, .video):
            return String(localized: "These \(items.count) videos will be moved to Recently Deleted on \(where_). They will be deleted permanently after 30 days.")
        case (_, nil):
            return String(localized: "These \(items.count) items will be moved to Recently Deleted on \(where_). They will be deleted permanently after 30 days.")
        }
    }

    /// "Couldn’t Delete 2 of 12 Items".
    static func failureTitle(action: Action, failed: Int, of total: Int) -> String {
        let items = inflected("^[\(total) Item](inflect: true)")
        return switch action {
        case .delete: String(localized: "Couldn’t Delete \(failed) of \(items)")
        case .duplicate: String(localized: "Couldn’t Duplicate \(failed) of \(items)")
        }
    }

    /// The reason, once if every failure had the same one, otherwise per file (the first few).
    static func failureMessage(_ failures: [BulkActionOutcome.Failure]) -> String {
        let reasons = failures.map(\.error.localizedDescription)
        if Set(reasons).count == 1, let reason = reasons.first { return reason }
        let shown = failures.prefix(Metrics.Viewer.Limits.failuresListed).map { "\($0.item.filename): \($0.error.localizedDescription)" }
        let more = failures.count - shown.count
        let lines = more > 0 ? shown + [String(localized: "and \(more) more")] : shown
        return lines.joined(separator: "\n")
    }

    private static func uniformKind(_ items: [MediaItem]) -> MediaKind? {
        guard let first = items.first?.kind else { return nil }
        return items.allSatisfy { $0.kind == first } ? first : nil
    }

    /// Applies the `^[…](inflect: true)` grammar agreement ("1 Photo", "2 Photos").
    private static func inflected(_ value: String.LocalizationValue) -> String {
        String(AttributedString(localized: value).characters)
    }
}
