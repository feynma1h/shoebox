import SwiftUI

/// A zoomable, pannable image. Zoom scale 1 is aspect-fit; the bitmap can be
/// swapped for a sharper one at any time without disturbing zoom or position.
///
/// Backed by UIScrollView / NSScrollView so pinch anchoring, rubber-banding,
/// momentum and (on the Mac) trackpad magnify + scroll-to-pan are the system's own.

#if os(iOS)
import UIKit

struct ZoomableImageView: UIViewRepresentable {
    let image: CGImage
    var fullPixelSize: CGSize?
    var isCurrent: Bool
    var onSingleTap: () -> Void
    var onZoomChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.onZoomChange = onZoomChange
        view.display(image, fullPixelSize: fullPixelSize ?? CGSize(width: image.width, height: image.height))
        if !isCurrent { view.resetZoom() }
        #if DEBUG
        if isCurrent, let delay = DebugHooks.zoomAfter, !context.coordinator.didScheduleZoom {
            context.coordinator.didScheduleZoom = true
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(delay))
                view?.debugToggleZoom()
            }
        }
        #endif
    }

    #if DEBUG
    final class Coordinator { var didScheduleZoom = false }

    func makeCoordinator() -> Coordinator { Coordinator() }
    #endif
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    var onSingleTap: () -> Void = {}
    var onZoomChange: (CGFloat) -> Void = { _ in }

    private let imageView = UIImageView()
    private var image: CGImage?
    /// Pixel size of the displayed bitmap; only its aspect ratio matters for layout.
    private var bitmapSize: CGSize = .zero
    private var fullPixelSize: CGSize = .zero
    private var laidOutBoundsSize: CGSize = .zero
    private var isAdjusting = false

    init() {
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bouncesZoom = true
        decelerationRate = .fast
        backgroundColor = .clear
        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = false
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ newImage: CGImage, fullPixelSize newFullSize: CGSize) {
        if image !== newImage {
            image = newImage
            imageView.image = UIImage(cgImage: newImage)
            let newSize = CGSize(width: newImage.width, height: newImage.height)
            let aspectChanged = bitmapSize.height == 0
                || abs(newSize.width / newSize.height - bitmapSize.width / bitmapSize.height) > 0.01
            bitmapSize = newSize
            if aspectChanged { relayout(resettingZoom: true) }
        }
        if fullPixelSize != newFullSize {
            fullPixelSize = newFullSize
            updateMaximumZoom()
        }
    }

    func resetZoom() {
        guard zoomScale != 1 else { return }
        setZoomScale(1, animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutBoundsSize { relayout(resettingZoom: false) }
        centerContent()
    }

    /// Re-fits the image to the current bounds, preserving zoom and the centred point when zoomed in.
    private func relayout(resettingZoom: Bool) {
        guard bounds.width > 0, bounds.height > 0, bitmapSize.width > 0, bitmapSize.height > 0 else { return }
        isAdjusting = true
        defer { isAdjusting = false }

        let previousZoom = zoomScale
        let previousContent = contentSize
        var anchor = CGPoint(x: 0.5, y: 0.5)
        if previousContent.width > 0, previousContent.height > 0, laidOutBoundsSize.width > 0 {
            anchor = CGPoint(x: (contentOffset.x + laidOutBoundsSize.width / 2) / previousContent.width,
                             y: (contentOffset.y + laidOutBoundsSize.height / 2) / previousContent.height)
        }

        minimumZoomScale = 1
        zoomScale = 1
        let fitted = ViewerMath.fittedSize(content: bitmapSize, in: bounds.size)
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
        laidOutBoundsSize = bounds.size
        updateMaximumZoom()

        if !resettingZoom, previousZoom > 1.01 {
            zoomScale = min(previousZoom, maximumZoomScale)
            contentOffset = ViewerMath.clampedOffset(anchor: anchor, contentSize: contentSize, bounds: bounds.size)
        } else {
            contentOffset = .zero
        }
        centerContent()
    }

    private func updateMaximumZoom() {
        let fitted = ViewerMath.fittedSize(content: bitmapSize, in: bounds.size)
        let full = fullPixelSize.width > 0 ? fullPixelSize : bitmapSize
        maximumZoomScale = max(ViewerMath.maximumZoom(fullPixelSize: full, fittedSize: fitted, displayScale: traitCollection.displayScale), zoomScale)
    }

    /// Keeps the image centred while it is smaller than the viewport on an axis.
    private func centerContent() {
        let center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)
        if imageView.center != center { imageView.center = center }
    }

    // MARK: Geometry for the swipe-down dismissal

    /// While the viewer is being swiped away the photo takes no panning, pinching or
    /// tapping of its own (a second finger could otherwise zoom it under the first).
    var isFrozen = false {
        didSet {
            isScrollEnabled = !isFrozen
            pinchGestureRecognizer?.isEnabled = !isFrozen
        }
    }

    /// There is more of the zoomed image above what is shown, so a downward drag pans it.
    var canScrollUp: Bool { contentOffset.y > 0.5 }

    /// Stops any scrolling in progress and returns to the nearest resting offset.
    func settleContentOffset() {
        let rest = CGPoint(x: min(max(contentOffset.x, 0), max(0, contentSize.width - bounds.width)),
                           y: min(max(contentOffset.y, 0), max(0, contentSize.height - bounds.height)))
        setContentOffset(rest, animated: false)
    }

    /// In this view's own coordinates: where the image sits when not zoomed, and where
    /// it is drawn now. Nil before the first image is laid out.
    var imageRects: (fitted: CGRect, visible: CGRect)? {
        let fitted = imageView.bounds.size
        guard fitted.width > 0, fitted.height > 0 else { return nil }
        let origin = CGPoint(x: bounds.minX + (bounds.width - fitted.width) / 2,
                             y: bounds.minY + (bounds.height - fitted.height) / 2)
        return (CGRect(origin: origin, size: fitted), imageView.frame)
    }

    /// Returns to the fitted size quickly, alongside the flight into the grid cell.
    func zoomOutForDismissal(duration: TimeInterval) {
        guard zoomScale != 1 else { return }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.isAdjusting = true
            self.zoomScale = 1
            self.contentOffset = .zero
            self.centerContent()
            self.isAdjusting = false
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        if !isAdjusting { onZoomChange(zoomScale) }
    }

    // MARK: Gestures

    @objc private func handleSingleTap() {
        if !isFrozen { onSingleTap() }
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if !isFrozen { toggleZoom(at: recognizer.location(in: imageView)) }
    }

    private func toggleZoom(at point: CGPoint) {
        guard !isFrozen else { return }
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
        } else {
            let target = ViewerMath.doubleTapZoom(fittedSize: imageView.bounds.size, container: bounds.size, maximum: maximumZoomScale)
            zoom(to: ViewerMath.zoomRect(center: point, scale: target, container: bounds.size), animated: true)
        }
    }

    #if DEBUG
    /// Test hook: the double-tap zoom, for scripts that cannot tap twice quickly enough.
    func debugToggleZoom() {
        DebugHooks.trace("debug double-tap zoom from \(zoomScale)")
        toggleZoom(at: CGPoint(x: imageView.bounds.midX, y: imageView.bounds.midY))
    }
    #endif
}

#elseif os(macOS)
import AppKit

struct ZoomableImageView: NSViewRepresentable {
    let image: CGImage
    var fullPixelSize: CGSize?
    var isCurrent: Bool
    var onSingleTap: () -> Void
    var onZoomChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateNSView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.onZoomChange = onZoomChange
        view.display(image, fullPixelSize: fullPixelSize ?? CGSize(width: image.width, height: image.height))
        if !isCurrent { view.resetZoom() }
    }
}

/// Clip view that keeps a document smaller than the viewport centred.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        let frame = documentView.frame
        if rect.width > frame.width { rect.origin.x = frame.midX - rect.width / 2 }
        if rect.height > frame.height { rect.origin.y = frame.midY - rect.height / 2 }
        return rect
    }
}

private final class ImageLayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var image: CGImage? {
        didSet { layer?.contents = image }
    }
}

final class ZoomingScrollView: NSScrollView {
    var onSingleTap: () -> Void = {}
    var onZoomChange: (CGFloat) -> Void = { _ in }

    private let imageView = ImageLayerView(frame: .zero)
    private var image: CGImage?
    private var bitmapSize: CGSize = .zero
    private var fullPixelSize: CGSize = .zero
    private var laidOutSize: CGSize = .zero
    private var pendingSingleClick: Task<Void, Never>?
    private var dragOrigin: (window: NSPoint, clip: NSPoint)?
    private var didDrag = false

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        borderType = .noBorder
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 4
        automaticallyAdjustsContentInsets = false
        documentView = imageView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ newImage: CGImage, fullPixelSize newFullSize: CGSize) {
        if image !== newImage {
            image = newImage
            imageView.image = newImage
            let newSize = CGSize(width: newImage.width, height: newImage.height)
            let aspectChanged = bitmapSize.height == 0
                || abs(newSize.width / newSize.height - bitmapSize.width / bitmapSize.height) > 0.01
            bitmapSize = newSize
            if aspectChanged {
                magnification = 1
                relayout()
            }
        }
        if fullPixelSize != newFullSize {
            fullPixelSize = newFullSize
            updateMaximumZoom()
        }
    }

    func resetZoom() {
        guard magnification != 1 else { return }
        magnification = 1
    }

    override func layout() {
        super.layout()
        if bounds.size != laidOutSize { relayout() }
    }

    private func relayout() {
        guard bounds.width > 0, bounds.height > 0, bitmapSize.width > 0, bitmapSize.height > 0 else { return }
        laidOutSize = bounds.size
        let previous = magnification
        let visibleCenter = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        let oldSize = imageView.frame.size
        magnification = 1
        let fitted = ViewerMath.fittedSize(content: bitmapSize, in: bounds.size)
        imageView.frame = CGRect(origin: .zero, size: fitted)
        updateMaximumZoom()
        if previous > 1.01, oldSize.width > 0, oldSize.height > 0 {
            let center = CGPoint(x: visibleCenter.x / oldSize.width * fitted.width, y: visibleCenter.y / oldSize.height * fitted.height)
            setMagnification(min(previous, maxMagnification), centeredAt: center)
        }
        if magnification != previous { onZoomChange(magnification) }
    }

    private func updateMaximumZoom() {
        let fitted = ViewerMath.fittedSize(content: bitmapSize, in: bounds.size)
        let full = fullPixelSize.width > 0 ? fullPixelSize : bitmapSize
        let scale = window?.backingScaleFactor ?? 2
        maxMagnification = max(ViewerMath.maximumZoom(fullPixelSize: full, fittedSize: fitted, displayScale: scale), magnification)
    }

    private func toggleZoom(at windowPoint: NSPoint) {
        let target: CGFloat
        if magnification > 1.01 {
            target = 1
        } else {
            target = ViewerMath.doubleTapZoom(fittedSize: imageView.frame.size, container: bounds.size, maximum: maxMagnification)
        }
        let point = contentView.convert(windowPoint, from: nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.allowsImplicitAnimation = true
            self.animator().setMagnification(target, centeredAt: point)
        } completionHandler: {
            MainActor.assumeIsolated { self.onZoomChange(self.magnification) }
        }
        onZoomChange(target)
    }

    // MARK: Events

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        onZoomChange(magnification)
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(at: event.locationInWindow)
    }

    override func mouseDown(with event: NSEvent) {
        // Swallow so the drag and mouseUp arrive here; clicks are interpreted on release.
        dragOrigin = (event.locationInWindow, contentView.bounds.origin)
        didDrag = false
    }

    /// Dragging pans a zoomed photo (scrolling does too, natively).
    override func mouseDragged(with event: NSEvent) {
        guard magnification > 1.01, let dragOrigin else { return }
        let dx = event.locationInWindow.x - dragOrigin.window.x
        let dy = event.locationInWindow.y - dragOrigin.window.y
        if !didDrag, abs(dx) < 3, abs(dy) < 3 { return }
        didDrag = true
        // Window points to document points; the clip view clamps to the photo's edges.
        var origin = dragOrigin.clip
        origin.x -= dx / magnification
        origin.y -= (contentView.isFlipped ? -dy : dy) / magnification
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        guard !didDrag else { return }
        if event.clickCount == 2 {
            toggleZoom(at: event.locationInWindow)
        } else if event.clickCount == 1 {
            // Wait out the double-click interval so a double-click does not also toggle the chrome.
            let delay = NSEvent.doubleClickInterval
            pendingSingleClick = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.onSingleTap()
            }
        }
    }
}
#endif
