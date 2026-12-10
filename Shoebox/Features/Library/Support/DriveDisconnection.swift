import SwiftUI

/// A short notice about a drive, shown over the browser: it went away while the user was
/// on it, or it came back and the place they were at can be reopened.
nonisolated struct DriveNotice: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case disconnected, reconnected }

    let id = UUID()
    let sourceID: UUID
    let name: String
    let kind: Kind
}

extension SidebarItem {
    /// The drive this sidebar item belongs to; nil for Library and Recently Deleted.
    var sourceID: UUID? {
        switch self {
        case .source(let id), .folder(let id, _): id
        case .library, .recentlyDeleted: nil
        }
    }
}

/// Where the user was on a drive when it went away.
nonisolated struct PlaceOnDrive: Sendable {
    let selection: SidebarItem
    let path: [FolderRef]
}

extension AppState {
    /// A drive went away. If the page on screen belongs to it, the browser goes back to
    /// the Library (or, on iPhone, pops just that drive's folders) and says so; where the
    /// user was is kept, to offer when the drive comes back. Pages of other drives stay.
    func driveDisconnected(_ id: UUID, name: String) {
        let selectionIsOnDrive = selection?.sourceID == id
        guard selectionIsOnDrive || path.contains(where: { $0.sourceID == id }) else { return }
        placesBeforeDisconnect[id] = PlaceOnDrive(selection: selection ?? .library, path: path)
        if selectionIsOnDrive {
            selection = .library
        } else {
            path = Array(path.prefix { $0.sourceID != id })
        }
        driveNotice = DriveNotice(sourceID: id, name: name, kind: .disconnected)
    }

    /// A drive came back. If the user was taken off it when it went away, offer the way back.
    func driveReconnected(_ id: UUID, name: String) {
        guard placesBeforeDisconnect[id] != nil else { return }
        driveNotice = DriveNotice(sourceID: id, name: name, kind: .reconnected)
    }

    /// Reopens the page the user was on when the drive `id` went away.
    func returnToPlace(on id: UUID) {
        guard let place = placesBeforeDisconnect.removeValue(forKey: id) else { return }
        driveNotice = nil
        if selection == place.selection {
            path = place.path
        } else {
            pendingPath = place.path
            selection = place.selection
        }
    }

    /// The path to apply after a selection change (normally none).
    func takePendingPath() -> [FolderRef] {
        defer { pendingPath = [] }
        return pendingPath
    }

    /// The drive was removed from Shoebox: nothing to go back to.
    func forgetPlace(on id: UUID) {
        placesBeforeDisconnect[id] = nil
        if driveNotice?.sourceID == id { driveNotice = nil }
    }
}

/// The notice itself: a glass capsule that goes away by itself (sooner for a disconnect,
/// later when it offers Return to Folder).
struct DriveNoticeBanner: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let notice = appState.driveNotice {
            HStack {
                Image(systemName: notice.kind == .disconnected ? "externaldrive.badge.xmark" : "externaldrive.badge.checkmark")
                    .foregroundStyle(notice.kind == .disconnected ? Color.secondary : Color.green)
                Text(message(for: notice))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if notice.kind == .reconnected {
                    // A button that looks like one: as bare text it read as a grey label on the
                    // Mac. A capsule inside the banner's capsule, at the system's size.
                    Button("Return to Folder") { appState.returnToPlace(on: notice.sourceID) }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            .padding()
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            .task(id: notice.id) {
                try? await Task.sleep(for: notice.kind == .disconnected ? Metrics.Library.Timing.disconnectedNotice : Metrics.Library.Timing.reconnectedNotice)
                guard !Task.isCancelled, appState.driveNotice?.id == notice.id else { return }
                withAnimation(.snappy) { appState.driveNotice = nil }
            }
            .onAppear {
                AccessibilityNotification.Announcement(message(for: notice)).post()
            }
        }
    }

    private func message(for notice: DriveNotice) -> String {
        switch notice.kind {
        case .disconnected: String(localized: "“\(notice.name)” was disconnected")
        case .reconnected: String(localized: "“\(notice.name)” is back")
        }
    }
}

extension View {
    /// Watches the drives for the browser: see `AppState.driveDisconnected(_:name:)`.
    func driveDisconnectionHandling(appState: AppState, library: Library) -> some View {
        let disconnected = Set(library.sources.filter { library.status(of: $0.id) == .disconnected }.map(\.id))
        let known = Set(library.sources.map(\.id))
        return self
            .onChange(of: disconnected) { old, new in
                for id in new.subtracting(old) {
                    if let source = library.sources.first(where: { $0.id == id }) {
                        withAnimation(.snappy) { appState.driveDisconnected(id, name: source.name) }
                    }
                }
                for id in old.subtracting(new) {
                    if let source = library.sources.first(where: { $0.id == id }) {
                        withAnimation(.snappy) { appState.driveReconnected(id, name: source.name) }
                    }
                }
            }
            .onChange(of: known) { old, new in
                for id in old.subtracting(new) { appState.forgetPlace(on: id) }
            }
    }
}
