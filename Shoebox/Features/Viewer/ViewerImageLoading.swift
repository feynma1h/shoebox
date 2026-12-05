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
    #if os(macOS)
    static let maxFullResolutionPixels = 80_000_000
    #else
    static let maxFullResolutionPixels = 40_000_000
    #endif

    /// Decodes `url` downsampled so its longest side is at most `maxPixelSize`,
    /// orientation applied, colour space preserved. nil for unreadable files.
    @concurrent
    static func decode(url: URL, maxPixelSize: Int) async -> DecodedImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 16),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let full = orientedPixelSize(of: source) ?? CGSize(width: image.width, height: image.height)
        return DecodedImage(image: image, fullPixelSize: full)
    }

    private static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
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

    func load(item: MediaItem, library: Library, viewSize: CGSize, displayScale: CGFloat, wantsFullResolution: Bool) async {
        guard viewSize.width > 0, viewSize.height > 0 else { return }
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
            let thumbnail = await library.thumbnail(for: item, maxPixelSize: 512)
            if Task.isCancelled { return }
            if let thumbnail, image == nil {
                image = thumbnail
                isPreview = true
                phase = .loaded
            }
        } else {
            // Size / zoom changes arrive in bursts (rotation, inspector animation): settle first.
            try? await Task.sleep(for: .milliseconds(120))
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

        let decoded = await ViewerImageDecoder.decode(url: url, maxPixelSize: target)
        if Task.isCancelled { return }
        if let decoded {
            image = decoded.image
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
