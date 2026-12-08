import AVFoundation
import Foundation

extension Library {
    /// The video editor's Save as Copy: exports the part of `item` that `trim` keeps
    /// next to the original as "Name copy.ext" (passing the samples through untouched
    /// when the format allows, so nothing is re-encoded). The original and its own trim
    /// are left alone. The copy keeps the original's dates, so it sorts beside it.
    @discardableResult
    func saveTrimmedCopy(of item: MediaItem, trim: VideoTrim) async throws -> MediaItem {
        guard item.kind == .video,
              let source = sources.first(where: { $0.id == item.sourceID }),
              let root = rootURL(of: item.sourceID) else { throw MediaActionError.unavailable }
        let access = writeAccess(for: item.sourceID)
        guard access.isAllowed else {
            throw MediaActionError.notAllowed(access, sourceID: item.sourceID, sourceName: source.name)
        }
        let original = root.appending(path: item.relativePath, directoryHint: .notDirectory)
        let exported = try await VideoTrimExport.export(sourceURL: original, trim: trim)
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
            pixelWidth: item.pixelWidth,
            pixelHeight: item.pixelHeight,
            duration: exported.duration
        )
        applyLocalChange(upserts: [IndexEntry(item: copy, isRefined: false)], for: item.sourceID)
        return copy
    }
}

/// Writes the trimmed part of a video to a temporary file with `AVAssetExportSession`.
nonisolated enum VideoTrimExport {
    struct Exported: Sendable {
        /// In a temporary folder of its own, which `placeEditedCopy` removes.
        let url: URL
        let fileExtension: String
        let duration: Double
    }

    enum ExportError: LocalizedError {
        case unsupported

        var errorDescription: String? {
            "This video’s format can’t be trimmed into a copy."
        }
    }

    @concurrent
    static func export(sourceURL: URL, trim: VideoTrim) async throws -> Exported {
        // Local file only: never follow references a movie file may carry.
        let asset = AVURLAsset.localOnly(url: sourceURL)
        let length = try await asset.load(.duration)
        guard length.isNumeric, length.seconds > 0 else { throw ExportError.unsupported }
        let range = trim.clamped(toDuration: length.seconds)

        // The original's container when possible (MOV stays MOV, MP4 stays MP4).
        let preferred = fileType(forExtension: sourceURL.pathExtension)
        var chosen: (preset: String, type: AVFileType)?
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            for type in [preferred, .mov, .mp4] where await AVAssetExportSession.compatibility(
                ofExportPreset: preset, with: asset, outputFileType: type) {
                chosen = (preset, type)
                break
            }
            if chosen != nil { break }
        }
        guard let chosen, let session = AVAssetExportSession(asset: asset, presetName: chosen.preset) else {
            throw ExportError.unsupported
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 600),
                                        end: CMTime(seconds: range.end, preferredTimescale: 600))
        session.shouldOptimizeForNetworkUse = false

        let ext = fileExtension(for: chosen.type)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Shoebox-Trim-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: "Trimmed.\(ext)", directoryHint: .notDirectory)
        do {
            try await session.export(to: output, as: chosen.type)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let exported = AVURLAsset.localOnly(url: output)
        let duration = (try? await exported.load(.duration)).map(\.seconds) ?? range.length
        return Exported(url: output, fileExtension: ext, duration: duration)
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
