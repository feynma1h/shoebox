import AVFoundation
import SwiftUI

#if os(iOS)
import UIKit

/// The viewer's video: a bare player layer (the app draws its own controls over it, see
/// `VideoTransportControls`), inside a scroll view that does not scroll, as a photo sits
/// inside its zoom view. The bars look for the page's scroll view and draw their scroll
/// edge effect over it, so the date and the buttons read the same over a video as over a
/// photo. Without one the title sat straight on the edge between the video and the
/// letterbox around it.
struct ViewerVideoPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerScrollView { PlayerScrollView() }

    func updateUIView(_ view: PlayerScrollView, context: Context) {
        if view.host.playerLayer.player !== player { view.host.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: PlayerScrollView, coordinator: ()) {
        view.host.playerLayer.player = nil
    }
}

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

#elseif os(macOS)
import AVKit
import AppKit
import VisionKit

/// The viewer's video on the Mac: the system player, with its floating controls (play,
/// scrubbing, volume) that show while the pointer is over the video and hide by themselves,
/// as in Photos. Nothing that would take the video off the Mac is offered: no sharing
/// button, no Picture in Picture, and the player itself refuses AirPlay
/// (`VideoPlayback`). The player's own Live Text is off: Shoebox's overlay sits between
/// the video and the controls instead, with Live Text and subject lifting on a paused
/// frame and the media menu on a right-click.
struct ViewerVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer
    /// Live Text / subject analysis of the paused frame; nil while playing.
    let analysis: ImageAnalysis?
    let videoSize: CGSize
    var menuActions: ViewerMediaMenu
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ViewerAVPlayerView { ViewerAVPlayerView() }

    func updateNSView(_ view: ViewerAVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        view.frameOverlay.videoSize = videoSize
        view.frameOverlay.onDoubleClick = onDoubleClick
        view.frameOverlay.controller.menuActions = menuActions
        view.frameOverlay.controller.setAnalysis(analysis)
    }

    static func dismantleNSView(_ view: ViewerAVPlayerView, coordinator: ()) {
        view.frameOverlay.controller.setAnalysis(nil)
        view.player = nil
    }
}

final class ViewerAVPlayerView: AVPlayerView {
    let frameOverlay = VideoFrameAnalysisNSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        controlsStyle = .floating
        showsSharingServiceButton = false
        showsFullScreenToggleButton = false
        allowsPictureInPicturePlayback = false
        allowsVideoFrameAnalysis = false
        updatesNowPlayingInfoCenter = false
        videoGravity = .resizeAspect
        if let overlay = contentOverlayView {
            frameOverlay.frame = overlay.bounds
            frameOverlay.autoresizingMask = [.width, .height]
            overlay.addSubview(frameOverlay)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
