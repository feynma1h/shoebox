import CoreGraphics

/// Library values that no system default, derived value or scaled value can replace.
/// See `Metrics` for the rule. Group them as `Scaled` (starting values for `@ScaledMetric`),
/// `Gesture` (distances and speeds), `Pixels` (decode and cache sizes) and `Math` (curves,
/// points per unit), each with a comment saying why it has to be a number.
extension Metrics {
    nonisolated enum Library {}
}
