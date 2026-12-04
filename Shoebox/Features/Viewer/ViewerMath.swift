import CoreGraphics
import Foundation

/// Pure geometry / indexing helpers for the viewer. No UI, no isolation: unit-tested.
nonisolated enum ViewerMath {
    // MARK: Index windowing

    /// Indices within `radius` of `index`, clamped to `0..<count`.
    static func window(around index: Int, count: Int, radius: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let center = min(max(index, 0), count - 1)
        return max(0, center - radius)..<min(count, center + radius + 1)
    }

    /// Where to land after the item list changed underneath the viewer.
    /// - Returns: the new index, or nil when nothing is left to show (close the viewer).
    static func resolvedIndex(previousIndex: Int, indexOfCurrentID: Int?, newCount: Int) -> Int? {
        guard newCount > 0 else { return nil }
        if let indexOfCurrentID { return indexOfCurrentID }
        // The current item vanished: the item that slid into its slot is the nearest one.
        return min(max(previousIndex, 0), newCount - 1)
    }

    /// Index of the item with `id`. Looks at `hint` and its neighbours first, because
    /// nearly every lookup is for the item on screen or the one next to it; only a jump
    /// to somewhere unrelated pays for a scan of the (possibly 100,000-item) list.
    static func index(of id: MediaItem.ID, in items: [MediaItem], near hint: Int?) -> Int? {
        if let hint {
            for candidate in [hint, hint + 1, hint - 1] where items.indices.contains(candidate) && items[candidate].id == id {
                return candidate
            }
        }
        return items.firstIndex { $0.id == id }
    }

    // MARK: Fitting

    /// Aspect-fit size of `content` inside `container`.
    static func fittedSize(content: CGSize, in container: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        return CGSize(width: content.width * scale, height: content.height * scale)
    }

    /// Longest side, in pixels, needed to show `imageSize` aspect-fitted in `viewSize` points.
    static func fitPixelTarget(imageSize: CGSize, viewSize: CGSize, displayScale: CGFloat) -> Int {
        let fitted = fittedSize(content: imageSize, in: viewSize)
        let longest = max(fitted.width, fitted.height) * max(displayScale, 1)
        return max(256, Int(longest.rounded(.up)))
    }

    /// Longest side to decode at for "full resolution", keeping the bitmap under `maxPixels`.
    static func fullPixelTarget(fullSize: CGSize, maxPixels: Int) -> Int {
        let longest = max(fullSize.width, fullSize.height)
        let pixels = fullSize.width * fullSize.height
        guard pixels > CGFloat(maxPixels), pixels > 0 else { return max(1, Int(longest.rounded())) }
        return max(1, Int((longest * (CGFloat(maxPixels) / pixels).squareRoot()).rounded(.down)))
    }

    /// Decides whether the bitmap in hand should be replaced.
    /// - Parameters:
    ///   - currentLongSide: longest side of what is displayed (0 for a low-quality preview).
    ///   - desiredLongSide: what the current zoom / view size calls for.
    ///   - fullLongSide: longest side of the file itself, when known (never decode past it).
    /// - Returns: the size to decode at, or nil to keep the current bitmap.
    static func decodeTarget(currentLongSide: Int, desiredLongSide: Int, fullLongSide: Int?) -> Int? {
        let target = min(desiredLongSide, fullLongSide ?? desiredLongSide)
        guard target > 0 else { return nil }
        if Double(currentLongSide) < Double(target) * 0.9 { return target } // need more detail
        if Double(currentLongSide) > Double(desiredLongSide) * 1.5 { return target } // release memory
        return nil
    }

    // MARK: Zoom (zoom scale 1 == aspect-fit)

    /// Largest useful zoom: twice past the point where one image pixel covers one screen pixel.
    static func maximumZoom(fullPixelSize: CGSize, fittedSize: CGSize, displayScale: CGFloat) -> CGFloat {
        let fittedLongest = max(fittedSize.width, fittedSize.height) * max(displayScale, 1)
        guard fittedLongest > 0 else { return 4 }
        let native = max(fullPixelSize.width, fullPixelSize.height) / fittedLongest
        return min(max(native * 2, 4), 64)
    }

    /// Zoom scale for a double-tap from the fitted state: fill the view, but at least 2.5x.
    static func doubleTapZoom(fittedSize: CGSize, container: CGSize, maximum: CGFloat) -> CGFloat {
        guard fittedSize.width > 0, fittedSize.height > 0 else { return 1 }
        let fill = max(container.width / fittedSize.width, container.height / fittedSize.height)
        return min(max(fill, 2.5), max(maximum, 1))
    }

    /// Rect (in unzoomed content coordinates) that, zoomed to fill `container`, yields `scale` centred on `center`.
    static func zoomRect(center: CGPoint, scale: CGFloat, container: CGSize) -> CGRect {
        let size = CGSize(width: container.width / max(scale, 0.01), height: container.height / max(scale, 0.01))
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Content offset that keeps a normalised content point centred, clamped to the scrollable range.
    static func clampedOffset(anchor: CGPoint, contentSize: CGSize, bounds: CGSize) -> CGPoint {
        func axis(_ a: CGFloat, _ content: CGFloat, _ view: CGFloat) -> CGFloat {
            min(max(a * content - view / 2, 0), max(0, content - view))
        }
        return CGPoint(x: axis(anchor.x, contentSize.width, bounds.width), y: axis(anchor.y, contentSize.height, bounds.height))
    }

    // MARK: Swipe-down dismissal

    /// 0...1 progress of the interactive dismissal for a downward drag of `translationY` points.
    static func dismissProgress(translationY: CGFloat) -> CGFloat {
        min(max(translationY / 400, 0), 1)
    }

    static func shouldDismiss(translationY: CGFloat, velocityY: CGFloat) -> Bool {
        translationY > 140 || (translationY > 30 && velocityY > 900)
    }

    // MARK: Filmstrip

    /// Fractional item position for a drag that started at `start` and moved `translation` points.
    static func filmstripPosition(start: Double, translation: CGFloat, step: CGFloat, count: Int) -> Double {
        guard count > 0, step > 0 else { return 0 }
        return min(max(start - Double(translation / step), 0), Double(count - 1))
    }
}
