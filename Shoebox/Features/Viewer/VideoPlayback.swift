import AVFoundation
import Observation
import SwiftUI

/// Owns the AVPlayer for the video currently on screen. The video loops until the
/// user pauses it or pages away.
///
/// A trimmed video (see `VideoTrim`) plays only its trim: it starts at the trim's
/// start and loops at its end, and `duration` / `currentTime` count from the trim's
/// start, so the scrubber shows the trimmed length. Picture edits (Adjust, Filters,
/// Crop) are rendered while it plays; a video whose sound was removed plays silent.
///
/// Privacy: playback is strictly local. External playback (AirPlay video) is
/// switched off on the player, and the viewer draws its own transport controls
/// on top of a bare AVPlayerLayer, so there is no system route picker, Picture
/// in Picture or share affordance anywhere in the UI.
@Observable
final class VideoPlayback {
    let itemID: MediaItem.ID
    let player: AVPlayer

    private(set) var isPlaying = false
    /// Playback or scrubbing has begun, so the live frame is drawn over the poster.
    private(set) var hasStarted = false
    /// Seconds that play (the trimmed length of a trimmed video).
    private(set) var duration: Double
    /// Seconds from the start of what plays (the trim's start).
    private(set) var currentTime: Double = 0
    /// The part of the file that plays; nil for all of it.
    let trim: VideoTrim?
    /// The edit this player shows (nil when unedited).
    let recipe: EditRecipe?
    /// The edit removed the sound: the video plays silent whatever `isMuted` says.
    var hasNoSound: Bool { recipe?.isMuted ?? false }
    private(set) var failed = false
    var isMuted: Bool {
        didSet {
            player.isMuted = isMuted || hasNoSound
            if isPlaying { applyAudioSession() }
        }
    }

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var notificationTokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var resumeAfterScrub = false
    /// The scrubber is being dragged (playback is paused meanwhile, but the frame moves).
    private(set) var isScrubbing = false
    @ObservationIgnored private let asset: AVURLAsset

    init(item: MediaItem, url: URL, muted: Bool = true, recipe: EditRecipe? = nil) {
        itemID = item.id
        isMuted = muted
        self.recipe = recipe
        let trim = recipe?.trim.map { item.duration.map($0.clamped(toDuration:)) ?? $0 }
        self.trim = trim
        duration = trim?.length ?? item.duration ?? 0
        // Local file only: never follow references a movie file may carry to other files or URLs.
        let asset = AVURLAsset.localOnly(url: url)
        self.asset = asset
        let playerItem = AVPlayerItem(asset: asset)
        if let trim {
            // Reaching it posts the did-play-to-end notification, which loops back to the start.
            playerItem.forwardPlaybackEndTime = Self.time(trim.end)
        }
        player = AVPlayer(playerItem: playerItem)
        player.allowsExternalPlayback = false
        player.isMuted = muted || (recipe?.isMuted ?? false)
        // The end of the item is handled in `didPlayToEnd`, which loops.
        player.actionAtItemEnd = .none
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #endif

        let tick = CMTime(value: 1, timescale: Metrics.Viewer.Timing.playbackTicksPerSecond)
        timeObserver = player.addPeriodicTimeObserver(forInterval: tick, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        let center = NotificationCenter.default
        notificationTokens = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didPlayToEnd() }
            },
            center.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rateDidChange() }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didFail() }
            },
        ]
        // The file can also become unreadable while paused (drive pulled): the item reports it.
        statusObservation = player.currentItem?.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.didFail() }
        }
        loadTask = Task { [weak self] in
            let loaded = try? await asset.load(.duration, .isPlayable)
            guard !Task.isCancelled, let self else { return }
            if let recipe, VideoEditRendering.changesPicture(VideoEditRendering.pictureRecipe(recipe)) {
                let composition = await VideoEditRendering.composition(for: asset, recipe: recipe)
                guard !Task.isCancelled else { return }
                self.player.currentItem?.videoComposition = composition
            }
            if let loaded {
                if loaded.0.isNumeric, loaded.0.seconds > 0 {
                    let full = loaded.0.seconds
                    if let trim = self.trim {
                        let clamped = trim.clamped(toDuration: full)
                        self.duration = clamped.length
                        self.player.currentItem?.forwardPlaybackEndTime = Self.time(clamped.end)
                    } else {
                        self.duration = full
                    }
                }
                if !loaded.1 { self.failed = true }
            } else {
                self.failed = true
            }
        }
        if let trim, trim.start > 0 { seekFile(to: trim.start) }
    }

    /// Where the trim starts in the file (0 untrimmed).
    private var startOffset: Double { trim?.start ?? 0 }

    /// Seeks the player to `seconds` of the file, exactly.
    private func seekFile(to seconds: Double) {
        player.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// `seconds` as a CMTime, to the nanosecond.
    private nonisolated static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    }

    var isAtEnd: Bool { duration > 0 && currentTime >= duration - Metrics.Viewer.Timing.videoEndTolerance }

    func play() {
        guard !failed else { return }
        applyAudioSession()
        if isAtEnd {
            seekFile(to: startOffset)
            currentTime = 0
        }
        hasStarted = true
        isPlaying = true
        player.play()
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), max(duration, 0))
        currentTime = clamped
        hasStarted = true
        seekFile(to: startOffset + clamped)
    }

    /// Called by the scrubber when a drag starts / ends: playback pauses while dragging.
    func setScrubbing(_ scrubbing: Bool) {
        guard scrubbing != isScrubbing else { return }
        isScrubbing = scrubbing
        if scrubbing {
            resumeAfterScrub = isPlaying
            pause()
        } else if resumeAfterScrub {
            resumeAfterScrub = false
            play()
        }
    }

    /// The frame on screen while paused, exactly (no tolerance), upright, for Live Text and
    /// subject lifting. Nil once the player was torn down or the frame cannot be read.
    func currentFrame() async -> CGImage? {
        guard timeObserver != nil, !failed else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // The edited picture, as on screen.
        generator.videoComposition = player.currentItem?.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // Live Text gains nothing past this size, and a 4K / 8K frame is a lot of memory.
        let side = Metrics.Viewer.Pixels.videoFrameForAnalysis
        generator.maximumSize = CGSize(width: side, height: side)
        return try? await generator.image(at: player.currentTime()).image
    }

    /// Stops playback and lets go of the file. The object is dead afterwards.
    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens = []
        statusObservation?.invalidate()
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    /// Playback broke after a good start (unreadable data, vanished drive). Lets go of the file.
    private func didFail() {
        guard timeObserver != nil, !failed else { return }
        failed = true
        isPlaying = false
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// Muted playback (how every video starts) must not stop the user's music, so it uses
    /// the ambient category. Unmuting is an explicit request for sound: that is audible even
    /// with the ring switch off.
    private func applyAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if isMuted {
            try? session.setCategory(.ambient, mode: .default, options: .mixWithOthers)
        } else {
            try? session.setCategory(.playback, mode: .moviePlayback)
        }
        #endif
    }

    /// Loops: back to the first frame and keep going.
    private func didPlayToEnd() {
        guard timeObserver != nil else { return }
        guard !isScrubbing else {
            // Dragged to the very end: stay there until the finger lifts.
            if duration > 0 { currentTime = duration }
            return
        }
        currentTime = 0
        seekFile(to: startOffset)
        if isPlaying { player.play() }
    }

    /// Keeps `isPlaying` honest when playback stops for reasons other than our own buttons
    /// (interruptions, stalls, the end of the file).
    private func rateDidChange() {
        guard timeObserver != nil, !isScrubbing else { return }
        isPlaying = player.rate != 0
    }

    private func tick(_ time: CMTime) {
        guard timeObserver != nil else { return }
        if !isScrubbing, time.isNumeric { currentTime = min(max(0, time.seconds - startOffset), max(duration, 0)) }
    }
}

// MARK: - Bare player layer (no system controls)

#if os(iOS)
import UIKit

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerScrollView { PlayerScrollView() }

    func updateUIView(_ view: PlayerScrollView, context: Context) {
        if view.host.playerLayer.player !== player { view.host.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: PlayerScrollView, coordinator: ()) {
        view.host.playerLayer.player = nil
    }
}

/// The player inside a scroll view that does not scroll, as a photo sits inside its zoom
/// view. The bars find the page's scroll view and draw their scroll edge effect over it,
/// so the date and buttons read the same over a video as over a photo. Without one the
/// title sits straight on the video's edge and the letterbox around it.
final class PlayerScrollView: UIScrollView {
    let host = PlayerLayerHostView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentInsetAdjustmentBehavior = .never
        isScrollEnabled = false
        isUserInteractionEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }
}

final class PlayerLayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

#elseif os(macOS)
import AppKit

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerHostView { PlayerLayerHostView() }

    func updateNSView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    static func dismantleNSView(_ view: PlayerLayerHostView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}

final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        layer = playerLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Let clicks fall through to the SwiftUI tap handler behind the video.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
