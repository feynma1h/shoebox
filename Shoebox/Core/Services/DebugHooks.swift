import Foundation

/// Launch-time test hooks, read from the environment. Everything here is inert in
/// release builds: the values are constants and `trace` compiles to nothing.
///
/// - `SHOEBOX_DEBUG_TRACE=1` prints the viewer's dismissal and the grid's scrolling
///   to standard output, for scripted checks.
/// - `SHOEBOX_DEBUG_SLOW=<factor>` stretches the swipe-down flight and spring-back,
///   so that a scripted touch can land in the middle of them.
/// - `SHOEBOX_DEBUG_LOAD_DELAY=<seconds>` holds back the viewer's photo and poster
///   loading, as a slow drive would.
/// - `SHOEBOX_DEBUG_ZOOM_AFTER=<seconds>` zooms a photo as a double tap would, that
///   long after it comes on screen.
/// - `SHOEBOX_DEBUG_SCAN_DELAY=<seconds>` makes the scanner pause that long on every
///   media file it finds, as a slow drive would, so a scan lasts long enough to
///   use the grid while it runs.
/// - `SHOEBOX_DEBUG_DROP=current|all` with `SHOEBOX_DEBUG_DROP_AFTER=<seconds>` takes
///   the current item (or every item) away from an open viewer after that long, as
///   a file or drive disappearing would.
nonisolated enum DebugHooks {
    #if DEBUG
    private static let environment = ProcessInfo.processInfo.environment
    static let isTracing = environment["SHOEBOX_DEBUG_TRACE"] != nil
    static let slowFactor = environment["SHOEBOX_DEBUG_SLOW"].flatMap(Double.init).map { max($0, 1) } ?? 1
    static let loadDelay = environment["SHOEBOX_DEBUG_LOAD_DELAY"].flatMap(Double.init) ?? 0
    static let drop = environment["SHOEBOX_DEBUG_DROP"]
    static let dropAfter = environment["SHOEBOX_DEBUG_DROP_AFTER"].flatMap(Double.init) ?? 5
    static let zoomAfter = environment["SHOEBOX_DEBUG_ZOOM_AFTER"].flatMap(Double.init)
    static let scanDelay = environment["SHOEBOX_DEBUG_SCAN_DELAY"].flatMap(Double.init) ?? 0
    private static let start = Date.now

    static func trace(_ message: @autoclosure () -> String) {
        guard isTracing else { return }
        print(String(format: "TRACE %7.3f ", Date.now.timeIntervalSince(start)) + message())
    }
    #else
    static let slowFactor = 1.0
    static let loadDelay = 0.0
    static let scanDelay = 0.0

    @inline(__always) static func trace(_ message: @autoclosure () -> String) {}
    #endif
}
