import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Copy: puts an original file on the system pasteboard, kept to this device
/// (iOS `localOnly`, macOS `currentHostOnly`) so Universal Clipboard never
/// carries it to another one.
nonisolated enum MediaPasteboard {
    static func copy(_ item: MediaItem, at url: URL) async throws {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
            ?? (item.kind == .photo ? .image : .movie)
        // A photo goes on as image data, which any app can paste. The file is
        // read on a drive queue, never on the main actor.
        let data: Data? = item.kind == .photo
            ? try await DriveIO.run(on: DriveIO.media) { _ in Result { try Data(contentsOf: url) } }.get()
            : nil
        await write(data: data, type: type, url: url, kind: item.kind)
    }

    @MainActor
    private static func write(data: Data?, type: UTType, url: URL, kind: MediaKind) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let entry = NSPasteboardItem()
        // The file itself (the Finder pastes a copy of it) plus, for photos,
        // the image data for apps that take pictures rather than files.
        entry.setString(url.absoluteString, forType: .fileURL)
        if let data { entry.setData(data, forType: NSPasteboard.PasteboardType(type.identifier)) }
        pasteboard.writeObjects([entry])
        #elseif canImport(UIKit)
        let pasteboard = UIPasteboard.general
        if let data {
            pasteboard.setItems([[type.identifier: data]], options: [.localOnly: true])
        } else {
            // Videos can be large: the file is handed over when an app pastes it, not now.
            let provider = NSItemProvider()
            provider.suggestedName = url.deletingPathExtension().lastPathComponent
            provider.registerFileRepresentation(for: type, visibility: .all, openInPlace: false) { completion in
                completion(url, false, nil)
                return nil
            }
            pasteboard.setItemProviders([provider], localOnly: true, expirationDate: nil)
        }
        #endif
    }
}
