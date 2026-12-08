import Foundation
import Testing
@testable import Shoebox

struct BrowserSubtitleTests {
    private let source = UUID()

    private func folders(_ counts: Int...) -> [FolderNode] {
        counts.enumerated().map { index, count in
            FolderNode(sourceID: source, path: "Trips/\(index)", itemCount: count, cover: nil)
        }
    }

    private func text(_ items: Int, _ filter: MediaFilter = .all, _ folders: [FolderNode] = [], contents: Bool = true) -> String {
        BrowserSubtitle.text(itemCount: items, filter: filter, folders: folders, showsFolderContents: contents)
    }

    @Test func itemsOnly() {
        #expect(text(40) == "40 Items")
        #expect(text(1) == "1 Item")
        #expect(text(0) == "0 Items")
        #expect(text(12, .photos) == "12 Photos")
        #expect(text(1, .photos) == "1 Photo")
        #expect(text(3, .videos) == "3 Videos")
        #expect(text(1, .videos) == "1 Video")
    }

    @Test func foldersOnlyCountWhatIsInside() {
        #expect(text(0, .all, folders(100, 20, 8)) == "3 Folders · 128 Items")
        #expect(text(0, .all, folders(1)) == "1 Folder · 1 Item")
        // Empty subfolders, or a filter or search narrowing the page: no unfiltered total.
        #expect(text(0, .all, folders(0, 0)) == "2 Folders")
        #expect(text(0, .photos, folders(100, 20, 8), contents: false) == "3 Folders")
    }

    @Test func itemsAndFolders() {
        #expect(text(40, .all, folders(5, 5, 5)) == "40 Items · 3 Folders")
        #expect(text(1, .all, folders(5)) == "1 Item · 1 Folder")
        // Include Subfolders: the item count is already recursive.
        #expect(text(168, .all, folders(100, 20, 8)) == "168 Items · 3 Folders")
        #expect(text(12, .photos, folders(100, 20, 8), contents: false) == "12 Photos · 3 Folders")
    }
}
