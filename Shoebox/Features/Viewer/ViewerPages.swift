import SwiftUI
import VisionKit

/// One page of the pager: a photo or a video.
struct ViewerPage: View {
    let item: MediaItem

    var body: some View {
        Group {
            switch item.kind {
            case .photo: PhotoPageView(item: item)
            case .video: VideoPageView(item: item)
            }
        }
        // Records where the page is, so the Mac editor takes the photo from exactly here.
        .editorHandoff(id: item.id)
    }
}

// MARK: - Photo

struct PhotoPageView: View {
    let item: MediaItem

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var loader = PhotoLoader()
    @State private var viewSize: CGSize = .zero
    @State private var wantsFullResolution = false
    /// Live Text / subject analysis of the bitmap on screen (current page only).
    @State private var analysis: ImageAnalysis?
    #if os(macOS)
    @Environment(\.mediaActions) private var mediaActions
    #endif

    private struct LoadKey: Hashable {
        var pixelBucket: Int
        var wantsFullResolution: Bool
        var isReachable: Bool
    }

    private var isCurrent: Bool { model.currentItem?.id == item.id }

    private var loadKey: LoadKey {
        let longest = max(viewSize.width, viewSize.height) * displayScale
        return LoadKey(pixelBucket: Int(longest / Metrics.Viewer.Pixels.decodeBucket),
                       wantsFullResolution: wantsFullResolution && isCurrent,
                       isReachable: library.status(of: item.sourceID) != .disconnected)
    }

    private struct AnalysisKey: Hashable {
        var mayAnalyze: Bool
        /// Bumps when an edit is saved or reverted: the picture to analyse changed.
        var editRevision: Int
    }

    private var analysisKey: AnalysisKey {
        AnalysisKey(mayAnalyze: ViewerImageAnalysisRules.mayAnalyzePhoto(isSupported: ViewerImageAnalyzer.isSupported,
                                                                         isCurrent: isCurrent,
                                                                         hasDecodedImage: loader.fullPixelSize != nil),
                    editRevision: EditActivity.shared.revision)
    }

    var body: some View {
        ZStack {
            switch loader.phase {
            case .disconnected:
                ViewerPlaceholder(kind: .disconnected, filename: item.filename)
            case .failed:
                ViewerPlaceholder(kind: .unreadable, filename: item.filename)
            case .loading, .loaded:
                if let image = loader.image {
                    zoomableImage(image)
                    .accessibilityElement()
                    .accessibilityLabel("Photo, \(item.filename)")
                    .accessibilityValue(item.date.formatted(date: .long, time: .shortened))
                    .accessibilityAddTraits(.isImage)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .viewerTaps(model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        .task(id: loadKey) {
            await loader.load(item: item, library: library, viewSize: viewSize, displayScale: displayScale,
                              wantsFullResolution: wantsFullResolution && isCurrent)
        }
        .onChange(of: isCurrent) { _, current in
            // Paging away resets zoom (the zoom view does that itself) and releases the full-size bitmap.
            if !current { wantsFullResolution = false }
        }
        .task(id: analysisKey) {
            // Paging away (or an edit) cancels this and drops the old analysis.
            analysis = nil
            guard analysisKey.mayAnalyze else { return }
            try? await Task.sleep(for: ViewerImageAnalysisRules.settleDelay)
            guard !Task.isCancelled, let image = loader.image else { return }
            let result = try? await ViewerImageAnalyzer.analyze(image)
            if !Task.isCancelled { analysis = result }
        }
    }

    private func zoomableImage(_ image: CGImage) -> ZoomableImageView {
        #if os(iOS)
        ZoomableImageView(
            image: image,
            fullPixelSize: loader.fullPixelSize,
            isCurrent: isCurrent,
            analysis: analysis,
            showsLiveTextButton: ViewerImageAnalysisRules.showsLiveTextButton(
                chromeVisible: model.chromeVisible, infoShown: model.showInfo,
                isDismissing: model.dismissal.isActive),
            chromeLayout: model.chromeLayout,
            viewerGestures: { [model] in model.analysisGestureContext },
            onSingleTap: { model.toggleChrome() },
            onZoomChange: { scale in zoomChanged(scale) }
        )
        #else
        ZoomableImageView(
            image: image,
            fullPixelSize: loader.fullPixelSize,
            isCurrent: isCurrent,
            analysis: analysis,
            menuActions: ViewerMediaMenu.make(item: item, library: library, actions: mediaActions),
            onDoubleClick: { model.close() },
            onZoomChange: { scale in zoomChanged(scale) }
        )
        #endif
    }

    private func zoomChanged(_ scale: CGFloat) {
        guard isCurrent else { return }
        model.setZoomed(scale > ViewerMath.zoomedThreshold)
        if scale > Metrics.Viewer.Math.fullResolutionZoom, !wantsFullResolution { wantsFullResolution = true }
    }
}

// MARK: - Video

struct VideoPageView: View {
    let item: MediaItem

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @State private var poster: CGImage?
    /// The edit `poster` was taken with.
    @State private var posterEdit: String?
    @State private var isUnavailable = false
    /// The paused frame and its Live Text / subject analysis; dropped as soon as playback resumes.
    @State private var frameAnalysis: (analysis: ImageAnalysis, size: CGSize)?
    #if os(macOS)
    @Environment(\.mediaActions) private var mediaActions
    #endif
    /// Bumped to rebuild the player after it was released for an eject that did not happen.
    @State private var reloadToken = 0

    private struct LoadKey: Hashable {
        var isCurrent: Bool
        var isReachable: Bool
        var reloadToken: Int
        /// The video's trim: a new one (Done or Revert in the editor) restarts the player
        /// and takes a new poster.
        var edit: String?
    }

    private var isCurrent: Bool { model.currentItem?.id == item.id }

    private var loadKey: LoadKey {
        LoadKey(isCurrent: isCurrent,
                isReachable: library.status(of: item.sourceID) != .disconnected && library.url(for: item) != nil,
                reloadToken: reloadToken,
                edit: editKey)
    }

    private var playback: VideoPlayback? {
        guard isCurrent, let playback = model.playback, playback.itemID == item.id else { return nil }
        return playback
    }

    /// Reading the activity's revision makes the page notice a saved or reverted trim.
    private var editKey: String? {
        _ = EditActivity.shared.revision
        return EditStore.shared.editKey(for: item)
    }

    private struct FrameKey: Hashable {
        var mayAnalyze: Bool
        /// Where the video stands: a seek while paused is a new frame.
        var time: Double
    }

    private var frameKey: FrameKey {
        guard let playback else { return FrameKey(mayAnalyze: false, time: 0) }
        let may = ViewerImageAnalysisRules.mayAnalyzeVideoFrame(
            isSupported: ViewerImageAnalyzer.isSupported, isCurrent: isCurrent, isPlaying: playback.isPlaying,
            isScrubbing: playback.isScrubbing, hasStarted: playback.hasStarted || Self.showsPausedFirstFrame,
            failed: playback.failed)
        return FrameKey(mayAnalyze: may, time: may ? playback.currentTime : 0)
    }

    var body: some View {
        ZStack {
            if isUnavailable {
                ViewerPlaceholder(kind: .disconnected, filename: item.filename)
            } else if playback?.failed == true {
                ViewerPlaceholder(kind: .unreadable, filename: item.filename)
            } else {
                // The poster stays underneath: the player layer is clear until its first frame.
                if let poster {
                    Image(decorative: poster, scale: 1)
                        .resizable()
                        .scaledToFit()
                }
                player
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .contentShape(Rectangle())
        .onTapGesture {
            // The frame overlay takes its own taps (it knows which are for Live Text).
            if !frameOverlayTakesTaps { model.toggleChrome() }
        }
        #endif
        .task(id: frameKey) {
            // Playing again, scrubbing, paging away: the frame's analysis goes at once.
            frameAnalysis = nil
            guard frameKey.mayAnalyze, let playback else { return }
            try? await Task.sleep(for: ViewerImageAnalysisRules.settleDelay)
            guard !Task.isCancelled, let frame = await playback.currentFrame(), !Task.isCancelled else { return }
            let result = try? await ViewerImageAnalyzer.analyze(frame)
            guard !Task.isCancelled, let result else { return }
            frameAnalysis = (result, CGSize(width: frame.width, height: frame.height))
        }
        .accessibilityElement()
        .accessibilityLabel("Video, \(item.filename)")
        .accessibilityValue(item.date.formatted(date: .long, time: .shortened))
        .onChange(of: playback?.failed) { _, failed in
            // A player error is often the first sign of a pulled drive (iOS sends no unmount
            // notice). If the source is gone, the task below swaps in the placeholder.
            if failed == true { library.refreshAvailability() }
        }
        #if os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willUnmountNotification)) { note in
            releaseForEject(of: note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)
        }
        #endif
        .task(id: loadKey) {
            guard loadKey.isReachable, let url = library.url(for: item) else {
                // Source disconnected: stop and let go of the file instead of leaving a
                // frozen frame with live controls (and an open file that blocks ejecting).
                if model.playback?.itemID == item.id { model.releasePlayback() }
                isUnavailable = true
                return
            }
            isUnavailable = false
            // Plays as soon as the page is the current one; a neighbour only shows its poster.
            if isCurrent { model.startPlayback(for: item, url: url) }
            if poster == nil || posterEdit != loadKey.edit {
                if DebugHooks.loadDelay > 0 { try? await Task.sleep(for: .seconds(DebugHooks.loadDelay)) }
                let image = await library.thumbnail(for: item, maxPixelSize: Metrics.Viewer.Pixels.videoPoster)
                if !Task.isCancelled {
                    poster = image
                    posterEdit = loadKey.edit
                }
            }
        }
    }
}

extension VideoPageView {
    /// The Mac opens a video paused on its first frame, with the system player's controls;
    /// iOS plays it at once and shows the poster until the first frame is drawn.
    fileprivate static var showsPausedFirstFrame: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    #if os(iOS)
    private var frameOverlayTakesTaps: Bool {
        frameAnalysis != nil && playback != nil
    }

    @ViewBuilder
    private var player: some View {
        if let playback {
            ViewerVideoPlayerView(player: playback.player)
                .opacity(playback.hasStarted ? 1 : 0)
        }
        if let frameAnalysis, playback != nil {
            VideoFrameAnalysisOverlay(
                analysis: frameAnalysis.analysis,
                videoSize: frameAnalysis.size,
                showsLiveTextButton: ViewerImageAnalysisRules.showsLiveTextButton(
                    chromeVisible: model.chromeVisible, infoShown: model.showInfo,
                    isDismissing: model.dismissal.isActive),
                chromeLayout: model.chromeLayout,
                viewerGestures: { [model] in model.analysisGestureContext },
                onSingleTap: { model.toggleChrome() })
        }
    }
    #else
    /// Width over height, from the file's dimensions or else the poster; nil while unknown.
    private var videoAspectRatio: CGFloat? {
        if let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 {
            return CGFloat(width) / CGFloat(height)
        }
        let size = posterSize
        return size.height > 0 ? size.width / size.height : nil
    }

    private var posterSize: CGSize {
        poster.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
    }

    /// The system player once there is one; until then the poster, with the same
    /// double-click and right-click as the player's overlay.
    @ViewBuilder
    private var player: some View {
        let menu = ViewerMediaMenu.make(item: item, library: library, actions: mediaActions)
        if let playback {
            ViewerVideoPlayerView(player: playback.player, analysis: frameAnalysis?.analysis,
                                  videoSize: frameAnalysis?.size ?? posterSize,
                                  menuActions: menu, onDoubleClick: { model.close() })
                // As large as the video itself: the system player draws black bars around
                // a letterboxed video, and its controls then sit on the picture.
                .aspectRatio(videoAspectRatio, contentMode: .fit)
        } else {
            VideoFrameAnalysisOverlay(analysis: nil, videoSize: posterSize, menuActions: menu,
                                      onDoubleClick: { model.close() })
        }
    }
    #endif
}

#if os(macOS)
private extension VideoPageView {
    /// The volume holding this video is about to be ejected: an open player would veto that.
    func releaseForEject(of volume: URL?) {
        guard let volume, let url = library.url(for: item), model.playback?.itemID == item.id else { return }
        let volumePath = volume.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(volumePath.hasSuffix("/") ? volumePath : volumePath + "/") else { return }
        model.releasePlayback()
        Task {
            // If the eject was refused after all, bring the player back.
            try? await Task.sleep(for: Metrics.Viewer.Timing.ejectRetry)
            library.refreshAvailability()
            reloadToken += 1
        }
    }
}
#endif

// MARK: - Placeholder

struct ViewerPlaceholder: View {
    enum Kind { case unreadable, disconnected }

    let kind: Kind
    let filename: String
    @Environment(ViewerModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label(kind == .unreadable ? "Can’t Open This File" : "Drive Not Connected",
                  systemImage: kind == .unreadable ? "exclamationmark.triangle" : "externaldrive.badge.xmark")
        } description: {
            Text(kind == .unreadable
                 ? "“\(filename)” is damaged or in a format that can’t be displayed."
                 : "Reconnect the drive that holds “\(filename)” to view it.")
        }
        // Mid-grey reads on both the light (chrome shown) and black (immersive) backdrops.
        .foregroundStyle(Color.gray)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .viewerTaps(model)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// What a tap or click on a page does where no richer view handles it: on iOS a tap
    /// shows or hides the chrome; on the Mac a single click does nothing and a double-click
    /// closes the viewer, as the back button does.
    func viewerTaps(_ model: ViewerModel) -> some View {
        contentShape(Rectangle())
            #if os(iOS)
            .onTapGesture { model.toggleChrome() }
            #else
            .onTapGesture(count: 2) { model.close() }
            #endif
    }
}
