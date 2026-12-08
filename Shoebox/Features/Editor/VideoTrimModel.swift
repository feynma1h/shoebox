import AVFoundation
import CoreGraphics
import Foundation
import Observation

/// State of one video editing session: Photos' trim. The trim is only stored when
/// the user taps Done; the file on the drive never changes.
///
/// Privacy: like the viewer's player, the preview plays locally only (no AirPlay,
/// no Picture in Picture, no system controls).
@Observable
final class VideoTrimModel {
    enum LoadState: Equatable {
        case loading
        case ready
        case notEditable(String)
    }

    enum Handle {
        case start
        case end
    }

    let item: MediaItem
    let store: EditStore
    /// What was stored when the editor opened (empty when unedited).
    let initialRecipe: EditRecipe
    let hadSavedEdit: Bool

    private(set) var state = LoadState.loading
    /// Seconds; known once loaded.
    private(set) var duration: Double = 0
    /// Evenly spaced frames for the strip under the video.
    private(set) var frames: [CGImage] = []
    private(set) var player: AVPlayer?
    private(set) var isPlaying = false
    /// Where the preview stands, in seconds of the file.
    private(set) var currentTime: Double = 0

    var trim = VideoTrim(start: 0, end: 0) {
        didSet {
            guard trim != oldValue else { return }
            if !isRestoringHistory { history.didChange(from: oldValue, to: trim) }
            applyTrimToPlayer()
        }
    }

    /// Undo / Redo of this session; gone when the editor closes.
    private(set) var history = EditHistory<VideoTrim>()

    @ObservationIgnored private var isRestoringHistory = false
    @ObservationIgnored private var dragStart: VideoTrim?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?

    static let frameCount = 12

    init(item: MediaItem, store: EditStore = .shared) {
        self.item = item
        self.store = store
        let saved = store.recipe(for: item)
        initialRecipe = saved ?? EditRecipe()
        hadSavedEdit = saved != nil
    }

    var isTrimmed: Bool { state == .ready && !trim.isFull(duration: duration) }

    /// The recipe Done stores: what was there, with this session's trim.
    var recipe: EditRecipe {
        guard state == .ready else { return initialRecipe }
        var recipe = initialRecipe
        recipe.trim = isTrimmed ? trim : nil
        return recipe
    }

    var hasChanges: Bool { recipe != initialRecipe }
    var canRevert: Bool { hadSavedEdit }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    private var minimumLength: Double { min(VideoTrim.minimumLength, duration) }

    // MARK: Loading

    func load(library: Library) async {
        guard state == .loading else { return }
        guard let url = library.url(for: item) else {
            state = .notEditable("The drive with this video isn’t connected.")
            return
        }
        // Local file only: never follow references a movie file may carry.
        let asset = AVURLAsset.localOnly(url: url)
        guard let (length, playable) = try? await asset.load(.duration, .isPlayable),
              playable, length.isNumeric, length.seconds > 0 else {
            if !Task.isCancelled { state = .notEditable("This video can’t be edited.") }
            return
        }
        guard !Task.isCancelled else { return }
        duration = length.seconds
        isRestoringHistory = true
        trim = (initialRecipe.trim ?? .full(duration)).clamped(toDuration: duration)
        isRestoringHistory = false

        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #endif
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPlaying = false }
        }
        self.player = player
        applyTrimToPlayer()
        seek(to: trim.start)
        state = .ready

        let frames = await Self.frames(of: url, duration: duration, count: Self.frameCount)
        if !Task.isCancelled { self.frames = frames }
    }

    /// Stops the preview and lets go of the file.
    func teardown() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    /// Plays the trimmed part, from its start when the playhead is outside it or at its end.
    func play() {
        guard let player, state == .ready else { return }
        if currentTime < trim.start - 0.01 || currentTime >= trim.end - 0.05 { seek(to: trim.start) }
        isPlaying = true
        player.play()
    }

    func pause() {
        isPlaying = false
        player?.pause()
    }

    /// Dragging the playhead: pauses and shows that frame (inside the trim).
    func scrub(to seconds: Double) {
        pause()
        seek(to: min(max(seconds, trim.start), trim.end))
    }

    private func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), duration)
        currentTime = clamped
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric, isPlaying else { return }
        currentTime = max(0, time.seconds)
    }

    /// The preview stops at the end of the trim.
    private func applyTrimToPlayer() {
        guard let item = player?.currentItem else { return }
        item.forwardPlaybackEndTime = trim.end >= duration - 0.01
            ? .invalid : CMTime(seconds: trim.end, preferredTimescale: 600)
    }

    // MARK: Trimming

    /// A handle drag starts: the preview pauses, and the whole drag is one Undo step.
    func beginHandleDrag() {
        pause()
        dragStart = trim
        history.beginGroup(trim)
    }

    /// Moves `handle` by `seconds` from where the drag started, and shows that frame.
    func dragHandle(_ handle: Handle, by seconds: Double) {
        guard let start = dragStart else { return }
        var next = trim
        switch handle {
        case .start:
            next.start = min(max(start.start + seconds, 0), next.end - minimumLength)
        case .end:
            next.end = max(min(start.end + seconds, duration), next.start + minimumLength)
        }
        trim = next
        seek(to: handle == .start ? next.start : next.end)
    }

    func endHandleDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        history.endGroup(trim)
    }

    /// Accessibility and keyboard: one handle a little way, as one step.
    func nudge(_ handle: Handle, by seconds: Double) {
        beginHandleDrag()
        dragHandle(handle, by: seconds)
        endHandleDrag()
    }

    func undo() {
        guard let previous = history.undo(from: trim) else { return }
        restore(previous)
    }

    func redo() {
        guard let next = history.redo(from: trim) else { return }
        restore(next)
    }

    private func restore(_ value: VideoTrim) {
        pause()
        dragStart = nil
        isRestoringHistory = true
        trim = value
        isRestoringHistory = false
        seek(to: trim.start)
    }

    // MARK: Saving

    /// Done: stores the trim (a full-length trim with nothing else removes the stored recipe).
    func commit() {
        guard hasChanges else { return }
        store.save(recipe, for: item)
    }

    /// Revert to Original: forgets the stored recipe.
    func revertToOriginal() {
        store.revert(item)
    }

    // MARK: Frames

    @concurrent
    private static func frames(of url: URL, duration: Double, count: Int) async -> [CGImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset.localOnly(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: max(duration / Double(count) / 2, 0.05), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [CGImage] = []
        for index in 0..<count {
            if Task.isCancelled { break }
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { frames.append(image) }
        }
        return frames
    }
}
