import CoreGraphics

/// The only place a number may decide a size, a limit, a threshold or a timing.
///
/// Before adding a value here, take the first of these that works:
/// 1. A system component or default: toolbars, glass buttons, `.inspector`, `Form`, `Picker`,
///    `Slider`, plain `.padding()`, default stack spacing, text styles, `ConcentricRectangle`,
///    system animations (`.snappy`, `.smooth`), hierarchical styles (`.secondary`) for opacity.
/// 2. A value worked out from something else: a measured size (`onGeometryChange`), the safe
///    area, the size class, a fraction of the container.
/// 3. A value that scales with the reader's text size: `@ScaledMetric(relativeTo:)`, starting
///    from a value in `Metrics.<Area>.Scaled`.
/// 4. Only then a constant here, in its area's file, with a comment saying why 1–3 cannot work.
///
/// Within an area, values are grouped as `Scaled` (starting values for `@ScaledMetric`),
/// `Gesture` (distances and speeds), `Pixels` (decode and cache sizes), `Math` (curves,
/// ratios, points per unit), `Timing` (waits no system event replaces) and `Limits` (counts).
///
/// Each area keeps its values in its own file (`Metrics+Viewer.swift`, `Metrics+Editor.swift`,
/// `Metrics+Library.swift`). `scripts/check-literals.sh` fails on any other number in view code.
nonisolated enum Metrics {}

extension Metrics {
    /// Pixel and memory budgets. These trade memory and decode time against sharpness, so no
    /// system default exists for them.
    nonisolated enum Pixels {
        /// Thumbnail sizes, smallest first. Requests round up to one of these so the memory and
        /// disk caches hold a few sizes per photo instead of one per cell size.
        static let thumbnailTiers = [256, 512, 1024]
        /// The most of an original an edited thumbnail decodes, whatever the crop.
        static let editedThumbnailDecodeCap = 4096
        /// The thumbnail memory cache takes this share of RAM…
        static let thumbnailMemoryShareOfRAM: UInt64 = 16
        /// …kept between these bounds (bytes).
        static let thumbnailMemoryFloor: UInt64 = 96 << 20
        static let thumbnailMemoryCeiling: UInt64 = 512 << 20
        /// The thumbnail disk cache's size (bytes); the system may also purge it.
        static let thumbnailDiskLimit: Int64 = 2 << 30
    }
}
