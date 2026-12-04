import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Encoded thumbnails in the app's Caches directory, one sub-directory per
/// source (so removing a source can drop its thumbnails in one go).
///
/// File I/O and image coding run on `DriveIO.media`; the actor only guards the
/// bookkeeping (sizes for trimming, which sources are gone).
///
/// The directory holds pictures of the user's photos, so it is flagged as
/// excluded from backups even though Caches is not backed up today.
actor ThumbnailDiskCache {
    nonisolated let directory: URL
    nonisolated let byteLimit: Int64

    /// How much may be written before the directory is measured again.
    private let trimCheckInterval: Int64
    private var bytesWrittenSinceTrim: Int64 = 0
    private var hasTrimmedOnce = false
    private var trimTask: Task<Void, Never>?
    /// Sources whose thumbnails were removed for good; nothing may be written for them again.
    private var removedSources = Set<UUID>()

    init(directory: URL, byteLimit: Int64) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.trimCheckInterval = max(1 << 20, min(byteLimit / 16, 64 << 20))
    }

    nonisolated func fileURL(key: String, sourceID: UUID) -> URL {
        // Hashing gives fixed-length names with no path-hostile characters.
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory
            .appending(path: sourceID.uuidString, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
    }

    nonisolated func read(key: String, sourceID: UUID) async -> CGImage? {
        let url = fileURL(key: key, sourceID: sourceID)
        return await DriveIO.run(on: DriveIO.media) { _ in Self.readImage(at: url) }
    }

    private nonisolated static func readImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              )
        else { return nil }
        // LRU-ish: eviction goes by modification date, so refresh it on use —
        // but at most daily, to keep reads from turning into writes.
        if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           modified.timeIntervalSinceNow < -86_400 {
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path(percentEncoded: false))
        }
        return image
    }

    func store(_ image: CGImage, key: String, sourceID: UUID) async {
        guard !removedSources.contains(sourceID) else { return }
        let url = fileURL(key: key, sourceID: sourceID)
        let root = directory
        let written = await DriveIO.run(on: DriveIO.media) { _ in Self.write(image, to: url, cacheRoot: root) }
        // The source may have been removed while the file was being written
        // (actors are re-entrant across the await above). Either that removal
        // ran after our write and took the file with it, or it ran before and
        // is visible here — so deleting again leaves nothing behind in both orders.
        if removedSources.contains(sourceID) {
            await Self.removeContents(of: url.deletingLastPathComponent(), includingSelf: true)
            return
        }
        if let written { noteWritten(written) }
    }

    /// Returns the number of bytes written, nil on failure.
    private nonisolated static func write(_ image: CGImage, to url: URL, cacheRoot: URL) -> Int64? {
        // JPEG is fast and small, but would flatten transparency onto black.
        let opaque: Set<CGImageAlphaInfo> = [.none, .noneSkipFirst, .noneSkipLast]
        let type: UTType = opaque.contains(image.alphaInfo) ? .jpeg : .png
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        do {
            let folder = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Once per source folder is plenty; the flag covers everything below the root.
                var root = cacheRoot
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? root.setResourceValues(values)
            }
            try (data as Data).write(to: url, options: .atomic)
        } catch {
            return nil // cache writes are best effort
        }
        return Int64(data.length)
    }

    @concurrent
    nonisolated func totalSize() async -> Int64 {
        Self.files(in: directory).reduce(0) { $0 + $1.size }
    }

    func removeAll() async {
        await trimTask?.value
        bytesWrittenSinceTrim = 0
        await Self.removeContents(of: directory)
    }

    /// Permanent: later `store` calls for this source are ignored.
    func removeSource(_ id: UUID) async {
        removedSources.insert(id)
        await Self.removeContents(of: directory.appending(path: id.uuidString, directoryHint: .isDirectory), includingSelf: true)
    }

    /// Runs any pending trim to completion (deterministic tests / settings UI).
    func trimNow() async {
        await trimTask?.value
        await Self.trim(directory, toFit: byteLimit)
        bytesWrittenSinceTrim = 0
        hasTrimmedOnce = true
    }

    // MARK: Trimming

    private func noteWritten(_ bytes: Int64) {
        bytesWrittenSinceTrim += bytes
        // Measuring means listing the whole cache, so only do it once per
        // launch (to learn the starting size) and then every so many bytes.
        guard trimTask == nil, !hasTrimmedOnce || bytesWrittenSinceTrim >= trimCheckInterval else { return }
        hasTrimmedOnce = true
        bytesWrittenSinceTrim = 0
        let directory = directory, limit = byteLimit
        trimTask = Task.detached(priority: .background) { [weak self] in
            await Self.trim(directory, toFit: limit)
            await self?.trimFinished()
        }
    }

    private func trimFinished() {
        trimTask = nil
    }

    private struct CachedFile {
        let url: URL
        let size: Int64
        let modified: Date
    }

    @concurrent
    private nonisolated static func trim(_ directory: URL, toFit limit: Int64) async {
        var files = files(in: directory)
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        // Evict least-recently-used first, down to 80 % so we do not trim again right away.
        files.sort { $0.modified < $1.modified }
        let target = limit / 5 * 4
        for file in files {
            guard total > target else { break }
            if (try? FileManager.default.removeItem(at: file.url)) != nil { total -= file.size }
        }
    }

    @concurrent
    private nonisolated static func removeContents(of directory: URL, includingSelf: Bool = false) async {
        let manager = FileManager.default
        if includingSelf {
            try? manager.removeItem(at: directory)
        } else if let children = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for child in children { try? manager.removeItem(at: child) }
        }
    }

    private nonisolated static func files(in directory: URL) -> [CachedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return [] }
        var files: [CachedFile] = []
        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            files.append(CachedFile(url: url, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast))
        }
        return files
    }
}
