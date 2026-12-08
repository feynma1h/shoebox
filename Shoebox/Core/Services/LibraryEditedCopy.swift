import Foundation

extension Library {
    /// The editor's Save as Copy: renders `item` with `recipe` at full resolution and
    /// writes it next to the original as "Name copy.ext" (the format follows the
    /// rendering: JPEG, HEIC or PNG). The original and its own edit are left alone.
    /// The copy keeps the original's dates, so it sorts beside it.
    @discardableResult
    func saveEditedCopy(of item: MediaItem, recipe: EditRecipe) async throws -> MediaItem {
        guard let source = sources.first(where: { $0.id == item.sourceID }),
              let root = rootURL(of: item.sourceID) else { throw MediaActionError.unavailable }
        let access = writeAccess(for: item.sourceID)
        guard access.isAllowed else {
            throw MediaActionError.notAllowed(access, sourceID: item.sourceID, sourceName: source.name)
        }
        let original = root.appending(path: item.relativePath, directoryHint: .notDirectory)
        guard let rendered = await EditImageIO.renderEditedImage(sourceURL: original, recipe: recipe) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: item.filename])
        }
        let ext = rendered.type.preferredFilenameExtension ?? "jpg"
        let written = try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.placeEditedCopy(rendered.url, nextTo: original, extension: ext) }
        }.get()

        let folder = item.folderPath
        let name = written.url.lastPathComponent
        let copy = MediaItem(
            sourceID: item.sourceID,
            relativePath: folder.isEmpty ? name : "\(folder)/\(name)",
            kind: .photo,
            fileSize: written.size,
            date: item.date,
            modificationDate: written.modificationDate,
            pixelWidth: Int(rendered.pixelSize.width),
            pixelHeight: Int(rendered.pixelSize.height)
        )
        applyLocalChange(upserts: [IndexEntry(item: copy, isRefined: false)], for: item.sourceID)
        return copy
    }
}

extension MediaFileOperations {
    nonisolated struct PlacedFile: Sendable {
        let url: URL
        let size: Int64
        let modificationDate: Date
    }

    /// Moves the rendered file at `temporary` next to `original` under the next free
    /// "Name copy.ext" name, with the original's creation and modification dates, and
    /// removes the temporary folder it came in.
    nonisolated static func placeEditedCopy(_ temporary: URL, nextTo original: URL, extension ext: String) throws -> PlacedFile {
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary.deletingLastPathComponent()) }
        let folder = original.deletingLastPathComponent()
        let stem = original.deletingPathExtension().lastPathComponent
        let attributes = try manager.attributesOfItem(atPath: original.path(percentEncoded: false))
        while true {
            let name = duplicateName(for: "\(stem).\(ext)") { candidate in
                manager.fileExists(atPath: folder.appending(path: candidate, directoryHint: .notDirectory).path(percentEncoded: false))
            }
            let target = folder.appending(path: name, directoryHint: .notDirectory)
            do {
                try manager.copyItem(at: temporary, to: target)
            } catch CocoaError.fileWriteFileExists {
                continue // taken in between: try the next name
            }
            var dates: [FileAttributeKey: Any] = [:]
            dates[.creationDate] = attributes[.creationDate]
            dates[.modificationDate] = attributes[.modificationDate]
            try? manager.setAttributes(dates, ofItemAtPath: target.path(percentEncoded: false))
            let written = try manager.attributesOfItem(atPath: target.path(percentEncoded: false))
            return PlacedFile(
                url: target,
                size: (written[.size] as? NSNumber)?.int64Value ?? 0,
                modificationDate: written[.modificationDate] as? Date ?? .now
            )
        }
    }
}
