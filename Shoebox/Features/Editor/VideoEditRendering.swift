import AVFoundation
import CoreImage
import Foundation

/// Applies a recipe's picture edits (Adjust, Filters, Crop) to a video, frame by frame,
/// with the same Core Image chain as photos (`EditRenderer`). Used by the editor's
/// preview, the viewer's playback and the video Save as Copy.
nonisolated enum VideoEditRendering {
    /// Whether `recipe` changes the picture of a video (trim and mute do not).
    static func changesPicture(_ recipe: EditRecipe) -> Bool {
        !recipe.isIdentity
    }

    /// The picture part of a recipe: what a video composition depends on.
    static func pictureRecipe(_ recipe: EditRecipe) -> EditRecipe {
        var picture = recipe
        picture.trim = nil
        picture.isMuted = false
        return picture
    }

    /// The upright size of the video's first video track, or nil when it has none.
    static func displaySize(of asset: AVAsset) async -> CGSize? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let size = natural.applying(transform)
        return CGSize(width: abs(size.width), height: abs(size.height))
    }

    /// A video composition that renders `recipe` over `asset`, sized to the edited
    /// (cropped, turned) picture; nil when the recipe leaves the picture alone or the
    /// asset has no video.
    static func composition(for asset: AVAsset, recipe: EditRecipe) async -> AVVideoComposition? {
        let picture = pictureRecipe(recipe)
        guard changesPicture(picture), let size = await displaySize(of: asset), size.width > 0 else { return nil }
        let filtered: AVVideoComposition
        do {
            filtered = try await AVVideoComposition(applyingFiltersTo: asset) { parameters in
                let source = parameters.sourceImage
                let moved = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX,
                                                                     y: -source.extent.minY))
                return AVCIImageFilteringResult(resultImage: EditRenderer.apply(picture, to: moved),
                                                ciContext: EditRenderer.context)
            }
        } catch {
            return nil
        }
        let output = EditGeometry.outputSize(source: size, recipe: picture)
        // The same composition with the edited picture's size (even, as encoders like it).
        let configuration = AVVideoComposition.Configuration(
            customVideoCompositorClass: filtered.customVideoCompositorClass,
            frameDuration: filtered.frameDuration,
            instructions: filtered.instructions,
            renderScale: filtered.renderScale,
            renderSize: CGSize(width: max(2, (output.width / 2).rounded() * 2),
                               height: max(2, (output.height / 2).rounded() * 2)),
            sourceTrackIDForFrameTiming: filtered.sourceTrackIDForFrameTiming
        )
        return AVVideoComposition(configuration: configuration)
    }
}
