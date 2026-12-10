import SwiftUI

// Small value types shared by the library UI. The module defaults to MainActor
// isolation, so plain data types are explicitly `nonisolated` + `Sendable`.

/// What the sidebar can select.
nonisolated enum SidebarItem: Hashable, Sendable {
    case library
    case source(UUID)
    case folder(sourceID: UUID, path: String)
    /// Items deleted from connected drives in the last 30 days.
    case recentlyDeleted
}

/// A folder on a source; `path` is relative to the source root ("" = the root).
nonisolated struct FolderRef: Hashable, Sendable {
    var sourceID: UUID
    var path: String

    var name: String { (path as NSString).lastPathComponent }
}

/// What one browser page shows.
nonisolated enum BrowseTarget: Hashable, Sendable {
    case library
    case folder(FolderRef)

    init(_ item: SidebarItem) {
        switch item {
        case .library, .recentlyDeleted: self = .library
        case .source(let id): self = .folder(FolderRef(sourceID: id, path: ""))
        case .folder(let id, let path): self = .folder(FolderRef(sourceID: id, path: path))
        }
    }

    var folder: FolderRef? {
        if case .folder(let ref) = self { ref } else { nil }
    }

    func scope(recursive: Bool) -> LibraryScope {
        switch self {
        case .library: .everything
        case .folder(let ref): .folder(sourceID: ref.sourceID, path: ref.path, recursive: recursive)
        }
    }
}

/// The views of the bottom pill, ordered like the Photos segmented control: Years and
/// Months show a card per year or month, All the grid of every item.
nonisolated enum GridGrouping: String, CaseIterable, Identifiable, Sendable {
    case years
    case months
    case all

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .years: "Years"
        case .months: "Months"
        case .all: "All"
        }
    }

    /// The next finer view: what tapping one of this view's cards opens.
    var finer: GridGrouping? {
        switch self {
        case .years: .months
        case .months: .all
        case .all: nil
        }
    }
}

/// Grid density. A level maps to a target cell width; the column count follows
/// from the available width, so one persisted level works on every device. The widths
/// grow by `Metrics.Library.Math.zoomStep` per level from the default level's cell, which
/// scales with the text size.
nonisolated enum GridZoom {
    static let storageKey = "grid.zoomLevel"
    static let defaultLevel = Metrics.Library.Math.zoomLevelsDenser
    static let maxLevel = defaultLevel + Metrics.Library.Math.zoomLevelsLarger

    static func clamp(_ level: Int) -> Int { min(max(level, 0), maxLevel) }

    /// Target cell width at `level`, given the default level's cell width.
    static func target(level: Int, defaultCell: CGFloat) -> CGFloat {
        defaultCell * pow(Metrics.Library.Math.zoomStep, CGFloat(clamp(level) - defaultLevel))
    }

    static func columns(forWidth width: CGFloat, level: Int, defaultCell: CGFloat) -> Int {
        max(1, Int((width / target(level: level, defaultCell: defaultCell)).rounded()))
    }
}

nonisolated enum ThumbnailTier {
    static let all = Metrics.Pixels.thumbnailTiers

    /// Pixel size to request for a square cell of `points`: points x display
    /// scale, rounded up to a cache-friendly tier.
    static func pixelSize(points: CGFloat, scale: CGFloat) -> Int {
        let pixels = points * scale
        return all.first { CGFloat($0) >= pixels } ?? all[all.count - 1]
    }
}

nonisolated enum StorageKeys {
    static let grouping = "grid.grouping"
    /// The Library page's order (default Oldest First, opening on the newest items).
    static let sort = "grid.sort"
    /// The order every folder page shares (default Newest First, opening at the top).
    static let folderSort = "folders.sort"
    static let includeSubfolders = "folders.includeSubfolders"

    static let defaultLibrarySort = MediaSort.oldestFirst
    static let defaultFolderSort = MediaSort.newestFirst

    /// Brings settings written by earlier builds up to date. Cheap; run before the
    /// browser reads them.
    static func migrate(_ defaults: UserDefaults = .standard) {
        // The Days view is gone (as in Photos); its grid is All.
        if defaults.string(forKey: grouping) == "days" {
            defaults.set(GridGrouping.all.rawValue, forKey: grouping)
        }
    }
}

extension EnvironmentValues {
    /// Namespace linking grid cells to the viewer's zoom transition (iOS).
    @Entry var thumbnailNamespace: Namespace.ID?
}

extension MediaSort {
    var title: LocalizedStringKey {
        switch self {
        case .oldestFirst: "Oldest First"
        case .newestFirst: "Newest First"
        case .recentlyModified: "Recently Modified"
        case .name: "Name"
        }
    }

    /// One-word label for the icon row at the top of the sort menu.
    var shortTitle: LocalizedStringKey {
        switch self {
        case .oldestFirst: "Oldest"
        case .newestFirst: "Newest"
        case .recentlyModified: "Modified"
        case .name: "Name"
        }
    }

    var systemImage: String {
        switch self {
        case .oldestFirst: "arrow.up"
        case .newestFirst: "arrow.down"
        case .recentlyModified: "clock"
        case .name: "textformat"
        }
    }

    /// Whether the Library page in this order opens at its end, on the newest items, like the
    /// Photos library. Folder pages always open at the top.
    var endsAtNewest: Bool { self == .oldestFirst }
}

extension MediaFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "All Items"
        case .photos: "Photos"
        case .videos: "Videos"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "photo.on.rectangle"
        case .photos: "photo"
        case .videos: "video"
        }
    }
}

extension Library {
    func source(_ id: UUID) -> MediaSource? { sources.first { $0.id == id } }

    /// Files found so far by running scans (of one source, or all); nil when nothing is scanning.
    func scanningFound(in sourceID: UUID? = nil) -> Int? {
        var total: Int?
        for source in sources where sourceID == nil || source.id == sourceID {
            if case .scanning(let found) = status(of: source.id) { total = (total ?? 0) + found }
        }
        return total
    }
}
