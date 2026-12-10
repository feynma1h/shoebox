import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

nonisolated struct ThumbnailRequest: Sendable {
    var itemID: String
    var sourceID: UUID
    var url: URL
    var kind: MediaKind
    var modificationDate: Date
    var maxPixelSize: Int
    /// The item's edit, rendered into the thumbnail; nil for unedited items.
    var edit: EditRecipe?

    init(item: MediaItem, url: URL, maxPixelSize: Int, edits: EditStore = .shared) {
        self.itemID = item.id
        self.sourceID = item.sourceID
        self.url = url
        self.kind = item.kind
        self.modificationDate = item.modificationDate
        self.maxPixelSize = maxPixelSize
        self.edit = edits.recipe(for: item)
    }

    /// Requested sizes are rounded up to a few tiers so slightly different cell
    /// sizes share cache entries. nil = larger than any tier (viewer-sized
    /// requests): rendered at the exact size and kept in memory only.
    var tier: Int? { Thumbnailer.tiers.first { $0 >= maxPixelSize } }

    var renderSize: Int { tier ?? maxPixelSize }

    /// Includes the modification date so an edited file never shows a stale thumbnail,
    /// and the edit's fingerprint so a new edit (or Revert) gets a fresh one.
    var cacheKey: String {
        let base = "\(itemID)|\(modificationDate.timeIntervalSinceReferenceDate.bitPattern)|\(renderSize)"
        return edit.map { "\(base)|edit-\($0.digest)" } ?? base
    }
}

/// Produces thumbnails off the main actor with bounded concurrency, request
/// de-duplication and a memory + disk cache.
actor Thumbnailer {
    nonisolated static let tiers = Metrics.Pixels.thumbnailTiers

    nonisolated struct Statistics: Sendable, Equatable {
        /// Thumbnails decoded from the original media file.
        var rendered = 0
        var diskHits = 0
    }

    private struct Job {
        let id: UInt64
        let task: Task<CGImage?, Never>
        var waiters: Int
    }

    private struct SlotWaiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    nonisolated let memory: ThumbnailMemoryCache
    nonisolated let disk: ThumbnailDiskCache

    private let maxConcurrent: Int
    private var running = 0
    private var slotWaiters: [SlotWaiter] = []
    private var jobs: [String: Job] = [:]
    private var nextID: UInt64 = 0
    /// Keys that failed to render although the file was readable (corrupt file,
    /// unsupported codec). Remembered so scrolling past them stays free.
    private var failedKeys = Set<String>()
    /// Sources whose thumbnails were deleted for good. A render that was
    /// already in flight when its source was removed must not be cached
    /// (source ids are never reused, so this only ever grows by a few UUIDs).
    private var removedSources = Set<UUID>()
    private(set) var statistics = Statistics()

    init(directory: URL, diskLimit: Int64, memoryLimit: Int? = nil, maxConcurrent: Int? = nil) {
        self.memory = ThumbnailMemoryCache(byteLimit: memoryLimit ?? ThumbnailMemoryCache.defaultByteLimit)
        self.disk = ThumbnailDiskCache(directory: directory, byteLimit: diskLimit)
        // Leave cores for scrolling and the UI; more than a handful of parallel
        // decodes only thrashes an external drive anyway.
        self.maxConcurrent = maxConcurrent ?? max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    func thumbnail(for request: ThumbnailRequest) async -> CGImage? {
        let key = request.cacheKey
        if let hit = memory.image(forKey: key) { return hit }
        guard !Task.isCancelled, !failedKeys.contains(key), !removedSources.contains(request.sourceID) else { return nil }

        let job: Job
        if var existing = jobs[key] {
            existing.waiters += 1
            jobs[key] = existing
            job = existing
        } else {
            nextID += 1
            let id = nextID
            job = Job(id: id, task: Task { await self.produce(request, key: key, jobID: id) }, waiters: 1)
            jobs[key] = job
        }
        // The work is shared, so one caller going away must not cancel it for
        // the others; `abandon` cancels the job only when nobody is left waiting.
        return await withTaskCancellationHandler {
            await job.task.value
        } onCancel: {
            Task { await self.abandon(key: key, jobID: job.id) }
        }
    }

    func removeCachedThumbnails(forSource id: UUID) async {
        // Memory entries for the source simply age out; they are unreachable
        // once its items are gone from the index.
        removedSources.insert(id)
        await disk.removeSource(id)
    }

    func clear() async {
        memory.removeAll()
        failedKeys.removeAll()
        await disk.removeAll()
    }

    // MARK: Jobs

    private func abandon(key: String, jobID: UInt64) {
        guard var job = jobs[key], job.id == jobID else { return }
        job.waiters -= 1
        if job.waiters <= 0 {
            job.task.cancel()
            jobs[key] = nil
        } else {
            jobs[key] = job
        }
    }

    private func produce(_ request: ThumbnailRequest, key: String, jobID: UInt64) async -> CGImage? {
        defer { if jobs[key]?.id == jobID { jobs[key] = nil } }
        // A request cancelled while queued returns here without touching the file.
        guard await acquireSlot() else { return nil }
        defer { releaseSlot() }
        guard !Task.isCancelled, !removedSources.contains(request.sourceID) else { return nil }

        if request.tier != nil, let image = await disk.read(key: key, sourceID: request.sourceID) {
            statistics.diskHits += 1
            memory.store(image, forKey: key)
            return image
        }
        guard let image = await ThumbnailRenderer.render(request) else {
            if !Task.isCancelled, await DriveIO.isReachable(request.url) {
                if failedKeys.count > 20_000 { failedKeys.removeAll() }
                failedKeys.insert(key)
            }
            return nil
        }
        statistics.rendered += 1
        // The source may have been removed while the file was decoding. The
        // caller still gets its image; nothing is kept. (The disk cache
        // re-checks on its side, which closes the remaining window.)
        guard !removedSources.contains(request.sourceID) else { return image }
        memory.store(image, forKey: key)
        if request.tier != nil {
            await disk.store(image, key: key, sourceID: request.sourceID)
        }
        return image
    }

    // MARK: Concurrency limit

    /// Returns false if the task was cancelled while waiting for a slot.
    private func acquireSlot() async -> Bool {
        if running < maxConcurrent {
            running += 1
            return true
        }
        nextID += 1
        let id = nextID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    slotWaiters.append(SlotWaiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelSlotWaiter(id) }
        }
    }

    private func cancelSlotWaiter(_ id: UInt64) {
        guard let index = slotWaiters.firstIndex(where: { $0.id == id }) else { return }
        slotWaiters.remove(at: index).continuation.resume(returning: false)
    }

    private func releaseSlot() {
        // Newest request first: while scrolling, the most recently requested
        // cells are the ones on screen. The slot is handed over directly.
        if let next = slotWaiters.popLast() {
            next.continuation.resume(returning: true)
        } else {
            running -= 1
        }
    }
}

// MARK: - Rendering

nonisolated enum ThumbnailRenderer {
    @concurrent
    static func render(_ request: ThumbnailRequest) async -> CGImage? {
        switch request.kind {
        case .photo:
            // Embedded previews are much cheaper than decoding the full image:
            // good enough for the smallest tier, and for RAW the only fast path at any size.
            let preferEmbedded = request.renderSize <= Thumbnailer.tiers[0] || MediaClassifier.isRAW(request.url)
            // ImageIO reads and decodes synchronously; on a stalled drive that
            // must not hold a cooperative-pool thread (width is bounded by the
            // thumbnailer's slots, not by the queue).
            return await DriveIO.run(on: DriveIO.media) { cancellation in
                guard !cancellation.isCancelled else { return nil }
                guard let edit = request.edit else {
                    return photo(at: request.url, maxPixelSize: request.renderSize, preferEmbedded: preferEmbedded)
                }
                // Edited: decode enough of the original that the cropped result still fills the tier.
                let size = min(EditImageIO.sourceDecodeSize(outputLongSide: request.renderSize, recipe: edit), Metrics.Pixels.editedThumbnailDecodeCap)
                guard let original = photo(at: request.url, maxPixelSize: size, preferEmbedded: preferEmbedded),
                      !cancellation.isCancelled else { return nil }
                return EditRenderer.render(original, recipe: edit)
            }
        case .video:
            guard let frame = await video(at: request.url, maxPixelSize: request.renderSize,
                                          trimStart: request.edit?.trim?.start) else { return nil }
            // Picture edits of a video show in its thumbnail as in a photo's.
            guard let edit = request.edit, !edit.isIdentity else { return frame }
            return EditRenderer.render(frame, recipe: edit) ?? frame
        }
    }

    static func photo(at url: URL, maxPixelSize: Int, preferEmbedded: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true, // bake in EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true, // decode here, not on first draw on the main thread
        ]
        if preferEmbedded {
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               isGoodEnough(image, for: source, maxPixelSize: maxPixelSize) {
                return image
            }
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Embedded EXIF thumbnails are often 160 px and sometimes letterboxed to
    /// 4:3; accept one only if it is big enough and has the image's real shape.
    private static func isGoodEnough(_ image: CGImage, for source: CGImageSource, maxPixelSize: Int) -> Bool {
        let longest = max(image.width, image.height), shortest = min(image.width, image.height)
        guard shortest > 0 else { return false }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let fullWidth = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let fullHeight = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
              min(fullWidth, fullHeight) > 0
        else { return longest * 10 >= maxPixelSize * 9 }
        let fullLongest = max(fullWidth, fullHeight), fullShortest = min(fullWidth, fullHeight)
        let bigEnough = longest * 10 >= min(maxPixelSize, fullLongest) * 9
        let aspect = Double(longest) / Double(shortest), fullAspect = Double(fullLongest) / Double(fullShortest)
        return bigEnough && abs(aspect - fullAspect) / fullAspect < 0.03
    }

    /// A trimmed video shows the first frame of its trim (as Photos does).
    static func video(at url: URL, maxPixelSize: Int, trimStart: Double? = nil) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset.localOnly(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        if let trimStart {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
            if let image = try? await generator.image(at: CMTime(seconds: trimStart, preferredTimescale: 600)).image {
                return image
            }
            guard !Task.isCancelled else { return nil }
        }
        // The very first frame is frequently black (fade-in); aim a second in.
        // Generous tolerances let the decoder use a nearby keyframe, and also
        // make this work for clips shorter than a second.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        if let image = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image {
            return image
        }
        guard !Task.isCancelled else { return nil }
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return try? await generator.image(at: .zero).image
    }
}

// MARK: - Memory cache

/// Thin wrapper over NSCache, so the main actor can ask for an already-decoded
/// thumbnail synchronously without hopping to the thumbnailer actor.
///
/// `@unchecked Sendable` is justified: the only state is an NSCache, which is
/// documented as safe to use from any thread without locking but is not
/// annotated Sendable in the SDK, and the CGImages it holds are immutable.
nonisolated final class ThumbnailMemoryCache: @unchecked Sendable {
    static var defaultByteLimit: Int {
        Int(min(max(ProcessInfo.processInfo.physicalMemory / Metrics.Pixels.thumbnailMemoryShareOfRAM,
                    Metrics.Pixels.thumbnailMemoryFloor), Metrics.Pixels.thumbnailMemoryCeiling))
    }

    private let cache = NSCache<NSString, CGImage>()

    init(byteLimit: Int) {
        cache.totalCostLimit = byteLimit
    }

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: CGImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
