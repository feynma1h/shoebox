import AVFoundation
import CoreGraphics
import Foundation
import Observation

/// State of one video editing session, as in Photos' video editor: Video (trim and
/// mute), Adjust, Filters and Crop. The recipe, and its Undo history, belong to an
/// `EditorModel` that edits a frame of the video (the one at the playhead); the
/// player renders the same recipe live. Nothing is stored until Done; the file on
/// the drive never changes.
///
/// Privacy: like the viewer's player, the preview plays locally only (no AirPlay,
/// no Picture in Picture, no system controls).
@Observable
final class VideoEditorModel {
    enum LoadState: Equatable {
        case loading
        case ready
        case notEditable(String)
    }

    enum Tab: String, CaseIterable, Identifiable {
        case video
        case adjust
        case filters
        case crop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .video: "Video"
            case .adjust: "Adjust"
            case .filters: "Filters"
            case .crop: "Crop"
            }
        }

        var symbol: String {
            switch self {
            case .video: "video.fill"
            case .adjust: EditorModel.Mode.adjust.symbol
            case .filters: EditorModel.Mode.filters.symbol
            case .crop: EditorModel.Mode.crop.symbol
            }
        }

        var editorMode: EditorModel.Mode? {
            switch self {
            case .video: nil
            case .adjust: .adjust
            case .filters: .filters
            case .crop: .crop
            }
        }
    }

    enum Handle {
        case start
        case end
    }

    let item: MediaItem
    /// The recipe, its history, and the Adjust / Filters / Crop tools, on a frame of the video.
    let editor: EditorModel

    private(set) var state = LoadState.loading
    /// Seconds; known once loaded.
    private(set) var duration: Double = 0
    /// Evenly spaced frames for the trim strip.
    private(set) var frames: [CGImage] = []
    private(set) var player: AVPlayer?
    private(set) var isPlaying = false
    /// The inline scrubber of Adjust and Filters is being dragged.
    private(set) var isScrubbing = false
    /// Where the preview stands, in seconds of the file.
    private(set) var currentTime: Double = 0
    /// The time of the frame the editor has (see `refreshFrame`).
    private(set) var frameTime: Double?

    /// Whether the stage shows the edited frame rather than the player: in Adjust,
    /// Filters and Crop while paused, once the frame at the playhead is in.
    var showsFrame: Bool {
        guard tab != .video, !isPlaying, !isScrubbing, let frameTime else { return false }
        return abs(frameTime - currentTime) < Metrics.Editor.Video.sameFrame
    }

    var tab: Tab = .video {
        didSet {
            guard tab != oldValue else { return }
            // The Video tab keeps the frame (hidden under the player) out of Crop's layout.
            editor.mode = tab.editorMode ?? .adjust
            if tab != .video {
                pause()
                refreshFrame()
            }
        }
    }

    @ObservationIgnored private var asset: AVURLAsset?
    @ObservationIgnored private var dragStart: VideoTrim?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var compositionTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?

    static let frameCount = Metrics.Editor.Video.stripFrameCount

    init(item: MediaItem, store: EditStore = .shared) {
        self.item = item
        editor = EditorModel(item: item, store: store)
        editor.onRecipeChange = { [weak self] old, new in self?.recipeDidChange(from: old, to: new) }
    }

    var recipe: EditRecipe { editor.recipe }
    var hasChanges: Bool { editor.hasChanges }
    var canRevert: Bool { editor.canRevert }
    var canUndo: Bool { editor.canUndo }
    var canRedo: Bool { editor.canRedo }
    var isMuted: Bool { editor.recipe.isMuted }

    /// The kept part of the video (the whole of it when untrimmed).
    var trim: VideoTrim {
        get { (editor.recipe.trim ?? .full(duration)).clamped(toDuration: duration) }
        set { editor.recipe.trim = newValue.isFull(duration: duration) ? nil : newValue }
    }

    var isTrimmed: Bool { state == .ready && !trim.isFull(duration: duration) }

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
        self.asset = asset
        duration = length.seconds

        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        player.isMuted = recipe.isMuted
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #endif
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: Metrics.Editor.Video.playheadUpdatesPerSecond), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didPlayToEnd() }
        }
        self.player = player
        applyTrimToPlayer()
        seek(to: trim.start)
        state = .ready
        updateComposition(after: .zero)
        refreshFrame()

        let frames = await Self.frames(of: url, duration: duration, count: Self.frameCount)
        if !Task.isCancelled { self.frames = frames }
    }

    /// Stops the preview and lets go of the file.
    func teardown() {
        compositionTask?.cancel()
        frameTask?.cancel()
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
        if currentTime < trim.start - Metrics.Editor.Video.endSlack || currentTime >= trim.end - Metrics.Editor.Video.endSlack { seek(to: trim.start) }
        isPlaying = true
        player.play()
    }

    func pause() {
        let wasPlaying = isPlaying
        isPlaying = false
        player?.pause()
        if wasPlaying, tab != .video { refreshFrame() }
    }

    /// Dragging the playhead: pauses and shows that frame (inside the trim).
    func scrub(to seconds: Double) {
        if isPlaying {
            isPlaying = false
            player?.pause()
        }
        isScrubbing = true
        seek(to: min(max(seconds, trim.start), trim.end))
    }

    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        if tab != .video { refreshFrame() }
    }

    private func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), duration)
        currentTime = clamped
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: Metrics.Editor.Video.timescale), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric, isPlaying else { return }
        currentTime = max(0, time.seconds)
    }

    private func didPlayToEnd() {
        isPlaying = false
        if tab != .video { refreshFrame() }
    }

    /// The preview stops at the end of the trim.
    private func applyTrimToPlayer() {
        guard let item = player?.currentItem else { return }
        let trim = trim
        item.forwardPlaybackEndTime = trim.end >= duration - Metrics.Editor.Video.sameFrame
            ? .invalid : CMTime(seconds: trim.end, preferredTimescale: Metrics.Editor.Video.timescale)
    }

    // MARK: Following the recipe

    private func recipeDidChange(from old: EditRecipe, to new: EditRecipe) {
        guard state == .ready else { return }
        if old.trim != new.trim { applyTrimToPlayer() }
        if old.isMuted != new.isMuted { player?.isMuted = new.isMuted }
        if VideoEditRendering.pictureRecipe(old) != VideoEditRendering.pictureRecipe(new) {
            updateComposition(after: Metrics.Editor.Video.compositionDelay)
        }
    }

    /// Renders the recipe's picture edits in the player (a moment after the last change,
    /// so a slider drag does not rebuild it on every tick).
    private func updateComposition(after delay: Duration) {
        compositionTask?.cancel()
        guard let asset else { return }
        let recipe = recipe
        compositionTask = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let composition = await VideoEditRendering.composition(for: asset, recipe: recipe)
            guard !Task.isCancelled, let item = player?.currentItem else { return }
            item.videoComposition = composition
            // A paused player shows the new look once it is asked for the frame again.
            if !isPlaying { seek(to: currentTime) }
        }
    }

    /// The frame at the playhead, for the Adjust, Filters and Crop tools.
    private func refreshFrame() {
        guard let asset, state == .ready else { return }
        let time = currentTime
        if let frameTime, abs(frameTime - time) < Metrics.Editor.Video.sameFrame { return }
        frameTask?.cancel()
        frameTask = Task {
            guard let frame = await Self.frame(of: asset, at: time), !Task.isCancelled else { return }
            frameTime = time
            await editor.load(frame: frame)
        }
    }

    // MARK: Video tools

    func toggleMute() {
        editor.recipe.isMuted.toggle()
    }

    /// A handle drag starts: the preview pauses, and the whole drag is one Undo step.
    func beginHandleDrag() {
        pause()
        dragStart = trim
        editor.beginChange()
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
        editor.endChange()
    }

    /// Accessibility and scripted checks: one handle a little way, as one step.
    func nudge(_ handle: Handle, by seconds: Double) {
        beginHandleDrag()
        dragHandle(handle, by: seconds)
        endHandleDrag()
    }

    func undo() {
        let before = trim
        editor.undo()
        if trim != before { pause(); seek(to: trim.start) }
    }

    func redo() {
        let before = trim
        editor.redo()
        if trim != before { pause(); seek(to: trim.start) }
    }

    // MARK: Saving

    /// Done: stores the recipe (one with nothing left in it removes the stored one).
    func commit() {
        editor.commit()
    }

    /// Revert to Original: forgets the stored recipe.
    func revertToOriginal() {
        editor.revertToOriginal()
    }

    // MARK: Frames

    @concurrent
    private static func frame(of asset: AVURLAsset, at seconds: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Metrics.Editor.Pixels.videoFrame, height: Metrics.Editor.Pixels.videoFrame)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: Metrics.Editor.Video.timescale)).image
    }

    @concurrent
    private static func frames(of url: URL, duration: Double, count: Int) async -> [CGImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset.localOnly(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Metrics.Editor.Pixels.trimStripFrame, height: Metrics.Editor.Pixels.trimStripFrame)
        let tolerance = CMTime(seconds: max(duration / Double(count) / 2, Metrics.Editor.Video.stripFrameTolerance), preferredTimescale: Metrics.Editor.Video.timescale)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [CGImage] = []
        for index in 0..<count {
            if Task.isCancelled { break }
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: Metrics.Editor.Video.timescale)
            if let image = try? await generator.image(at: time).image { frames.append(image) }
        }
        return frames
    }
}
