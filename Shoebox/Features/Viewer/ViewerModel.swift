import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// State shared by every piece of the viewer: which item is shown, chrome
/// visibility, zoom / dismissal gesture state and the single live video player.
@Observable
final class ViewerModel {
    private(set) var items: [MediaItem] = []
    private(set) var index = 0
    /// Bumps whenever `items` is replaced, so pagers can drop cached neighbours.
    private(set) var itemsVersion = 0

    var chromeVisible = true
    /// Whether the info is shown: under the media on iPhone (`infoIsStacked`), in a card
    /// over it on iPad and the Mac. Setting it also moves `infoProgress` to the matching
    /// end, inside the caller's animation, so the button, the keyboard shortcut and a
    /// released drag all animate the same value.
    var showInfo = false {
        didSet { infoProgress = showInfo ? 1 : 0 }
    }
    /// How far the stacked info is in: 0 put away, 1 shown. Follows the finger during a
    /// drag; otherwise mirrors `showInfo`.
    private(set) var infoProgress: CGFloat = 0
    /// Finger travel between info hidden and shown in the stacked layout; set by the layout.
    @ObservationIgnored var infoTravel: CGFloat = 1
    /// Progress when the drag in progress began; nil with no drag.
    @ObservationIgnored private var infoDragStart: CGFloat?
    /// The info sits under the media, which moves up to make room (iPhone), rather than in
    /// a card over it. Set by the viewer's layout.
    var infoIsStacked = false
    /// Where the chrome sits on screen, measured by the viewer (iOS); the Live Text button
    /// keeps clear of it. Nil until measured.
    var chromeLayout: ViewerChromeLayout?
    private(set) var isZoomed = false

    /// Swipe-down dismissal (iOS); see `ViewerDismissal.swift`.
    var dismissal = ViewerDismissalState()
    /// When the spring-back of a cancelled drag is over, and until when a drag that
    /// caught it mid-air is eased in.
    @ObservationIgnored var settledAt = Date.distantPast
    @ObservationIgnored var blendDragUntil = Date.distantPast

    /// Player for the current item when it is a video. At most one exists.
    private(set) var playback: VideoPlayback?
    /// On iOS videos start silent, like Photos, and unmuting one keeps the following ones
    /// audible for as long as this viewer stays open. On the Mac a video waits for the
    /// user to press play, so it plays with its sound; the system player's own volume
    /// control mutes it.
    #if os(iOS)
    private(set) var videosMuted = true
    #else
    private(set) var videosMuted = false
    #endif

    /// Closes the viewer, as its back button does; set by the viewer. (The Mac's
    /// double-click, from inside the pages.)
    @ObservationIgnored var onClose: () -> Void = {}

    /// Evicts by itself under memory pressure; nothing here pins decoded bitmaps.
    @ObservationIgnored private let filmstripCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = Metrics.Viewer.Pixels.filmstripCacheCount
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

    func close() { onClose() }

    func toggleChrome() {
        // With the info open the bars stay up: they hold the Info button that puts it away.
        // (A tap on the media changes nothing then, as in Photos.)
        guard !showInfo, !isDraggingInfo else { return }
        // One animation for everything that goes with the chrome: the system bars, the
        // status bar, the floating controls and the background.
        withAnimation { chromeVisible.toggle() }
    }

    func setZoomed(_ zoomed: Bool) {
        guard zoomed != isZoomed else { return }
        isZoomed = zoomed
        #if os(iOS)
        if zoomed, chromeVisible { withAnimation { chromeVisible = false } }
        #endif
        // On the Mac the filmstrip sits beside the media rather than over it, and hiding it
        // mid-pinch would resize the zooming view under the user's fingers.
    }

    // MARK: Info drag (stacked layout)

    var isDraggingInfo: Bool { infoDragStart != nil }

    /// A drag on the media or on the info panel has taken over the info's position.
    func beginInfoDrag() {
        guard infoDragStart == nil else { return }
        infoDragStart = infoProgress
    }

    /// Moves the info with the finger: `translationY` points since the drag began.
    func updateInfoDrag(translationY: CGFloat) {
        guard let start = infoDragStart else { return }
        infoProgress = ViewerMath.infoProgress(start: start, translationY: translationY, travel: infoTravel)
    }

    /// Settles on the side the drag was heading for, carrying the finger's velocity.
    /// A cancelled drag (the system took the touch) goes back to where it started.
    /// - Parameter decelerationRate: the scroll view deceleration the projection follows.
    func endInfoDrag(velocityY: CGFloat, decelerationRate: CGFloat, cancelled: Bool = false) {
        guard let start = infoDragStart else { return }
        infoDragStart = nil
        let shown = cancelled
            ? start >= 0.5
            : ViewerMath.infoSettlesShown(progress: infoProgress, velocityY: velocityY, travel: infoTravel,
                                          rate: decelerationRate)
        let velocity = cancelled ? 0 : ViewerMath.infoSpringVelocity(
            progress: infoProgress, target: shown ? 1 : 0, velocityY: velocityY, travel: infoTravel)
        // The system's smooth spring, without a bounce: a flick lands without overshooting.
        withAnimation(.interpolatingSpring(.smooth, initialVelocity: velocity)) {
            showInfo = shown
        }
    }

    // MARK: Video

    /// Creates the player for the current item. On iOS it starts at once: a video plays as
    /// soon as it is on screen (opened from the grid or paged onto), muted and looping,
    /// like Photos. On the Mac it waits, paused on its first frame, for the user to press
    /// play in the system player's controls.
    /// Plays `item` if it is the current one. A player for it already running is kept,
    /// unless its edit has changed since (the editor's Done or Revert).
    func startPlayback(for item: MediaItem, url: URL) {
        guard currentItem?.id == item.id else { return }
        let recipe = EditStore.shared.recipe(for: item)
        guard playback?.itemID != item.id || playback?.recipe != recipe else { return }
        playback?.teardown()
        let playback = VideoPlayback(item: item, url: url, muted: videosMuted, recipe: recipe)
        self.playback = playback
        #if os(iOS)
        playback.play()
        #endif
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
