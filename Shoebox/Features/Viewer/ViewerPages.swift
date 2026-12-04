import SwiftUI

/// One page of the pager: a photo or a video.
struct ViewerPage: View {
    let item: MediaItem

    var body: some View {
        switch item.kind {
        case .photo: PhotoPageView(item: item)
        case .video: VideoPageView(item: item)
        }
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

    private struct LoadKey: Hashable {
        var pixelBucket: Int
        var wantsFullResolution: Bool
        var isReachable: Bool
    }

    private var isCurrent: Bool { model.currentItem?.id == item.id }

    private var loadKey: LoadKey {
        let longest = max(viewSize.width, viewSize.height) * displayScale
        return LoadKey(pixelBucket: Int(longest / 32),
                       wantsFullResolution: wantsFullResolution && isCurrent,
                       isReachable: library.status(of: item.sourceID) != .disconnected)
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
                    ZoomableImageView(
                        image: image,
                        fullPixelSize: loader.fullPixelSize,
                        isCurrent: isCurrent,
                        onSingleTap: { model.toggleChrome() },
                        onZoomChange: { scale in zoomChanged(scale) }
                    )
                    .accessibilityElement()
                    .accessibilityLabel("Photo, \(item.filename)")
                    .accessibilityValue(item.date.formatted(date: .long, time: .shortened))
                    .accessibilityAddTraits(.isImage)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { model.toggleChrome() }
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
    }

    private func zoomChanged(_ scale: CGFloat) {
        guard isCurrent else { return }
        model.setZoomed(scale > 1.01)
        if scale > 1.15, !wantsFullResolution { wantsFullResolution = true }
    }
}

// MARK: - Video

struct VideoPageView: View {
    let item: MediaItem

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @State private var poster: CGImage?
    @State private var isUnavailable = false
    /// Bumped to rebuild the player after it was released for an eject that did not happen.
    @State private var reloadToken = 0

    private struct LoadKey: Hashable {
        var isCurrent: Bool
        var isReachable: Bool
        var reloadToken: Int
    }

    private var isCurrent: Bool { model.currentItem?.id == item.id }

    private var loadKey: LoadKey {
        LoadKey(isCurrent: isCurrent,
                isReachable: library.status(of: item.sourceID) != .disconnected && library.url(for: item) != nil,
                reloadToken: reloadToken)
    }

    private var playback: VideoPlayback? {
        guard isCurrent, let playback = model.playback, playback.itemID == item.id else { return nil }
        return playback
    }

    var body: some View {
        ZStack {
            if isUnavailable {
                ViewerPlaceholder(kind: .disconnected, filename: item.filename)
            } else if playback?.failed == true {
                ViewerPlaceholder(kind: .unreadable, filename: item.filename)
            } else {
                if let poster {
                    Image(decorative: poster, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .opacity(playback?.hasStarted == true ? 0 : 1)
                }
                if let playback {
                    PlayerLayerView(player: playback.player)
                        .opacity(playback.hasStarted ? 1 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.toggleChrome() }
        .accessibilityElement()
        .accessibilityLabel("Video, \(item.filename)")
        .accessibilityValue(item.date.formatted(date: .long, time: .shortened))
        .overlay {
            if let playback, !playback.hasStarted, !playback.failed, !isUnavailable {
                Button {
                    model.playCurrentVideo()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 76, height: 76)
                        .background(.ultraThinMaterial, in: Circle())
                        .environment(\.colorScheme, .dark)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play video")
            }
        }
        .onChange(of: playback?.isPlaying) { _, playing in
            // Playback ran to the end: bring the controls back, like Photos.
            if playing == false, playback?.isAtEnd == true { model.chromeVisible = true }
        }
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
            // The player is created paused: nothing plays (and no sound is made) until the user asks.
            if isCurrent { model.preparePlayback(for: item, url: url) }
            if poster == nil {
                let image = await library.thumbnail(for: item, maxPixelSize: 1600)
                if !Task.isCancelled { poster = image }
            }
        }
    }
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
            try? await Task.sleep(for: .seconds(2))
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
        VStack(spacing: 10) {
            Image(systemName: kind == .unreadable ? "exclamationmark.triangle" : "externaldrive.badge.xmark")
                .font(.system(size: 44, weight: .light))
            Text(kind == .unreadable ? "Can’t Open This File" : "Drive Not Connected")
                .font(.title3.weight(.semibold))
            Text(kind == .unreadable
                 ? "“\(filename)” is damaged or in a format that can’t be displayed."
                 : "Reconnect the drive that holds “\(filename)” to view it.")
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        // Mid-grey reads on both the light (chrome shown) and black (immersive) backdrops.
        .foregroundStyle(Color.gray)
        .padding(32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.toggleChrome() }
        .accessibilityElement(children: .combine)
    }
}
