import Foundation

/// The grid's selection of photos and videos, as in Photos.
///
/// - iPhone / iPad: Select enters select mode (`isSelecting`); a tap toggles a
///   cell, a drag across cells selects (or deselects) a range.
/// - Mac: a click selects one item, ⌘-click toggles, ⇧-click and ⇧-arrows extend
///   a range from the anchor, the arrow keys move a single selection.
///
/// A plain value: the page owns it, and the grid and the toolbars get a binding.
nonisolated struct GridSelection: Equatable, Sendable {
    /// iOS select mode. Mac grids can always select.
    private(set) var isSelecting = false
    private(set) var ids: Set<MediaItem.ID> = []
    /// Where a ⇧-click or ⇧-arrow range starts.
    private(set) var anchor: MediaItem.ID?
    /// The item last clicked, toggled or reached with the keyboard: arrows move from it.
    private(set) var lead: MediaItem.ID?
    private var drag: Drag?

    private struct Drag: Equatable, Sendable {
        /// The selection before the drag began: cells the drag leaves again go back to it.
        var base: Set<MediaItem.ID>
        var start: Int
        /// The drag selects (it began on an unselected cell) or deselects.
        var adds: Bool
    }

    var isEmpty: Bool { ids.isEmpty }
    var count: Int { ids.count }
    var isDragging: Bool { drag != nil }

    func contains(_ id: MediaItem.ID) -> Bool { ids.contains(id) }

    // MARK: Select mode (iOS)

    mutating func beginSelecting() {
        isSelecting = true
    }

    /// Leaves select mode with nothing selected (Cancel, or after Delete / Duplicate).
    mutating func endSelecting() {
        isSelecting = false
        clear()
    }

    // MARK: Clicks and taps

    /// A plain click: just this item.
    mutating func selectOnly(_ id: MediaItem.ID) {
        ids = [id]
        anchor = id
        lead = id
    }

    /// A tap in select mode, or a ⌘-click.
    mutating func toggle(_ id: MediaItem.ID) {
        if ids.remove(id) == nil { ids.insert(id) }
        anchor = id
        lead = id
    }

    /// ⇧-click or ⇧-arrow: the range from the anchor to `index` replaces the range
    /// from the anchor to the previous lead (as in the Finder), so going back
    /// shrinks it; whatever was selected outside that range stays.
    mutating func extend(to index: Int, in items: [MediaItem]) {
        guard items.indices.contains(index) else { return }
        guard let anchor, let anchorIndex = items.firstIndex(where: { $0.id == anchor }) else {
            selectOnly(items[index].id)
            return
        }
        if let lead, let leadIndex = items.firstIndex(where: { $0.id == lead }) {
            ids.subtract(Self.ids(in: items, between: anchorIndex, and: leadIndex))
        }
        ids.formUnion(Self.ids(in: items, between: anchorIndex, and: index))
        self.lead = items[index].id
    }

    mutating func selectAll(_ items: [MediaItem]) {
        ids = Set(items.map(\.id))
        if !(lead.map(ids.contains) ?? false) { lead = items.last?.id }
        if !(anchor.map(ids.contains) ?? false) { anchor = items.first?.id }
    }

    /// Deselects everything (staying in select mode).
    mutating func clear() {
        ids = []
        anchor = nil
        lead = nil
        drag = nil
    }

    // MARK: Swipe to select (iOS)

    /// A drag across the grid began on `items[index]`: it selects the cells it
    /// passes over, or deselects them if that cell was selected.
    mutating func beginDrag(at index: Int, in items: [MediaItem]) {
        guard items.indices.contains(index) else { return }
        drag = Drag(base: ids, start: index, adds: !ids.contains(items[index].id))
        updateDrag(to: index, in: items)
    }

    /// The drag is now over `items[index]`: everything between its first cell and
    /// this one is (de)selected; cells it has left again are as they were.
    mutating func updateDrag(to index: Int, in items: [MediaItem]) {
        guard let drag, items.indices.contains(index) else { return }
        let range = Self.ids(in: items, between: drag.start, and: index)
        ids = drag.adds ? drag.base.union(range) : drag.base.subtracting(range)
        anchor = items[drag.start].id
        lead = items[index].id
    }

    mutating func endDrag() {
        drag = nil
    }

    // MARK: Changes to the grid

    /// Drops what is no longer in the grid (deleted, gone with its drive, or hidden
    /// by a filter or search). Returns whether anything was dropped.
    @discardableResult
    mutating func prune(keeping items: [MediaItem]) -> Bool {
        guard !ids.isEmpty || anchor != nil || lead != nil else { return false }
        let present = Set(items.map(\.id))
        let kept = ids.intersection(present)
        let changed = kept.count != ids.count
        ids = kept
        if let anchor, !present.contains(anchor) { self.anchor = nil }
        if let lead, !present.contains(lead) { self.lead = nil }
        if drag != nil, changed { drag = nil }
        return changed
    }

    /// The selected items, in grid order.
    func selectedItems(in items: [MediaItem]) -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        return items.filter { ids.contains($0.id) }
    }

    private static func ids(in items: [MediaItem], between a: Int, and b: Int) -> Set<MediaItem.ID> {
        Set(items[min(a, b)...max(a, b)].lazy.map(\.id))
    }
}
