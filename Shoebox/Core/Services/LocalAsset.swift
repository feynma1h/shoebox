import AVFoundation
import Foundation

extension AVURLAsset {
    /// An asset that may only read the file at `url`: a crafted reference movie
    /// cannot make AVFoundation follow references to remote hosts or to other
    /// local files. Every `AVURLAsset` in the app is created through this.
    nonisolated static func localOnly(url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue),
        ])
    }
}
