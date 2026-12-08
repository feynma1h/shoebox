import SwiftUI

/// Photos and videos deleted from connected drives in the last 30 days, with
/// Recover and Delete Permanently. Each drive keeps its own Recently Deleted
/// folder, so a drive's items are listed only while it is connected.
struct RecentlyDeletedView: View {
    @Environment(Library.self) private var library
    @Environment(\.displayScale) private var displayScale
    @State private var chosen: DeletedMedia?
    @State private var pendingPermanentDeletion: [DeletedMedia] = []
    @State private var isConfirmingRecoverAll = false
    @State private var errorMessage: String?

    var body: some View {
        let items = library.recentlyDeletedItems
        Group {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("No Recently Deleted Items", systemImage: "trash")
                } description: {
                    Text("Photos and videos you delete stay here for 30 days, in a hidden folder on their drive. A drive’s items are shown while it is connected.")
                }
            } else {
                grid(items)
            }
        }
        .navigationTitle("Recently Deleted")
        #if os(macOS)
        .navigationSubtitle(subtitle(count: items.count))
        #else
        .toolbarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    // One menu rather than two buttons, so the title keeps its room on iPhone.
                    Menu("All Items", systemImage: "ellipsis") {
                        Button("Recover All", systemImage: "arrow.uturn.backward") { isConfirmingRecoverAll = true }
                        Button("Delete All", systemImage: "trash", role: .destructive) { pendingPermanentDeletion = items }
                    }
                }
            }
        }
        .task {
            for source in library.sources where library.status(of: source.id) != .disconnected {
                await library.refreshRecentlyDeleted(source.id)
            }
        }
        .confirmationDialog(
            chosen?.filename ?? "",
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible,
            presenting: chosen
        ) { item in
            Button("Recover") { recover([item]) }
            Button("Delete Permanently", role: .destructive) { pendingPermanentDeletion = [item] }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(daysText(item))
        }
        .confirmationDialog(
            permanentDeletionTitle,
            isPresented: Binding(get: { !pendingPermanentDeletion.isEmpty }, set: { if !$0 { pendingPermanentDeletion = [] } }),
            titleVisibility: .visible
        ) {
            let items = pendingPermanentDeletion
            Button(items.count == 1 ? "Delete Permanently" : "Delete \(items.count) Items Permanently", role: .destructive) {
                deletePermanently(items)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will be deleted from the drive. This can’t be undone.")
        }
        .confirmationDialog("Recover \(items.count) items?", isPresented: $isConfirmingRecoverAll, titleVisibility: .visible) {
            Button("Recover All") { recover(library.recentlyDeletedItems) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will be put back where they were on their drives.")
        }
        .alert(
            "Couldn’t Complete the Action",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private func grid(_ items: [DeletedMedia]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimumCell), spacing: GridMetrics.spacing)], spacing: GridMetrics.spacing) {
                ForEach(items) { item in
                    RecentlyDeletedCell(item: item, pixelSize: ThumbnailTier.pixelSize(points: Self.minimumCell * 1.5, scale: displayScale))
                        .onTapGesture { chosen = item }
                        .accessibilityAction { chosen = item }
                        .contextMenu {
                            Button("Recover", systemImage: "arrow.uturn.backward") { recover([item]) }
                            Divider()
                            Button("Delete Permanently", systemImage: "trash", role: .destructive) {
                                pendingPermanentDeletion = [item]
                            }
                        }
                }
            }
        }
    }

    private static var minimumCell: CGFloat {
        #if os(macOS)
        140
        #else
        100
        #endif
    }

    private var permanentDeletionTitle: String {
        pendingPermanentDeletion.count == 1
            ? String(localized: "Delete “\(pendingPermanentDeletion[0].filename)” permanently?")
            : String(localized: "Delete \(pendingPermanentDeletion.count) items permanently?")
    }

    private func subtitle(count: Int) -> String {
        count == 0 ? "" : String(localized: "\(count) Items")
    }

    private func daysText(_ item: DeletedMedia) -> String {
        let days = item.daysRemaining()
        let drive = library.sources.first { $0.id == item.sourceID }?.name ?? ""
        return String(localized: "From “\(item.originalPath)” on “\(drive)”. \(days) days left before it is deleted permanently.")
    }

    private func recover(_ items: [DeletedMedia]) {
        Task {
            for item in items {
                do {
                    try await library.recover(item)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
        }
    }

    private func deletePermanently(_ items: [DeletedMedia]) {
        Task {
            for item in items {
                do {
                    try await library.deletePermanently(item)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
        }
    }
}

/// A thumbnail with the days remaining, as in Photos' Recently Deleted.
private struct RecentlyDeletedCell: View {
    let item: DeletedMedia
    let pixelSize: Int

    var body: some View {
        ThumbnailView(item: item.item, pixelSize: pixelSize)
            .aspectRatio(1, contentMode: .fill)
            .overlay(alignment: .bottom) {
                Text(daysLabel)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 2, y: 0.5)
                    .padding(.bottom, 4)
            }
            .overlay(alignment: .bottomTrailing) {
                if item.item.kind == .video {
                    Image(systemName: "video.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 2, y: 0.5)
                        .padding(5)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.item.kind == .photo ? String(localized: "Photo") : String(localized: "Video")), \(item.filename), \(daysLabel)")
            .accessibilityAddTraits(.isButton)
    }

    private var daysLabel: String {
        let days = item.daysRemaining()
        return days == 1 ? String(localized: "1 day") : String(localized: "\(days) days")
    }
}
