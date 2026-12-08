import Foundation

nonisolated extension MediaSort {
    /// Whether the order is chronological, so the Years and Months views make sense.
    var groupsByDate: Bool { self != .name }

    /// Whether `a` comes before `b` in this order: the same order `sorted(_:)` produces,
    /// for picking the first of a few items without sorting them (folder covers).
    func precedes(_ a: MediaItem, _ b: MediaItem) -> Bool {
        switch self {
        case .oldestFirst:
            return MediaIndex.precedes(a, b)
        case .newestFirst:
            return MediaIndex.precedes(b, a)
        case .recentlyModified:
            return a.modificationDate != b.modificationDate ? a.modificationDate > b.modificationDate : a.id < b.id
        case .name:
            let comparison = NaturalOrder.compareNames(a.relativePath, b.relativePath)
            return comparison != 0 ? comparison < 0 : a.id < b.id
        }
    }

    /// The date this order follows (and date sections are cut on).
    func sectionDate(of item: MediaItem) -> Date {
        self == .recentlyModified ? item.modificationDate : item.date
    }

    /// `items` in this order. Pure and O(n log n) at worst; callers with large
    /// lists run it off the main actor, once per change, never per frame.
    ///
    /// The library hands items back oldest-first already, so the two date-taken
    /// orders normally cost one verification pass (plus a reversal).
    func sorted(_ items: [MediaItem]) -> [MediaItem] {
        guard items.count > 1 else { return items }
        switch self {
        case .oldestFirst:
            return Self.oldestFirst(items)
        case .newestFirst:
            return Self.oldestFirst(items).reversed()
        case .recentlyModified:
            return items.sorted {
                $0.modificationDate != $1.modificationDate ? $0.modificationDate > $1.modificationDate : $0.id < $1.id
            }
        case .name:
            // Sort keys are derived once per item, not once per comparison.
            let keys = items.map { NaturalOrder.key(forPath: $0.relativePath) }
            var order = Array(items.indices)
            order.sort { a, b in
                let comparison = NaturalOrder.compare(keys[a], keys[b])
                return comparison != 0 ? comparison < 0 : items[a].id < items[b].id
            }
            return order.map { items[$0] }
        }
    }

    private static func oldestFirst(_ items: [MediaItem]) -> [MediaItem] {
        for index in 1..<items.count where MediaIndex.precedes(items[index], items[index - 1]) {
            return items.sorted(by: MediaIndex.precedes)
        }
        return items
    }
}

/// Finder-like ordering of file names on raw UTF-8: case-insensitive, with runs
/// of digits compared as numbers. Not locale-aware (accented letters sort after
/// "z"), which keeps a 100k-item sort fast and the result the same everywhere.
nonisolated enum NaturalOrder {
    private static let slash = UInt8(ascii: "/")
    private static let zero = UInt8(ascii: "0")
    private static let nine = UInt8(ascii: "9")

    /// Sort key of the last component of a "/"-separated path.
    static func key(forPath path: String) -> [UInt8] {
        let utf8 = path.utf8
        let start = utf8.lastIndex(of: slash).map { utf8.index(after: $0) } ?? utf8.startIndex
        return Array(String(path[start...]).lowercased().utf8)
    }

    /// `compare(key(forPath: a), key(forPath: b))` without building the keys when both
    /// file names are ASCII (case is folded in place), which is nearly always.
    static func compareNames(_ a: String, _ b: String) -> Int {
        var a = a, b = b
        let fast: Int? = a.withUTF8 { pa in
            b.withUTF8 { pb in
                let na = UnsafeBufferPointer(rebasing: pa[lastComponentStart(pa)...])
                let nb = UnsafeBufferPointer(rebasing: pb[lastComponentStart(pb)...])
                guard isASCII(na), isASCII(nb) else { return nil }
                return compare(na, nb, foldingCase: true)
            }
        }
        if let fast { return fast }
        return compare(key(forPath: a), key(forPath: b))
    }

    /// Negative when `a` sorts before `b`, positive when after, 0 when equivalent.
    static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in compare(pa, pb, foldingCase: false) }
        }
    }

    private static func lastComponentStart(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        bytes.lastIndex(of: slash).map { $0 + 1 } ?? 0
    }

    private static func isASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        bytes.allSatisfy { $0 < 0x80 }
    }

    private static func compare(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>, foldingCase: Bool) -> Int {
        @inline(__always) func at(_ bytes: UnsafeBufferPointer<UInt8>, _ index: Int) -> UInt8 {
            let byte = bytes[index]
            return foldingCase && byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte
        }
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if isDigit(a[i]), isDigit(b[j]) {
                while i < a.count, a[i] == zero { i += 1 }
                while j < b.count, b[j] == zero { j += 1 }
                var endA = i, endB = j
                while endA < a.count, isDigit(a[endA]) { endA += 1 }
                while endB < b.count, isDigit(b[endB]) { endB += 1 }
                // Without leading zeros, the longer number is the larger one.
                if endA - i != endB - j { return (endA - i) - (endB - j) }
                while i < endA {
                    if a[i] != b[j] { return Int(a[i]) - Int(b[j]) }
                    i += 1
                    j += 1
                }
            } else {
                let x = at(a, i), y = at(b, j)
                if x != y { return Int(x) - Int(y) }
                i += 1
                j += 1
            }
        }
        return (a.count - i) - (b.count - j)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= zero && byte <= nine }
}
