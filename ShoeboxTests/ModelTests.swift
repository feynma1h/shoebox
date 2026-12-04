import Foundation
import Testing
@testable import Shoebox

struct ModelTests {
    @Test func mediaItemPathHelpers() {
        let source = UUID()
        let item = MediaItem(sourceID: source, relativePath: "2024/Trip/IMG_0001.HEIC", kind: .photo, fileSize: 1, date: .now, modificationDate: .now)
        #expect(item.filename == "IMG_0001.HEIC")
        #expect(item.folderPath == "2024/Trip")
        #expect(item.id == "\(source.uuidString)/2024/Trip/IMG_0001.HEIC")

        let rootItem = MediaItem(sourceID: source, relativePath: "a.jpg", kind: .photo, fileSize: 1, date: .now, modificationDate: .now)
        #expect(rootItem.folderPath == "")
    }
}
