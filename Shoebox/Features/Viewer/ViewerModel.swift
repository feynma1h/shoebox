import CoreGraphics
import Foundation
import Observation

/// State shared by every piece of the viewer: which item is shown, chrome
/// visibility, zoom / dismissal gesture state and the single live video player.
@Observable
final class ViewerModel {
    private(set) var items: [MediaItem] = []
    private(set) var index = 0
    /// Bumps whenever `items` is replaced, so pagers can drop cached neighbours.
    private(set) var itemsVersion = 0

    var chromeVisible = true
    var showInfo = false
    /// The info panel is stacked under the media (iPhone portrait) rather than beside it.
    /// Set by the viewer's layout; the media then shares the screen with the panel.
    var infoIsInline = false
    /// How far the media is pulled by a swipe that reveals or hides the info panel (iOS).
    var infoDragOffset: CGFloat = 0
    private(set) var isZoomed = false

    /// Swipe-down dismissal (iOS); see `ViewerDismissal.swift`.
    var dismissal = ViewerDismissalState()
    /// When the spring-back of a cancelled drag is over, and until when a drag that
    /// caught it mid-air is eased in.
    @ObservationIgnored var settledAt = Date.distantPast
    @ObservationIgnored var blendDragUntil = Date.distantPast

    /// Player for the current item when it is a video. At most one exists.
    private(set) var playback: VideoPlayback?
    /// Videos start silent, like Photos. Unmuting one keeps the following ones audible
    /// for as long as this viewer stays open.
    private(set) var videosMuted = true

    /// Evicts by itself under memory pressure; nothing here pins decoded bitmaps.
    @ObservationIgnored private let filmstripCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 200
        return cache
    }()

    var count: Int { items.count }

    var currentItem: MediaItem? { items.indices.contains(index) ? items[index] : nil }

    /// No id → index table is kept: building one for a 100,000-item list would stall
    /// opening the viewer, and lookups are almost always for the current item or a neighbour.
    func index(of id: MediaItem.ID) -> Int? { ViewerMath.index(of: id, in: items, near: index) }

    func item(at index: Int) -> MediaItem? { items.indices.contains(index) ? items[index] : nil }

    // MARK: Items

    /// Installs a new item list, keeping the current item when it survives and
    /// moving to the nearest one otherwise.
    /// - Returns: false when nothing is left to show (the viewer should close).
    @discardableResult
    func setItems(_ newItems: [MediaItem], preferredID: MediaItem.ID?) -> Bool {
        if newItems.count == items.count, newItems == items {
            if let preferredID { show(id: preferredID) }
            return !items.isEmpty
        }
        let previousID = currentItem?.id
        let wasEmpty = items.isEmpty
        let surviving = (wasEmpty ? preferredID : previousID).flatMap { ViewerMath.index(of: $0, in: newItems, near: index) }
        items = newItems
        itemsVersion += 1
        guard let resolved = ViewerMath.resolvedIndex(previousIndex: index, indexOfCurrentID: surviving, newCount: newItems.count) else {
            index = 0
            releasePlayback()
            return false
        }
        let changedItem = newItems[resolved].id != previousID
        index = resolved
        if changedItem { currentItemDidChange() }
        return true
    }

    // MARK: Paging

    func show(index newIndex: Int) {
        guard !items.isEmpty else { return }
        let clamped = min(max(newIndex, 0), items.count - 1)
        guard clamped != index else { return }
        index = clamped
        currentItemDidChange()
    }

    func show(id: MediaItem.ID) {
        if let target = index(of: id) { show(index: target) }
    }

    func step(by delta: Int) { show(index: index + delta) }

    var canStepBackward: Bool { index > 0 }
    var canStepForward: Bool { index < items.count - 1 }

    private func currentItemDidChange() {
        isZoomed = false
        // Geometry measured on the previous page no longer applies.
        dismissal.mediaRect = nil
        dismissal.visibleRect = nil
        releasePlayback()
    }

    // MARK: Chrome / zoom

    /// Info stacked under the media needs the chrome (it holds the way back out),
    /// so a tap on the media does nothing there, as in Photos.
    var infoCoversChrome: Bool { showInfo && infoIsInline }

    func toggleChrome() {
        guard !infoCoversChrome else { return }
        chromeVisible.toggle()
    }

    func setZoomed(_ zoomed: Bool) {
        guard zoomed != isZoomed else { return }
        isZoomed = zoomed
        #if os(iOS)
        if zoomed { chromeVisible = false }
        #endif
        // On the Mac the filmstrip sits beside the media rather than over it, and hiding it
        // mid-pinch would resize the zooming view under the user's fingers.
    }

    // MARK: Video

    /// Creates the player for the current item and starts it: a video plays as soon as it
    /// is on screen (opened from the grid or paged onto), muted and looping, like Photos.
    func startPlayback(for item: MediaItem, url: URL) {
        guard currentItem?.id == item.id, playback?.itemID != item.id else { return }
        playback?.teardown()
        let playback = VideoPlayback(item: item, url: url, muted: videosMuted)
        self.playback = playback
        playback.play()
    }

    func toggleMuted() {
        videosMuted.toggle()
        playback?.isMuted = videosMuted
    }

    func togglePlayback() {
        guard let playback else { return }
        if playback.isPlaying { playback.pause() } else { playback.play() }
    }

    func releasePlayback() {
        playback?.teardown()
        playback = nil
    }

    // MARK: Filmstrip thumbnail cache (small, bounded)

    func filmstripThumbnail(for id: MediaItem.ID) -> CGImage? { filmstripCache.object(forKey: id as NSString) }

    func cacheFilmstripThumbnail(_ image: CGImage, for id: MediaItem.ID) {
        filmstripCache.setObject(image, forKey: id as NSString)
    }
}
