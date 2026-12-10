import CoreGraphics
import Foundation
import ImageIO
import Observation

nonisolated struct DecodedImage: Sendable {
    let image: CGImage
    /// Pixel size of the file itself with its EXIF orientation applied.
    let fullPixelSize: CGSize
}

/// ImageIO decoding, always off the main actor.
nonisolated enum ViewerImageDecoder {
    /// Upper bound for a "full resolution" bitmap so one gigantic scan cannot exhaust memory.
    static let maxFullResolutionPixels = Metrics.Viewer.Pixels.maxFullResolution

    /// Decodes `url` downsampled so its longest side is at most `maxPixelSize`,
    /// orientation applied, colour space preserved. nil for unreadable files.
    ///
    /// With an edit `recipe`, the result is the edited picture: `maxPixelSize` and
    /// `fullPixelSize` then refer to the edited (cropped, rotated) image.
    @concurrent
    static func decode(url: URL, maxPixelSize: Int, recipe: EditRecipe? = nil) async -> DecodedImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let sourceFull = orientedPixelSize(of: source)
        var decodeSize = maxPixelSize
        var outputFull = sourceFull
        if let recipe, let sourceFull {
            // Scale the request from edited pixels back to source pixels.
            let edited = EditGeometry.outputSize(source: sourceFull, recipe: recipe)
            let scale = Double(maxPixelSize) / max(edited.width, edited.height)
            decodeSize = min(Int((max(sourceFull.width, sourceFull.height) * scale).rounded(.up)),
                             Int(max(sourceFull.width, sourceFull.height)))
            outputFull = edited
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(decodeSize, 1),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if let recipe {
            guard let rendered = EditRenderer.render(image, recipe: recipe) else { return nil }
            image = rendered
            if outputFull == nil { outputFull = CGSize(width: image.width, height: image.height) }
        }
        let full = outputFull ?? CGSize(width: image.width, height: image.height)
        return DecodedImage(image: image, fullPixelSize: full)
    }

    private static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)
            .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored: return CGSize(width: height, height: width)
        default: return CGSize(width: width, height: height)
        }
    }
}

/// Loads one photo in tiers: grid thumbnail → screen-sized → full resolution (on zoom).
@Observable
final class PhotoLoader {
    enum Phase { case loading, loaded, failed, disconnected }

    private(set) var image: CGImage?
    private(set) var phase = Phase.loading
    private(set) var fullPixelSize: CGSize?
    /// True while `image` is only the low-quality grid thumbnail.
    @ObservationIgnored private var isPreview = true
    /// The file produced a thumbnail but will not decode properly; do not keep retrying.
    @ObservationIgnored private var decodeFailed = false
    /// Fingerprint of the edit that `image` shows (nil = the plain file).
    @ObservationIgnored private var shownEdit: String?

    /// True when the item is shown with an edit recipe applied (the "Edited" flag).
    private(set) var isEdited = false

    /// Loads, then stays: an edit saved or reverted while the page is up renders it again.
    func load(item: MediaItem, library: Library, viewSize: CGSize, displayScale: CGFloat, wantsFullResolution: Bool) async {
        while !Task.isCancelled {
            await loadOnce(item: item, library: library, viewSize: viewSize, displayScale: displayScale,
                           wantsFullResolution: wantsFullResolution)
            if Task.isCancelled { return }
            await EditStore.shared.waitForChange(of: item.id)
        }
    }

    private func loadOnce(item: MediaItem, library: Library, viewSize: CGSize, displayScale: CGFloat, wantsFullResolution: Bool) async {
        guard viewSize.width > 0, viewSize.height > 0 else { return }
        let recipe = EditStore.shared.recipe(for: item)
        let edit = recipe?.digest
        isEdited = recipe != nil
        if edit != shownEdit, image != nil {
            // The look changed: what is on screen stays until the new rendering replaces it.
            isPreview = true
            fullPixelSize = nil
            decodeFailed = false
        }
        if DebugHooks.loadDelay > 0, image == nil {
            try? await Task.sleep(for: .seconds(DebugHooks.loadDelay))
            if Task.isCancelled { return }
        }
        guard let url = library.url(for: item) else {
            image = nil
            isPreview = true
            decodeFailed = false
            phase = .disconnected
            return
        }
        if phase == .disconnected { phase = .loading }
        if decodeFailed { return }

        if image == nil {
            let thumbnail = await library.thumbnail(for: item, maxPixelSize: Metrics.Viewer.Pixels.preview)
            if Task.isCancelled { return }
            if let thumbnail, image == nil {
                image = thumbnail
                shownEdit = edit
                isPreview = true
                phase = .loaded
            }
        } else {
            // Size / zoom changes arrive in bursts (rotation, inspector animation): settle first.
            try? await Task.sleep(for: Metrics.Viewer.Timing.decodeSettle)
            if Task.isCancelled { return }
        }

        let reference = fullPixelSize ?? image.map { CGSize(width: $0.width, height: $0.height) } ?? viewSize
        var desired = ViewerMath.fitPixelTarget(imageSize: reference, viewSize: viewSize, displayScale: displayScale)
        if wantsFullResolution, let fullPixelSize {
            desired = max(desired, ViewerMath.fullPixelTarget(fullSize: fullPixelSize, maxPixels: ViewerImageDecoder.maxFullResolutionPixels))
        }
        let current = isPreview ? 0 : image.map { max($0.width, $0.height) } ?? 0
        let fullLongSide = fullPixelSize.map { Int(max($0.width, $0.height)) }
        guard let target = ViewerMath.decodeTarget(currentLongSide: current, desiredLongSide: desired, fullLongSide: fullLongSide) else { return }

        let decoded = await ViewerImageDecoder.decode(url: url, maxPixelSize: target, recipe: recipe)
        if Task.isCancelled { return }
        if let decoded {
            image = decoded.image
            shownEdit = edit
            fullPixelSize = decoded.fullPixelSize
            isPreview = false
            phase = .loaded
        } else {
            // A failed read is often the first sign that the drive was pulled (iOS sends no
            // unmount notice): check before condemning the file, so it loads again on reconnect.
            library.refreshAvailability()
            if library.url(for: item) == nil || library.status(of: item.sourceID) == .disconnected {
                image = nil
                isPreview = true
                phase = .disconnected
            } else {
                decodeFailed = true
                if image == nil { phase = .failed }
            }
        }
    }
}
