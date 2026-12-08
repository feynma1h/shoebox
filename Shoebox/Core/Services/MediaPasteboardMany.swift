import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Copy of several photos and videos at once, kept to this device like the
/// single Copy. Nothing is read up front: the files are handed over when an
/// app pastes them, so a large selection costs nothing until then.
extension MediaPasteboard {
    nonisolated struct File: Sendable {
        let item: MediaItem
        let url: URL

        var type: UTType {
            UTType(filenameExtension: url.pathExtension.lowercased()) ?? (item.kind == .photo ? .image : .movie)
        }
    }

    @MainActor
    static func copy(_ files: [File]) {
        #if os(macOS)
        // File URLs, which the Finder, Mail and most apps paste as the files themselves.
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects(files.map { $0.url as NSURL })
        #elseif canImport(UIKit)
        let providers = files.map { file in
            let provider = NSItemProvider()
            provider.suggestedName = file.url.deletingPathExtension().lastPathComponent
            let url = file.url
            provider.registerFileRepresentation(for: file.type, visibility: .all, openInPlace: false) { completion in
                completion(url, false, nil)
                return nil
            }
            return provider
        }
        UIPasteboard.general.setItemProviders(providers, localOnly: true, expirationDate: nil)
        #endif
    }
}
