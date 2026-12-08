import Foundation

// Shared value types. The module defaults to MainActor isolation, so every
// plain data type here is explicitly `nonisolated` + `Sendable` to be usable
// from background scanning / decoding code.

nonisolated enum MediaKind: String, Codable, Sendable, CaseIterable {
    case photo
    case video
}

/// One photo or video file living on a user-chosen source (external drive / folder).
/// Identity is stable across launches: source id + path relative to the source root.
nonisolated struct MediaItem: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let sourceID: UUID
    /// Path relative to the source root, "/"-separated, no leading slash.
    let relativePath: String
    let kind: MediaKind
    var fileSize: Int64
    /// Best-known capture date (EXIF / movie metadata when known, else file creation or modification date).
    var date: Date
    var modificationDate: Date
    var pixelWidth: Int?
    var pixelHeight: Int?
    /// Seconds; videos only.
    var duration: TimeInterval?

    init(
        sourceID: UUID,
        relativePath: String,
        kind: MediaKind,
        fileSize: Int64,
        date: Date,
        modificationDate: Date,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        duration: TimeInterval? = nil
    ) {
        self.id = Self.makeID(sourceID: sourceID, relativePath: relativePath)
        self.sourceID = sourceID
        self.relativePath = relativePath
        self.kind = kind
        self.fileSize = fileSize
        self.date = date
        self.modificationDate = modificationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
    }

    static func makeID(sourceID: UUID, relativePath: String) -> String {
        "\(sourceID.uuidString)/\(relativePath)"
    }

    var filename: String { (relativePath as NSString).lastPathComponent }

    /// Containing folder relative to the source root; "" for the root itself.
    var folderPath: String { (relativePath as NSString).deletingLastPathComponent }
}

/// A folder (usually an external drive, or a folder on one) the user granted access to.
nonisolated struct MediaSource: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var name: String
    /// Security-scoped bookmark so access survives relaunch / reconnect.
    var bookmark: Data
    var dateAdded: Date
    /// Whether `bookmark` was made with read-write scope. Sources added by
    /// builds that only asked for read access decode as false: on macOS their
    /// bookmark cannot be used to change anything, and the folder has to be
    /// picked again before Duplicate or Delete can work.
    var hasWriteGrant: Bool
    /// The user has been asked once to grant write access (picking the folder again).
    var didAskForWriteGrant: Bool

    init(id: UUID, name: String, bookmark: Data, dateAdded: Date, hasWriteGrant: Bool = true, didAskForWriteGrant: Bool = false) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.dateAdded = dateAdded
        self.hasWriteGrant = hasWriteGrant
        self.didAskForWriteGrant = didAskForWriteGrant
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bookmark, dateAdded, hasWriteGrant, didAskForWriteGrant
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        bookmark = try container.decode(Data.self, forKey: .bookmark)
        dateAdded = try container.decode(Date.self, forKey: .dateAdded)
        hasWriteGrant = try container.decodeIfPresent(Bool.self, forKey: .hasWriteGrant) ?? false
        didAskForWriteGrant = try container.decodeIfPresent(Bool.self, forKey: .didAskForWriteGrant) ?? false
    }
}

/// Whether Shoebox may change files on a source (Duplicate, Delete, Recover).
nonisolated enum WriteAccess: Hashable, Sendable {
    case allowed
    /// The source was added with read-only access (by an earlier build); picking
    /// the folder again grants write access.
    case needsGrant
    /// The drive or folder itself cannot be written to (locked card, read-only file system).
    case readOnly
    /// The source is not connected.
    case unavailable

    var isAllowed: Bool { self == .allowed }
}

nonisolated enum SourceStatus: Hashable, Sendable {
    /// Reachable and fully indexed.
    case connected
    /// Reachable; indexing in progress. `found` = media files discovered so far.
    case scanning(found: Int)
    /// Drive unplugged / folder unreachable. Items stay hidden until it returns.
    case disconnected
    case failed(String)
}

nonisolated enum MediaFilter: String, CaseIterable, Sendable {
    case all
    case photos
    case videos
}

/// Order of a grid, and of the viewer opened from it.
nonisolated enum MediaSort: String, CaseIterable, Sendable {
    /// Date taken, ascending: the library's natural order, like the Photos timeline.
    case oldestFirst
    /// Date taken, descending.
    case newestFirst
    /// File modification date, most recently changed first.
    case recentlyModified
    /// File name, A to Z, with numbers in numeric order ("IMG_9" before "IMG_10").
    case name
}

nonisolated enum LibraryScope: Hashable, Sendable {
    /// Every item from every connected source.
    case everything
    case source(UUID)
    /// `path` is relative to the source root ("" = root). `recursive` includes subfolders.
    case folder(sourceID: UUID, path: String, recursive: Bool)
}

nonisolated struct FolderNode: Identifiable, Hashable, Sendable {
    let sourceID: UUID
    /// Relative to source root.
    let path: String
    /// Media count including all subfolders.
    let itemCount: Int
    /// The cover thumbnail's item: the first the folder's page shows (see `FolderCoverRule`).
    let cover: MediaItem?

    var id: String { "\(sourceID.uuidString)/\(path)" }
    var name: String { (path as NSString).lastPathComponent }
}

/// Extended metadata, loaded lazily for the info panel. Every field optional.
nonisolated struct MediaDetails: Sendable, Equatable {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var captureDate: Date?
    var cameraMake: String?
    var cameraModel: String?
    var lensModel: String?
    /// Millimetres.
    var focalLength: Double?
    /// f-number.
    var aperture: Double?
    /// Exposure time in seconds.
    var exposureTime: Double?
    var iso: Int?
    var latitude: Double?
    var longitude: Double?
    var colorProfile: String?
    var duration: TimeInterval?
    var videoCodec: String?
    var frameRate: Double?

    init() {}
}

/// A photo or video in a source's Recently Deleted folder.
nonisolated struct DeletedMedia: Identifiable, Hashable, Sendable {
    /// The entry's folder name inside Recently Deleted.
    let id: String
    let sourceID: UUID
    /// Where the file was, relative to the source root.
    let originalPath: String
    let deletionDate: Date
    /// The file where it is now (inside Recently Deleted), for thumbnails and Share.
    let item: MediaItem

    var filename: String { (originalPath as NSString).lastPathComponent }

    /// Days left before it is deleted for good, counted as Photos does: 30
    /// right after deleting, 1 on the last day.
    func daysRemaining(now: Date = .now, keptFor days: Int = RecentlyDeleted.retentionDays) -> Int {
        let expiry = deletionDate.addingTimeInterval(TimeInterval(days) * 86_400)
        return max(0, Int((expiry.timeIntervalSince(now) / 86_400).rounded(.up)))
    }
}

nonisolated enum RecentlyDeleted {
    /// Hidden folder at each source root. Moving a file in here is a rename on
    /// the same volume; the scanner never looks inside it.
    static let folderName = ".Shoebox Recently Deleted"
    static let retentionDays = 30
}
