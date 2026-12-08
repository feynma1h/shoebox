import AVFoundation
import Observation
import SwiftUI

/// Owns the AVPlayer for the video currently on screen. The video loops until the
/// user pauses it or pages away.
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
    private(set) var duration: Double
    private(set) var currentTime: Double = 0
    private(set) var failed = false
    var isMuted: Bool {
        didSet {
            player.isMuted = isMuted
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

    init(item: MediaItem, url: URL, muted: Bool = true) {
        itemID = item.id
        isMuted = muted
        duration = item.duration ?? 0
        // Local file only: never follow references a movie file may carry to other files or URLs.
        let asset = AVURLAsset.localOnly(url: url)
        self.asset = asset
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.allowsExternalPlayback = false
        player.isMuted = muted
        // The end of the item is handled in `didPlayToEnd`, which loops.
        player.actionAtItemEnd = .none
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #endif

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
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
            if let loaded {
                if loaded.0.isNumeric, loaded.0.seconds > 0 { self.duration = loaded.0.seconds }
                if !loaded.1 { self.failed = true }
            } else {
                self.failed = true
            }
        }
    }

    var isAtEnd: Bool { duration > 0 && currentTime >= duration - 0.05 }

    func play() {
        guard !failed else { return }
        applyAudioSession()
        if isAtEnd {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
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
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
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
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // Live Text gains nothing past this size, and a 4K / 8K frame is a lot of memory.
        generator.maximumSize = CGSize(width: 3840, height: 3840)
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
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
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
        if !isScrubbing, time.isNumeric { currentTime = max(0, time.seconds) }
    }
}

// MARK: - Bare player layer (no system controls)

#if os(iOS)
import UIKit

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerHostView { PlayerLayerHostView() }

    func updateUIView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: PlayerLayerHostView, coordinator: ()) {
        view.playerLayer.player = nil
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
