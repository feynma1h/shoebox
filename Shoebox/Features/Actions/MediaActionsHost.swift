import SwiftUI

/// Runs Copy / Duplicate / Delete for the buttons below it and presents what
/// they need: the delete confirmation, errors, and the explanation of why a
/// drive cannot be changed.
///
/// Every presentation context applies its own host with `.mediaActionsHost()`
/// (the library window does; the iOS viewer, being a full-screen cover, needs
/// one inside the cover), so dialogs always come from the frontmost context.
@Observable
final class MediaActionController {
    /// Waiting for the user to confirm.
    fileprivate(set) var pendingDeletion: MediaItem?
    /// Several items waiting for the user to confirm their deletion.
    var pendingBulkDeletion: BulkDeletion?
    fileprivate var alert: MediaActionAlert?

    @ObservationIgnored fileprivate weak var library: Library?

    /// Shows the delete confirmation for `item`.
    func requestDelete(_ item: MediaItem) {
        pendingDeletion = item
    }

    /// Moves `item` to Recently Deleted without asking (⌘⌫ on the Mac, or after confirming).
    func delete(_ item: MediaItem) {
        run { library in try await library.moveToRecentlyDeleted(item) }
    }

    func copy(_ item: MediaItem) {
        run { library in try await library.copyToPasteboard(item) }
    }

    func duplicate(_ item: MediaItem) {
        run { library in try await library.duplicate(item) }
    }

    /// Runs a library action, turning a failure into an alert.
    func run(_ work: @escaping (Library) async throws -> Void) {
        guard let library else { return }
        Task {
            do {
                try await work(library)
            } catch {
                show(error)
            }
        }
    }

    fileprivate func show(_ error: any Error) {
        if case MediaActionError.notAllowed(_, let sourceID, _) = error {
            explainWriteAccess(for: sourceID)
        } else {
            alert = MediaActionAlert(title: String(localized: "Couldn’t Complete the Action"), message: error.localizedDescription)
        }
    }

    /// Explains why changes are not possible on `sourceID` and, when picking the
    /// folder again would fix it, offers to.
    func explainWriteAccess(for sourceID: UUID) {
        guard let library, let source = library.sources.first(where: { $0.id == sourceID }) else { return }
        let access = library.writeAccess(for: sourceID)
        alert = MediaActionAlert(
            title: WriteAccessNote.title(for: access, sourceName: source.name),
            message: WriteAccessNote.explanation(for: access, sourceName: source.name),
            grantSourceID: access == .needsGrant ? sourceID : nil
        )
    }
}

// MARK: Several items

extension MediaActionController {
    /// Shows the delete confirmation for `items` ("Delete 12 Photos"). One item
    /// gets the single-item confirmation. `onConfirm` runs as soon as the user
    /// confirms (the grid leaves select mode then, as Photos does).
    func requestDelete(_ items: [MediaItem], onConfirm: @escaping () -> Void = {}) {
        guard !items.isEmpty else { return }
        pendingBulkDeletion = BulkDeletion(items: items, onConfirm: onConfirm)
    }

    /// Moves `items` to Recently Deleted without asking (⌘⌫ on the Mac, or after confirming).
    func delete(_ items: [MediaItem]) {
        guard let library, !items.isEmpty else { return }
        Task {
            let outcome = await library.moveToRecentlyDeleted(items)
            report(outcome, action: .delete)
        }
    }

    func copy(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        run { library in try await library.copyToPasteboard(items) }
    }

    /// Duplicates each item in order; one alert sums up any failures.
    func duplicate(_ items: [MediaItem]) {
        guard let library, !items.isEmpty else { return }
        Task {
            let outcome = await library.duplicate(items)
            report(outcome, action: .duplicate)
        }
    }

    private func report(_ outcome: BulkActionOutcome, action: BulkActionText.Action) {
        guard !outcome.failures.isEmpty else { return }
        if outcome.failures.count == 1, outcome.attempted == 1 {
            show(outcome.failures[0].error)
            return
        }
        alert = MediaActionAlert(
            title: BulkActionText.failureTitle(action: action, failed: outcome.failures.count, of: outcome.attempted),
            message: BulkActionText.failureMessage(outcome.failures)
        )
    }
}

nonisolated struct MediaActionAlert: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var message: String
    /// Set when the alert offers to pick this source's folder again.
    var grantSourceID: UUID?
}

extension EnvironmentValues {
    /// The nearest `.mediaActionsHost()`'s controller.
    @Entry var mediaActions: MediaActionController?
    /// Asks the user to pick a source's folder again so it can be written to.
    /// Provided by the library window.
    @Entry var requestWriteGrant: WriteGrantRequest?
}

/// An action in the environment that compares by its owner, so views reading
/// it are not invalidated every time the owner's body runs.
struct WriteGrantRequest: Equatable {
    let owner: ObjectIdentifier
    let perform: (UUID) -> Void

    init(owner: AnyObject, perform: @escaping (UUID) -> Void) {
        self.owner = ObjectIdentifier(owner)
        self.perform = perform
    }

    func callAsFunction(_ sourceID: UUID) { perform(sourceID) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

extension FocusedValues {
    /// The focused window's action controller, for menu commands.
    @Entry var mediaActions: MediaActionController?
    /// What the grid has selected, in grid order (macOS), for menu commands.
    @Entry var selectedMediaItems: [MediaItem]?
    /// Selects everything in the grid (Edit ▸ Select All).
    @Entry var selectAllMedia: SelectAllAction?
}

struct SelectAllAction {
    let perform: () -> Void
    func callAsFunction() { perform() }
}

extension View {
    /// Hosts the media action buttons below it: see `MediaActionController`.
    func mediaActionsHost() -> some View {
        modifier(MediaActionsHost())
    }
}

private struct MediaActionsHost: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(\.requestWriteGrant) private var requestWriteGrant
    @State private var controller = MediaActionController()

    func body(content: Content) -> some View {
        content
            .environment(\.mediaActions, controller)
            .focusedSceneValue(\.mediaActions, controller)
            .onAppear { controller.library = library }
            .deleteConfirmation(item: Binding(get: { controller.pendingDeletion }, set: { controller.pendingDeletion = $0 })) { item in
                controller.delete(item)
            }
            .bulkDeleteConfirmation(Binding(get: { controller.pendingBulkDeletion }, set: { controller.pendingBulkDeletion = $0 })) { deletion in
                deletion.onConfirm()
                controller.delete(deletion.items)
            }
            .alert(
                controller.alert?.title ?? "",
                isPresented: Binding(get: { controller.alert != nil }, set: { if !$0 { controller.alert = nil } }),
                presenting: controller.alert
            ) { alert in
                if let sourceID = alert.grantSourceID, let requestWriteGrant {
                    Button("Choose Folder…") { requestWriteGrant(sourceID) }
                    Button("Not Now", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { alert in
                Text(alert.message)
            }
    }
}

extension View {
    /// The Photos-style delete confirmation: a red "Delete Photo" / "Delete Video" button.
    func deleteConfirmation(item: Binding<MediaItem?>, onDelete: @escaping (MediaItem) -> Void) -> some View {
        modifier(DeleteConfirmation(item: item, onDelete: onDelete))
    }
}

private struct DeleteConfirmation: ViewModifier {
    @Binding var item: MediaItem?
    let onDelete: (MediaItem) -> Void
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }),
            titleVisibility: titleVisibility,
            presenting: item
        ) { item in
            Button(item.kind == .photo ? "Delete Photo" : "Delete Video", role: .destructive) { onDelete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(message(for: item))
        }
    }

    private var title: String {
        item?.kind == .video
            ? String(localized: "Are you sure you want to delete this video?")
            : String(localized: "Are you sure you want to delete this photo?")
    }

    /// iOS action sheets lead with the message, as Photos' does; Mac alerts need the title.
    private var titleVisibility: Visibility {
        #if os(macOS)
        .visible
        #else
        .hidden
        #endif
    }

    private func message(for item: MediaItem) -> String {
        DeleteConfirmationText.message(for: item, library: library)
    }
}

/// The words of the single-item delete confirmation, shared by the SwiftUI dialog and
/// the viewer's trash button (`DeletePopUpButton`).
enum DeleteConfirmationText {
    static func button(for item: MediaItem) -> String {
        item.kind == .photo ? String(localized: "Delete Photo") : String(localized: "Delete Video")
    }

    static func message(for item: MediaItem, library: Library) -> String {
        let drive = library.sources.first { $0.id == item.sourceID }?.name ?? String(localized: "the drive")
        return item.kind == .photo
            ? String(localized: "This photo will be moved to Recently Deleted on “\(drive)”. It will be deleted permanently after 30 days.")
            : String(localized: "This video will be moved to Recently Deleted on “\(drive)”. It will be deleted permanently after 30 days.")
    }
}
