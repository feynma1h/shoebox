import SwiftUI

/// Small in-memory cache of decoded thumbnails so cells that scroll back into
/// view (or re-render) show instantly. NSCache evicts under memory pressure.
final class CellThumbnailCache {
    static let shared = CellThumbnailCache()

    private let cache = NSCache<NSString, CGImage>()

    private init() {
        #if os(macOS)
        cache.totalCostLimit = Metrics.Library.Pixels.cellCacheMac
        #else
        cache.totalCostLimit = Metrics.Library.Pixels.cellCachePhone
        #endif
    }

    /// The modification date is part of the key, so a file replaced at the same path
    /// never shows the thumbnail of its predecessor; so is the edit, so a new edit
    /// (or Revert to Original) never shows the previous look.
    private func key(_ item: MediaItem, _ pixelSize: Int) -> NSString {
        let edit = EditStore.shared.editKey(for: item) ?? "-"
        return "\(pixelSize)|\(item.modificationDate.timeIntervalSinceReferenceDate)|\(edit)|\(item.id)" as NSString
    }

    func image(for item: MediaItem, pixelSize: Int) -> CGImage? {
        cache.object(forKey: key(item, pixelSize))
    }

    /// Any cached size of the item, preferring the sharpest: a stand-in while
    /// the right size loads (e.g. just after the grid density changed).
    func anyImage(for item: MediaItem) -> CGImage? {
        for size in ThumbnailTier.all.reversed() {
            if let image = image(for: item, pixelSize: size) { return image }
        }
        return nil
    }

    func store(_ image: CGImage, for item: MediaItem, pixelSize: Int) {
        cache.setObject(image, forKey: key(item, pixelSize), cost: image.bytesPerRow * image.height)
    }

    /// Settings → Clear Cache empties this along with the library's own caches.
    func removeAll() {
        cache.removeAllObjects()
    }
}

/// Bounds how many thumbnail requests are in flight at once, so a screenful of
/// new cells cannot flood the decoders (or starve the concurrency pool with
/// blocking image decodes). Waiters are served newest-first, which favours the
/// cells that most recently scrolled into view; cancelled waiters drop out.
final class ThumbnailLoadGate {
    static let shared = ThumbnailLoadGate()

    private var available = Metrics.Library.Pixels.concurrentThumbnailLoads
    private var nextID: UInt64 = 0
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []

    private init() {}

    /// Returns false when the task was cancelled before a slot came free.
    /// A true result must be balanced with `release()`.
    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if available > 0 {
            available -= 1
            return true
        }
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(id) }
        }
    }

    func release() {
        if let waiter = waiters.popLast() {
            waiter.continuation.resume(returning: true)
        } else {
            available += 1
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }
}

/// Square-cropped thumbnail of one item. Fills whatever frame it is given and
/// never affects layout. Loading is tied to the view's lifetime, so it is
/// cancelled when the cell scrolls away.
struct ThumbnailView: View {
    let item: MediaItem
    let pixelSize: Int

    @Environment(Library.self) private var library
    @State private var loaded: Loaded?
    @State private var failed = false

    private struct Loaded {
        let id: MediaItem.ID
        let modified: Date
        let edit: String?
        let image: CGImage
    }

    private struct LoadKey: Hashable {
        let id: MediaItem.ID
        let pixelSize: Int
        let modified: Date
        let edit: String?
    }

    /// Reading the activity's revision makes the cell re-check its edit after any save or revert.
    private var editKey: String? {
        _ = EditActivity.shared.revision
        return EditStore.shared.editKey(for: item)
    }

    private var currentImage: CGImage? {
        if let cached = CellThumbnailCache.shared.image(for: item, pixelSize: pixelSize) { return cached }
        // While a sharper tier loads, keep showing what we have.
        if let loaded, loaded.id == item.id, loaded.modified == item.modificationDate, loaded.edit == editKey {
            return loaded.image
        }
        if let other = CellThumbnailCache.shared.anyImage(for: item) { return other }
        // Just edited or reverted: the previous look stands in until the new one is ready.
        if let loaded, loaded.id == item.id { return loaded.image }
        return nil
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image = currentImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else if failed {
                    Image(systemName: item.kind == .video ? "video.slash" : "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipped()
            .task(id: LoadKey(id: item.id, pixelSize: pixelSize, modified: item.modificationDate, edit: editKey)) {
                await load()
            }
            #if DEBUG
            .onAppear { EditorDebugLaunch.startIfRequested(library: library) }
            #endif
    }

    private func load() async {
        let cache = CellThumbnailCache.shared
        let edit = EditStore.shared.editKey(for: item)
        if let cached = cache.image(for: item, pixelSize: pixelSize) {
            loaded = Loaded(id: item.id, modified: item.modificationDate, edit: edit, image: cached)
            return
        }
        // Wait for a slot; cells that scroll away while queued never start.
        guard await ThumbnailLoadGate.shared.acquire() else { return }
        defer { ThumbnailLoadGate.shared.release() }
        let image = await library.thumbnail(for: item, maxPixelSize: pixelSize)
        if let image {
            // Keep the work even if the cell has scrolled away meanwhile.
            cache.store(image, for: item, pixelSize: pixelSize)
            failed = false
            loaded = Loaded(id: item.id, modified: item.modificationDate, edit: edit, image: image)
        } else if !Task.isCancelled {
            failed = true
        }
    }
}
