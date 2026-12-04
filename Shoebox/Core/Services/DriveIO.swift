import Foundation
import Synchronization

/// Where blocking file-system and ImageIO calls run.
///
/// A sleeping, slow or dying external drive can park a thread in the kernel for
/// seconds. Swift's cooperative pool has only one thread per core, so blocking
/// there stalls unrelated async work (and blocking the main actor beach-balls
/// the UI). Everything that may touch a drive is therefore funnelled through
/// these Dispatch queues, which grow extra threads when theirs are blocked.
///
/// The queues are concurrent and do not bound anything themselves: callers keep
/// their own limits (`Thumbnailer` slots, `SourceScanner.refinementWidth`).
nonisolated enum DriveIO {
    /// Enumeration and metadata refinement: must never outrank what the user is waiting for.
    static let scan = DispatchQueue(label: "com.feynmath.shoebox.io.scan", qos: .utility, attributes: .concurrent)
    /// Thumbnail decodes and on-demand metadata.
    static let media = DispatchQueue(label: "com.feynmath.shoebox.io.media", qos: .userInitiated, attributes: .concurrent)
    /// Bookmark resolution and reachability probes. Separate from `media` so a
    /// pile of stalled decodes cannot delay noticing that the drive is gone.
    static let access = DispatchQueue(label: "com.feynmath.shoebox.io.access", qos: .userInitiated, attributes: .concurrent)

    /// Mirrors the calling task's cancellation into synchronous code.
    final class Cancellation: Sendable {
        private let flag = Atomic<Bool>(false)

        var isCancelled: Bool { flag.load(ordering: .relaxed) }

        fileprivate func cancel() { flag.store(true, ordering: .relaxed) }
    }

    /// Runs `work` on `queue` and suspends (without blocking any thread of the
    /// caller's executor) until it returns. Cancelling the calling task flips
    /// the `Cancellation` handed to `work`; long-running work should poll it.
    static func run<T: Sendable>(
        on queue: DispatchQueue,
        _ work: @escaping @Sendable (Cancellation) -> T
    ) async -> T {
        let cancellation = Cancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: work(cancellation)) }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// One `stat`, off the caller's executor.
    static func isReachable(_ url: URL) async -> Bool {
        await run(on: access) { _ in (try? url.checkResourceIsReachable()) == true }
    }

    /// One `stat`, off the caller's executor.
    static func isReachableDirectory(_ url: URL) async -> Bool {
        await run(on: access) { _ in SourceAccess.isReachableDirectory(url) }
    }
}
