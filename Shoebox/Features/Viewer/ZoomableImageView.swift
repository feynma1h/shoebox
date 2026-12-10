import SwiftUI

/// A zoomable, pannable image. Zoom scale 1 is aspect-fit; the bitmap can be
/// swapped for a sharper one at any time without disturbing zoom or position.
///
/// Backed by UIScrollView / NSScrollView so pinch anchoring, rubber-banding,
/// momentum and (on the Mac) trackpad magnify + scroll-to-pan are the system's own.

#if os(iOS)
import UIKit
import VisionKit

struct ZoomableImageView: UIViewRepresentable {
    let image: CGImage
    var fullPixelSize: CGSize?
    var isCurrent: Bool
    /// Live Text / subject analysis of `image`; nil until the page has settled.
    var analysis: ImageAnalysis?
    /// Whether the Live Text button may show (it hides with the chrome and under the info).
    var showsLiveTextButton = false
    /// Where the viewer's controls are, for the Live Text button to keep clear of them.
    var chromeLayout: ViewerChromeLayout?
    /// What the viewer's own gestures are doing, read when a press could start a lift.
    var viewerGestures: () -> ViewerAnalysisGestureContext = { ViewerAnalysisGestureContext() }
    var onSingleTap: () -> Void
    var onZoomChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.onZoomChange = onZoomChange
        view.display(image, fullPixelSize: fullPixelSize ?? CGSize(width: image.width, height: image.height))
        if !isCurrent { view.resetZoom() }
        let layer = view.analysisLayer
        layer.viewerGestures = viewerGestures
        layer.chromeLayout = chromeLayout
        layer.setAnalysis(isCurrent ? analysis : nil)
        layer.setLiveTextButtonVisible(showsLiveTextButton)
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

/// The Live Text / subject-lifting layer over a photo. It lives inside the zooming scroll
/// view, pinned to its visible bounds: the interaction's views sit inside the scroll view,
/// so both the photo's recognisers (pan, pinch, taps) and the interaction's own (press,
/// selection) see every touch, while the Live Text button stays put at the bottom right
/// of the screen as the photo zooms and pans. `contentsRect(for:)` follows the photo.
final class PhotoAnalysisLayer: AnalysisInteractionHostView {
    fileprivate weak var scrollView: ZoomingScrollView?

    override var contentRectInSelf: CGRect? {
        guard let scrollView, let rects = scrollView.imageRects else { return nil }
        return convert(rects.visible, from: scrollView)
    }

    override func localGestureState() -> ViewerImageAnalysisRules.GestureState {
        var state = super.localGestureState()
        if let scrollView {
            state.isZooming = scrollView.isZooming
            state.isZoomBouncing = scrollView.isZoomBouncing
            state.isFrozen = scrollView.isFrozen
        }
        return state
    }
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    var onSingleTap: () -> Void = {}
    var onZoomChange: (CGFloat) -> Void = { _ in }
    /// Live Text and subject lifting over the photo, pinned to the visible bounds.
    let analysisLayer = PhotoAnalysisLayer()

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
        analysisLayer.scrollView = self
        analysisLayer.backgroundColor = .clear
        addSubview(analysisLayer)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = tapCoordination
        addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = tapCoordination
        addGestureRecognizer(singleTap)
        // Decided as the finger lands: by the time the single tap fires (after the
        // double-tap window), the interaction has already cleared a selection it took.
        tapCoordination.onTouchDown = { [weak self] touch in
            guard let self else { return }
            self.tapTogglesChromeAtTouchDown = self.analysisLayer.tapTogglesChrome(at: touch.location(in: self.analysisLayer))
        }
    }

    private var tapTogglesChromeAtTouchDown = true

    /// The Live Text interaction on the container has tap recognisers of its own, which
    /// would otherwise keep these from firing; `tapTogglesChrome` sorts out which taps
    /// were meant for it.
    private let tapCoordination = SimultaneousWithAncestorsDelegate()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ newImage: CGImage, fullPixelSize newFullSize: CGSize) {
        if image !== newImage {
            image = newImage
            imageView.image = UIImage(cgImage: newImage)
            let newSize = CGSize(width: newImage.width, height: newImage.height)
            let aspectChanged = bitmapSize.height == 0
                || abs(newSize.width / newSize.height - bitmapSize.width / bitmapSize.height) > Metrics.Viewer.Math.aspectTolerance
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
        // Scrolling lays the view out on every frame, so the layer follows panning.
        pinAnalysisLayer()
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

        if !resettingZoom, previousZoom > ViewerMath.zoomedThreshold {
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
    func zoomOutForDismissal() {
        guard zoomScale != 1 else { return }
        UIView.animate(.snappy) {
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
        pinAnalysisLayer()
        if !isAdjusting { onZoomChange(zoomScale) }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        pinAnalysisLayer()
    }

    /// Keeps the analysis layer over exactly what is on screen, on top of the photo.
    private func pinAnalysisLayer() {
        if analysisLayer.frame != bounds { analysisLayer.frame = bounds }
        if subviews.last !== analysisLayer { bringSubviewToFront(analysisLayer) }
        analysisLayer.contentGeometryDidChange()
    }

    // MARK: Gestures

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        // Not when the touch began on the Live Text layer, nor when the press made a
        // selection (a long press can still end as a tap).
        guard !isFrozen, tapTogglesChromeAtTouchDown,
              analysisLayer.tapTogglesChrome(at: recognizer.location(in: analysisLayer)) else { return }
        onSingleTap()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if !isFrozen { toggleZoom(at: recognizer.location(in: imageView)) }
    }

    private func toggleZoom(at point: CGPoint) {
        guard !isFrozen else { return }
        if zoomScale > ViewerMath.zoomedThreshold {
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

/// Lets a view's taps run alongside the recognisers of the views around it and inside it
/// (not its own: single and double tap still wait for each other).
final class SimultaneousWithAncestorsDelegate: NSObject, UIGestureRecognizerDelegate {
    /// Called as each touch lands, before any recogniser has acted on it.
    var onTouchDown: (UITouch) -> Void = { _ in }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        onTouchDown(touch)
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard let view = gestureRecognizer.view, let otherView = other.view, otherView !== view else { return false }
        // The views around this one, and the Live Text layer's views inside it.
        return view.isDescendant(of: otherView) || otherView.isDescendant(of: view)
    }
}

#elseif os(macOS)
import AppKit
import VisionKit

struct ZoomableImageView: NSViewRepresentable {
    let image: CGImage
    var fullPixelSize: CGSize?
    var isCurrent: Bool
    /// Live Text / subject analysis of `image`; nil until the page has settled.
    var analysis: ImageAnalysis?
    /// Shoebox's own items for the right-click menu.
    var menuActions: ViewerMediaMenu?
    var onSingleTap: () -> Void
    var onZoomChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateNSView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.onZoomChange = onZoomChange
        view.display(image, fullPixelSize: fullPixelSize ?? CGSize(width: image.width, height: image.height))
        if !isCurrent { view.resetZoom() }
        view.analysisController.menuActions = menuActions
        view.analysisController.setAnalysis(isCurrent ? analysis : nil)
    }

    static func dismantleNSView(_ view: ZoomingScrollView, coordinator: ()) {
        view.analysisController.setAnalysis(nil)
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
    private var isMagnifying = false
    private var overlayOwnsClick = false

    /// The Live Text / subject-lifting overlay and the right-click menu.
    private(set) lazy var analysisController: AnalysisOverlayController = {
        let controller = AnalysisOverlayController(host: self)
        controller.contentRect = { [weak self] in
            guard let self else { return nil }
            let frame = self.imageView.frame
            guard frame.width > 0, frame.height > 0 else { return nil }
            return self.convert(frame, from: self.documentView)
        }
        // Not mid-pinch or mid-drag: those keep the mouse.
        controller.mayBegin = { [weak self] in
            guard let self else { return false }
            return !self.isMagnifying && self.dragOrigin == nil
        }
        return controller
    }()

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
        maxMagnification = Metrics.Viewer.Math.minimumMaximumZoom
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
                || abs(newSize.width / newSize.height - bitmapSize.width / bitmapSize.height) > Metrics.Viewer.Math.aspectTolerance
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
        analysisController.contentGeometryDidChange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        analysisController.contentGeometryDidChange()
    }

    /// Called for every scroll and magnification change: the overlay follows the photo.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        analysisController.contentGeometryDidChange()
    }

    override func menu(for event: NSEvent) -> NSMenu? { analysisController.fallbackMenu() }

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
        if previous > ViewerMath.zoomedThreshold, oldSize.width > 0, oldSize.height > 0 {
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
        if magnification > ViewerMath.zoomedThreshold {
            target = 1
        } else {
            target = ViewerMath.doubleTapZoom(fittedSize: imageView.frame.size, container: bounds.size, maximum: maxMagnification)
        }
        let point = contentView.convert(windowPoint, from: nil)
        // AppKit's default animation duration.
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = true
            self.animator().setMagnification(target, centeredAt: point)
        } completionHandler: {
            MainActor.assumeIsolated { self.onZoomChange(self.magnification) }
        }
        onZoomChange(target)
    }

    // MARK: Events

    override func magnify(with event: NSEvent) {
        isMagnifying = !(event.phase == .ended || event.phase == .cancelled)
        super.magnify(with: event)
        onZoomChange(magnification)
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(at: event.locationInWindow)
    }

    override func mouseDown(with event: NSEvent) {
        // A click for the Live Text layer (its button, text, a link) is the overlay's alone.
        overlayOwnsClick = analysisController.ownsMouseDown(at: event.locationInWindow)
        guard !overlayOwnsClick else {
            dragOrigin = nil
            return
        }
        // Swallow so the drag and mouseUp arrive here; clicks are interpreted on release.
        dragOrigin = (event.locationInWindow, contentView.bounds.origin)
        didDrag = false
    }

    /// Dragging pans a zoomed photo (scrolling does too, natively).
    override func mouseDragged(with event: NSEvent) {
        guard magnification > ViewerMath.zoomedThreshold, let dragOrigin else { return }
        let dx = event.locationInWindow.x - dragOrigin.window.x
        let dy = event.locationInWindow.y - dragOrigin.window.y
        if !didDrag, abs(dx) < Metrics.Viewer.Gesture.clickSlop, abs(dy) < Metrics.Viewer.Gesture.clickSlop { return }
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
        guard !didDrag, !overlayOwnsClick else { return }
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
