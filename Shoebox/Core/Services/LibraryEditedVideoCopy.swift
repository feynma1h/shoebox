import AVFoundation
import Foundation

extension Library {
    /// The video editor's Save as Copy: exports `item` as `recipe` makes it (its trim,
    /// picture edits and mute) next to the original as "Name copy.ext". When only the
    /// trim or the sound changes, the samples are passed through untouched; picture
    /// edits are rendered and encoded again. The original and its own edit are left
    /// alone. The copy keeps the original's dates, so it sorts beside it.
    @discardableResult
    func saveEditedVideoCopy(of item: MediaItem, recipe: EditRecipe) async throws -> MediaItem {
        guard item.kind == .video,
              let source = sources.first(where: { $0.id == item.sourceID }),
              let root = rootURL(of: item.sourceID) else { throw MediaActionError.unavailable }
        let access = writeAccess(for: item.sourceID)
        guard access.isAllowed else {
            throw MediaActionError.notAllowed(access, sourceID: item.sourceID, sourceName: source.name)
        }
        let original = root.appending(path: item.relativePath, directoryHint: .notDirectory)
        let exported = try await VideoEditExport.export(sourceURL: original, recipe: recipe)
        // Same container: keep the original's spelling of the extension ("MOV").
        let ext = original.pathExtension.lowercased() == exported.fileExtension ? original.pathExtension : exported.fileExtension
        let written = try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.placeEditedCopy(exported.url, nextTo: original, extension: ext) }
        }.get()

        let folder = item.folderPath
        let name = written.url.lastPathComponent
        let copy = MediaItem(
            sourceID: item.sourceID,
            relativePath: folder.isEmpty ? name : "\(folder)/\(name)",
            kind: .video,
            fileSize: written.size,
            date: item.date,
            modificationDate: written.modificationDate,
            pixelWidth: exported.pixelSize.map { Int($0.width) } ?? item.pixelWidth,
            pixelHeight: exported.pixelSize.map { Int($0.height) } ?? item.pixelHeight,
            duration: exported.duration
        )
        applyLocalChange(upserts: [IndexEntry(item: copy, isRefined: false)], for: item.sourceID)
        return copy
    }
}

/// Writes a video as a recipe makes it to a temporary file with `AVAssetExportSession`.
nonisolated enum VideoEditExport {
    struct Exported: Sendable {
        /// In a temporary folder of its own, which `placeEditedCopy` removes.
        let url: URL
        let fileExtension: String
        let duration: Double
        /// The picture's size when the picture was edited, else nil (unchanged).
        let pixelSize: CGSize?
    }

    enum ExportError: LocalizedError {
        case unsupported

        var errorDescription: String? {
            "This video’s format can’t be saved as an edited copy."
        }
    }

    @concurrent
    static func export(sourceURL: URL, recipe: EditRecipe) async throws -> Exported {
        // Local file only: never follow references a movie file may carry.
        let asset = AVURLAsset.localOnly(url: sourceURL)
        let length = try await asset.load(.duration)
        guard length.isNumeric, length.seconds > 0 else { throw ExportError.unsupported }
        let range = (recipe.trim ?? .full(length.seconds)).clamped(toDuration: length.seconds)
        let timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 600),
                                    end: CMTime(seconds: range.end, preferredTimescale: 600))

        // Muted: a composition of the video tracks alone, over the trimmed range.
        let exportAsset: AVAsset
        let exportRange: CMTimeRange
        if recipe.isMuted {
            let composition = AVMutableComposition()
            for track in try await asset.loadTracks(withMediaType: .video) {
                guard let target = composition.addMutableTrack(withMediaType: .video,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try target.insertTimeRange(timeRange, of: track, at: .zero)
                target.preferredTransform = try await track.load(.preferredTransform)
            }
            exportAsset = composition
            exportRange = CMTimeRange(start: .zero, duration: timeRange.duration)
        } else {
            exportAsset = asset
            exportRange = timeRange
        }

        let videoComposition = await VideoEditRendering.composition(for: exportAsset, recipe: recipe)
        // Picture edits need encoding again; otherwise the samples pass through.
        let presets = videoComposition == nil
            ? [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
            : [AVAssetExportPresetHighestQuality]
        // The original's container when possible (MOV stays MOV, MP4 stays MP4).
        let preferred = fileType(forExtension: sourceURL.pathExtension)
        var chosen: (preset: String, type: AVFileType)?
        for preset in presets {
            for type in [preferred, .mov, .mp4] where await AVAssetExportSession.compatibility(
                ofExportPreset: preset, with: exportAsset, outputFileType: type) {
                chosen = (preset, type)
                break
            }
            if chosen != nil { break }
        }
        guard let chosen, let session = AVAssetExportSession(asset: exportAsset, presetName: chosen.preset) else {
            throw ExportError.unsupported
        }
        session.timeRange = exportRange
        session.videoComposition = videoComposition
        session.shouldOptimizeForNetworkUse = false

        let ext = fileExtension(for: chosen.type)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Shoebox-Video-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: "Edited.\(ext)", directoryHint: .notDirectory)
        do {
            try await session.export(to: output, as: chosen.type)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let exported = AVURLAsset.localOnly(url: output)
        let duration = (try? await exported.load(.duration)).map(\.seconds) ?? range.length
        return Exported(url: output, fileExtension: ext, duration: duration, pixelSize: videoComposition?.renderSize)
    }

    static func fileType(forExtension ext: String) -> AVFileType {
        switch ext.lowercased() {
        case "mp4": .mp4
        case "m4v": .m4v
        default: .mov
        }
    }

    static func fileExtension(for type: AVFileType) -> String {
        switch type {
        case .mp4: "mp4"
        case .m4v: "m4v"
        default: "mov"
        }
    }
}
