import Foundation

/// A media item plus the bookkeeping the index needs but the UI does not.
nonisolated struct IndexEntry: Hashable, Sendable {
    var item: MediaItem
    /// True once the metadata pass has looked inside the file (even if it found
    /// nothing useful), so an unchanged file is never opened again.
    var isRefined: Bool
    /// True when `item.date` came from a camera clock reading without a time
    /// zone (EXIF without an offset tag). Such a date is "floating": it is kept
    /// as the instant that shows that reading in the zone the app is running
    /// in (`WallClock.zone`), and `IndexStore` re-anchors it when a snapshot
    /// is loaded in a different zone, so 09:00 on the camera stays 09:00 (and
    /// on the same day) wherever the device travels — like Photos.
    var hasFloatingDate = false
}

/// The time zone used to give zone-less camera times a place on the timeline.
nonisolated enum WallClock {
    /// Captured once per launch, so every date indexed or loaded in this
    /// process agrees. A zone change while the app is running is picked up at
    /// the next launch (when snapshots are loaded again).
    static let zone = TimeZone.current

    /// The instant at which clocks in `zone` showed the reading that clocks in
    /// `origin` showed at `date`.
    static func reanchor(_ date: Date, from origin: TimeZone, to zone: TimeZone) -> Date {
        let reading = date.addingTimeInterval(TimeInterval(origin.secondsFromGMT(for: date)))
        // The offset depends on the instant we are solving for; one refinement
        // step settles it except inside a DST gap, where any answer is a guess.
        let guess = reading.addingTimeInterval(-TimeInterval(zone.secondsFromGMT(for: reading)))
        return reading.addingTimeInterval(-TimeInterval(zone.secondsFromGMT(for: guess)))
    }
}

/// Persists one index snapshot per source in an app-private directory so the
/// library can appear instantly on the next launch / reconnect.
///
/// The format is a small hand-rolled binary layout rather than JSON/plist:
/// decoding 100k items this way takes milliseconds instead of seconds, which
/// is the whole point of having a snapshot.
nonisolated struct IndexStore: Sendable {
    /// Bump whenever the layout or the meaning of a field changes. Files from
    /// versions not in `readableVersions` are discarded.
    /// 2: the header names the time zone the snapshot was written in, and
    ///    entries can be flagged as having a floating date.
    static let formatVersion: UInt32 = 2
    private static let readableVersions: ClosedRange<UInt32> = 1...2
    private static let magic: [UInt8] = Array("SBXI".utf8)

    let directory: URL

    func fileURL(for sourceID: UUID) -> URL {
        directory.appending(path: "\(sourceID.uuidString).sbxindex", directoryHint: .notDirectory)
    }

    /// nil when there is no snapshot or it is corrupt / from another format version
    /// (in which case it is deleted so the next save starts clean).
    @concurrent
    func load(_ sourceID: UUID) async -> [IndexEntry]? {
        let url = fileURL(for: sourceID)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        guard let entries = Self.decode(data, sourceID: sourceID) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entries
    }

    /// Convenience for the index's own storage: turning 100k dictionary values
    /// into an array is work better done off the caller's actor too.
    @concurrent
    func save(_ entries: [String: IndexEntry], for sourceID: UUID) async {
        await save(Array(entries.values), for: sourceID)
    }

    @concurrent
    func save(_ entries: [IndexEntry], for sourceID: UUID) async {
        let data = Self.encode(entries, sourceID: sourceID)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // The index lists the user's file names; keep it out of device backups.
            var dir = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            try data.write(to: fileURL(for: sourceID), options: .atomic)
        } catch {
            // A missing snapshot only costs a full rescan next time.
        }
    }

    @concurrent
    func delete(_ sourceID: UUID) async {
        try? FileManager.default.removeItem(at: fileURL(for: sourceID))
    }

    // MARK: Coding

    private enum Flag {
        static let refined: UInt8 = 1 << 0
        static let hasSize: UInt8 = 1 << 1
        static let hasDuration: UInt8 = 1 << 2
        static let floatingDate: UInt8 = 1 << 3
    }

    static func encode(_ entries: [IndexEntry], sourceID: UUID, timeZone: TimeZone = WallClock.zone) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(entries.count * 96 + 32)
        out.append(contentsOf: magic)
        out.appendLE(formatVersion)
        withUnsafeBytes(of: sourceID.uuid) { out.append(contentsOf: $0) }
        let zone = timeZone.identifier.utf8
        out.appendLE(UInt16(clamping: zone.count))
        out.append(contentsOf: zone.prefix(Int(UInt16.max)))
        out.appendLE(UInt32(entries.count))
        for entry in entries {
            let item = entry.item
            let path = item.relativePath.utf8
            out.appendLE(UInt32(path.count))
            out.append(contentsOf: path)
            out.append(item.kind == .photo ? 0 : 1)
            var flags: UInt8 = entry.isRefined ? Flag.refined : 0
            if item.pixelWidth != nil, item.pixelHeight != nil { flags |= Flag.hasSize }
            if item.duration != nil { flags |= Flag.hasDuration }
            if entry.hasFloatingDate { flags |= Flag.floatingDate }
            out.append(flags)
            out.appendLE(item.fileSize)
            // Bit patterns, so dates round-trip exactly: "unchanged file"
            // detection compares modification dates for equality.
            out.appendLE(item.date.timeIntervalSinceReferenceDate.bitPattern)
            out.appendLE(item.modificationDate.timeIntervalSinceReferenceDate.bitPattern)
            out.appendLE(Int32(clamping: item.pixelWidth ?? 0))
            out.appendLE(Int32(clamping: item.pixelHeight ?? 0))
            out.appendLE((item.duration ?? 0).bitPattern)
        }
        return Data(out)
    }

    /// `timeZone` is the zone floating dates are re-anchored to when the
    /// snapshot was written in a different one.
    static func decode(_ data: Data, sourceID: UUID, timeZone: TimeZone = WallClock.zone) -> [IndexEntry]? {
        data.withUnsafeBytes { raw -> [IndexEntry]? in
            var reader = Reader(bytes: raw)
            do {
                guard try reader.bytes(count: magic.count).elementsEqual(magic) else { return nil }
                let version = try reader.integer(UInt32.self)
                guard readableVersions.contains(version) else { return nil }
                let storedID = try reader.bytes(count: 16)
                guard withUnsafeBytes(of: sourceID.uuid, { $0.elementsEqual(storedID) }) else { return nil }
                // Set when floating dates need moving to another zone.
                var writtenIn: TimeZone?
                if version >= 2 {
                    let length = Int(try reader.integer(UInt16.self))
                    let identifier = String(decoding: try reader.bytes(count: length), as: UTF8.self)
                    if identifier != timeZone.identifier { writtenIn = TimeZone(identifier: identifier) }
                }
                let count = Int(try reader.integer(UInt32.self))
                // Each entry needs at least 47 bytes; rejects absurd counts before reserving memory.
                guard count <= raw.count / 47 else { return nil }
                var entries: [IndexEntry] = []
                entries.reserveCapacity(count)
                for _ in 0..<count {
                    let pathLength = Int(try reader.integer(UInt32.self))
                    let path = String(decoding: try reader.bytes(count: pathLength), as: UTF8.self)
                    let kindByte = try reader.integer(UInt8.self)
                    let flags = try reader.integer(UInt8.self)
                    let fileSize = try reader.integer(Int64.self)
                    let date = Double(bitPattern: try reader.integer(UInt64.self))
                    let modified = Double(bitPattern: try reader.integer(UInt64.self))
                    let width = Int(try reader.integer(Int32.self))
                    let height = Int(try reader.integer(Int32.self))
                    let duration = Double(bitPattern: try reader.integer(UInt64.self))
                    guard !path.isEmpty, kindByte <= 1, date.isFinite, modified.isFinite else { return nil }
                    let hasSize = flags & Flag.hasSize != 0
                    let isFloating = flags & Flag.floatingDate != 0
                    var captured = Date(timeIntervalSinceReferenceDate: date)
                    if isFloating, let writtenIn {
                        captured = WallClock.reanchor(captured, from: writtenIn, to: timeZone)
                    }
                    let item = MediaItem(
                        sourceID: sourceID,
                        relativePath: path,
                        kind: kindByte == 0 ? .photo : .video,
                        fileSize: fileSize,
                        date: captured,
                        modificationDate: Date(timeIntervalSinceReferenceDate: modified),
                        pixelWidth: hasSize ? width : nil,
                        pixelHeight: hasSize ? height : nil,
                        duration: flags & Flag.hasDuration != 0 ? duration : nil
                    )
                    entries.append(IndexEntry(item: item, isRefined: flags & Flag.refined != 0, hasFloatingDate: isFloating))
                }
                guard reader.isAtEnd else { return nil }
                return entries
            } catch {
                return nil
            }
        }
    }

    private struct Truncated: Error {}

    /// Bounds-checked cursor; every read throws instead of trapping on a short file.
    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var offset = 0

        var isAtEnd: Bool { offset == bytes.count }

        mutating func bytes(count: Int) throws -> UnsafeRawBufferPointer {
            guard count >= 0, count <= bytes.count - offset else { throw Truncated() }
            defer { offset += count }
            return UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + count])
        }

        mutating func integer<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard size <= bytes.count - offset else { throw Truncated() }
            defer { offset += size }
            return T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
        }
    }
}

nonisolated private extension Array where Element == UInt8 {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
