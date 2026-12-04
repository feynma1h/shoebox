import Foundation

/// Maps sections of items onto rows of `columns` cells. Rows are numbered
/// globally (across sections) so a row index is a stable scroll target.
/// Building it is O(number of sections) integer arithmetic.
nonisolated struct GridLayout {
    struct Block: Identifiable {
        let id: String
        let title: String
        let range: Range<Int>
        let firstRow: Int
        let rowCount: Int

        var rows: Range<Int> { firstRow..<(firstRow + rowCount) }
    }

    let columns: Int
    let blocks: [Block]
    let rowCount: Int

    init(sections: [GridSection], columns: Int) {
        let columns = max(1, columns)
        var blocks: [Block] = []
        blocks.reserveCapacity(sections.count)
        var nextRow = 0
        for section in sections {
            let rows = (section.range.count + columns - 1) / columns
            blocks.append(Block(id: section.id, title: section.title, range: section.range, firstRow: nextRow, rowCount: rows))
            nextRow += rows
        }
        self.columns = columns
        self.blocks = blocks
        self.rowCount = nextRow
    }

    /// Indices of the items shown in global row `row` of `block`.
    func itemRange(row: Int, in block: Block) -> Range<Int> {
        let start = block.range.lowerBound + (row - block.firstRow) * columns
        return start..<min(start + columns, block.range.upperBound)
    }

    /// Global row showing item `index`; `sectionIndex` is the item's section.
    func row(forItem index: Int, sectionIndex: Int) -> Int {
        let block = blocks[sectionIndex]
        return block.firstRow + (index - block.range.lowerBound) / columns
    }
}
