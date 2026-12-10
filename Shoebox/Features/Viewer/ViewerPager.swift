import SwiftUI

/// Pages between items. Only the current page and its immediate neighbours ever
/// exist, however long the item list is.

#if os(iOS)
import UIKit

/// UIPageViewController gives the interactive, physical paging (and co-operates
/// with the zooming scroll view inside each page). It asks for neighbours lazily.
struct ViewerPager: UIViewControllerRepresentable {
    let model: ViewerModel
    let library: Library
    /// Passed explicitly so SwiftUI calls `updateUIViewController` when they change.
    let currentID: MediaItem.ID?
    let itemsVersion: Int
    /// A swipe down was let go: `true` closes the viewer (with the finger's velocity),
    /// `false` takes the drag back.
    let onDismissRelease: (_ dismiss: Bool, _ velocity: CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model, library: library) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = ViewerPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                                  options: [.interPageSpacing: 24])
        controller.onAppearing = { [coordinator = context.coordinator] view in coordinator.holdBackPresentationGestures(above: view) }
        controller.onPresented = { [coordinator = context.coordinator] in
            coordinator.isPresented = true
            DebugHooks.trace("viewer presented")
        }
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        pan.delegate = context.coordinator
        // Two fingers side by side drag the same way; a pinch during the drag is ignored.
        pan.maximumNumberOfTouches = 2
        controller.view.addGestureRecognizer(pan)
        context.coordinator.pageController = controller
        return controller
    }

    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        coordinator.releasePresentationGestures()
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.onDismissRelease = onDismissRelease
        context.coordinator.sync(controller, itemsVersion: itemsVersion)
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        let model: ViewerModel
        let library: Library
        var onDismissRelease: (Bool, CGPoint) -> Void = { _, _ in }
        weak var pageController: UIPageViewController?
        private var syncedVersion = -1

        /// What the vertical drag in progress does.
        private enum VerticalPan { case dismiss, revealInfo, hideInfo }
        private var verticalPan = VerticalPan.dismiss
        /// False until the presentation reports that it has finished opening. The viewer
        /// reaches full size in about a quarter of a second, but the system's transition
        /// keeps its rounded corners and the dimming behind it until its spring has
        /// settled, most of a second later, and a drag begun in that tail keeps them on
        /// screen for as long as it lasts: the dark card again. So the swipe down waits
        /// for the transition to report its end, which comes right after.
        var isPresented = false
        private var dismissDirection = ViewerMath.DismissDirection()

        init(model: ViewerModel, library: Library) {
            self.model = model
            self.library = library
        }

        func sync(_ controller: UIPageViewController, itemsVersion: Int) {
            defer { syncedVersion = itemsVersion }
            guard let item = model.currentItem else { return }
            let shown = (controller.viewControllers?.first as? ViewerPageController)?.itemID
            if shown != item.id {
                let forward = (shown.flatMap(model.index(of:)) ?? -1) <= model.index
                controller.setViewControllers([page(for: item)], direction: forward ? .forward : .reverse, animated: false)
            } else if itemsVersion != syncedVersion {
                // Same page, different neighbours: make the controller forget the ones it cached.
                controller.dataSource = nil
                controller.dataSource = self
            }
        }

        private func page(for item: MediaItem) -> ViewerPageController {
            ViewerPageController(item: item, model: model, library: library)
        }

        // MARK: Data source

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, offset: -1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, offset: 1)
        }

        private func neighbour(of viewController: UIViewController, offset: Int) -> UIViewController? {
            guard let page = viewController as? ViewerPageController,
                  let index = model.index(of: page.itemID),
                  let item = model.item(at: index + offset) else { return nil }
            return self.page(for: item)
        }

        // MARK: Delegate

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard completed, let page = pageViewController.viewControllers?.first as? ViewerPageController else { return }
            model.show(id: page.itemID)
        }

        // MARK: Vertical swipes: down to dismiss, up for info

        /// A mostly-vertical drag begins: downward it dismisses the viewer (or, with the
        /// info showing, under the media or beside it, puts the info away first); upward
        /// it reveals the info, as in Photos. A zoomed photo keeps its drags for panning, unless it is
        /// already at its top edge (or is shorter than the screen): then there is nothing
        /// to pan down to and the swipe dismisses. Decided once, when the drag starts.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, !model.dismissal.isLeaving else { return false }
            let velocity = pan.velocity(in: pan.view)
            DebugHooks.trace("pan asks to begin, velocity=\(velocity) touches=\(pan.numberOfTouches)")
            guard abs(velocity.y) > abs(velocity.x) * 1.5 else { return false }
            if currentPageView?.firstDescendant(of: AnalysisInteractionHostView.self)?.isAnalysisGestureActive == true {
                // A press is lifting a subject or selecting text: the drag belongs to it.
                DebugHooks.trace("pan refused: Live Text / subject interaction in progress")
                return false
            }
            if velocity.y > 0 {
                if model.showInfo {
                    verticalPan = .hideInfo
                    return true
                }
                if let zoomView = currentZoomView, zoomView.isZooming || zoomView.isZoomBouncing {
                    // A pinch that is already under way stays a pinch.
                    DebugHooks.trace("pan refused: pinch in progress")
                    return false
                }
                if model.isZoomed, currentZoomView?.canScrollUp != false {
                    DebugHooks.trace("pan refused: zoomed photo can still pan down")
                    return false
                }
                guard isPresented else {
                    DebugHooks.trace("pan refused: still opening")
                    return false
                }
                verticalPan = .dismiss
                return true
            }
            guard velocity.y < 0, !model.showInfo, !model.isZoomed else { return false }
            verticalPan = .revealInfo
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// While the info is stacked under the media, a downward drag on the media puts the
        /// info away. Any other pan outside the pager's own scroll views must then wait for
        /// ours, so the same drag cannot do two things. Otherwise nothing is held back.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            model.infoCoversChrome && other is UIPanGestureRecognizer && !(other.view is UIScrollView)
        }

        @objc func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
            switch verticalPan {
            case .dismiss: handleDismissPan(pan)
            case .revealInfo: handleInfoPan(pan, revealing: true)
            case .hideInfo: handleInfoPan(pan, revealing: false)
            }
        }

        /// Info under the media (portrait iPhone): the media, the panel and the chrome all
        /// follow the finger 1:1 through `model.infoProgress`, and letting go settles on the
        /// side the drag was heading for. Info beside the media: the media follows the
        /// finger a little; letting go far or fast enough shows or hides the panel (the
        /// info button mirrors it: both drive `model.showInfo`). Info in the floating card
        /// (iPad): the same, with the media left still.
        private func handleInfoPan(_ pan: UIPanGestureRecognizer, revealing: Bool) {
            guard !model.infoIsInline else {
                handleStackedInfoPan(pan)
                return
            }
            let translation = pan.translation(in: pan.view)
            switch pan.state {
            case .began, .changed:
                if pan.state == .began { setPagingEnabled(false) }
                // Under the floating card (iPad) the media stays put, as in Photos.
                if !model.infoFloats {
                    model.infoDragOffset = ViewerMath.infoDragOffset(translationY: translation.y, revealing: revealing)
                }
            case .ended, .cancelled, .failed:
                setPagingEnabled(true)
                let velocity = pan.velocity(in: pan.view)
                let toggle = pan.state == .ended
                    && ViewerMath.shouldToggleInfo(translationY: translation.y, velocityY: velocity.y, revealing: revealing)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    if toggle { model.showInfo = revealing }
                    model.infoDragOffset = 0
                }
            default:
                break
            }
        }

        /// When the stacked-info drag last moved, to tell a flick from a finger at rest.
        private var infoLastMove = Date.distantPast
        private var infoLastY: CGFloat = 0

        private func handleStackedInfoPan(_ pan: UIPanGestureRecognizer) {
            // In the window: the pager itself is scaled and moved by this very drag.
            let translationY = pan.translation(in: pan.view?.window).y
            switch pan.state {
            case .began:
                setPagingEnabled(false)
                freezeZoomView()
                model.beginInfoDrag()
                infoLastMove = .now
                infoLastY = translationY
                fallthrough
            case .changed:
                if translationY != infoLastY {
                    infoLastMove = .now
                    infoLastY = translationY
                }
                model.updateInfoDrag(translationY: translationY)
                DebugHooks.trace("info drag translation=\(translationY) progress=\(model.infoProgress)")
            case .ended, .cancelled, .failed:
                setPagingEnabled(true)
                unfreezeZoomView()
                let velocityY = ViewerMath.releaseVelocity(reported: pan.velocity(in: pan.view?.window).y,
                                                           sinceLastMove: Date.now.timeIntervalSince(infoLastMove))
                DebugHooks.trace("info drag ends translation=\(translationY) velocity=\(velocityY) progress=\(model.infoProgress)")
                model.endInfoDrag(velocityY: velocityY, cancelled: pan.state != .ended)
            default:
                break
            }
        }

        private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
            // Measured in the window: the pager's own view is scaled and moved by this
            // very drag, which would feed back into a translation taken in it.
            let translation = pan.translation(in: pan.view?.window)
            switch pan.state {
            case .began:
                setPagingEnabled(false) // a diagonal drag must not also nudge the pages sideways
                freezeZoomView() // nor pan or pinch the photo under the finger
                dismissDirection = ViewerMath.DismissDirection()
                let geometry = mediaGeometry(in: pan.view)
                model.beginDismissDrag(grab: pan.location(in: pan.view), mediaRect: geometry?.media, visibleRect: geometry?.visible)
                fallthrough
            case .changed:
                dismissDirection.track(translationY: translation.y)
                model.updateDismissDrag(translation: CGSize(width: translation.x, height: translation.y))
            case .ended, .cancelled, .failed:
                setPagingEnabled(true)
                let dismiss = pan.state == .ended && dismissDirection.shouldDismiss
                onDismissRelease(dismiss, pan.velocity(in: pan.view?.window))
                if model.dismissal.phase == .flying {
                    // A zoomed photo returns to its fitted size on the way into the cell.
                    currentZoomView?.zoomOutForDismissal(duration: 0.12)
                } else if !model.dismissal.isLeaving {
                    unfreezeZoomView()
                }
            default:
                break
            }
        }

        // MARK: The presentation's own dismissal gestures

        private var gates: [PresentationGestureGate] = []

        /// The presentation the viewer sits in brings its own pull-down, pinch and
        /// edge-swipe dismissal, which shrinks the whole viewer into a card. The presenter
        /// turns that off, but a touch that lands while the viewer is still zooming open
        /// gets through regardless. Every view above the pager that carries recognisers
        /// therefore gets a gate they have to wait for, and which never lets them through.
        func holdBackPresentationGestures(above view: UIView) {
            guard gates.isEmpty else { return }
            var ancestor = view.superview
            while let host = ancestor, !(host is UIWindow) {
                if host.gestureRecognizers?.contains(where: PresentationGestureGate.holdsBack) == true {
                    let gate = PresentationGestureGate()
                    host.addGestureRecognizer(gate)
                    gates.append(gate)
                }
                ancestor = host.superview
            }
        }

        func releasePresentationGestures() {
            for gate in gates { gate.view?.removeGestureRecognizer(gate) }
            gates = []
        }

        // MARK: The page under the finger

        private var currentPageView: UIView? { pageController?.viewControllers?.first?.view }

        private var currentZoomView: ZoomingScrollView? {
            currentPageView?.firstDescendant(of: ZoomingScrollView.self)
        }

        /// The zoom view's own pan starts on the same touch and may already have pulled
        /// the photo a little: its gestures are switched off and the photo put back.
        private func freezeZoomView() {
            guard let zoomView = currentZoomView else { return }
            zoomView.isFrozen = true
            zoomView.settleContentOffset()
        }

        private func unfreezeZoomView() {
            currentZoomView?.isFrozen = false
        }

        /// Where the photo or video frame is drawn right now, in `view`'s coordinates:
        /// its frame at rest (unzoomed) and the part of it actually on screen.
        private func mediaGeometry(in view: UIView?) -> (media: CGRect, visible: CGRect)? {
            guard let view, let page = currentPageView else { return nil }
            if let zoomView = page.firstDescendant(of: ZoomingScrollView.self) {
                guard let rects = zoomView.imageRects else { return nil }
                let visible = zoomView.convert(rects.visible, to: view).intersection(view.bounds)
                guard !visible.isNull else { return nil }
                return (zoomView.convert(rects.fitted, to: view), visible)
            }
            if let host = page.firstDescendant(of: PlayerLayerHostView.self) {
                let video = host.playerLayer.videoRect
                guard video.width > 1, video.height > 1 else { return nil }
                let rect = host.convert(video, to: view)
                return (rect, rect)
            }
            return nil
        }

        private func setPagingEnabled(_ enabled: Bool) {
            guard let view = pageController?.view else { return }
            for case let scrollView as UIScrollView in view.subviews { scrollView.isScrollEnabled = enabled }
        }
    }
}

/// Tells the pager when its view has joined the presentation's view hierarchy, and
/// when the presentation has finished opening.
private final class ViewerPageViewController: UIPageViewController {
    var onAppearing: (UIView) -> Void = { _ in }
    /// The presentation's opening transition has finished (or there was none).
    var onPresented: () -> Void = {}

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        DebugHooks.trace("viewer appearing")
        onAppearing(view)
        let isQueued = transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
            self?.onPresented()
        }
        if isQueued != true { onPresented() }
    }
}

/// Never recognises anything itself. The other recognisers on its view (hover aside)
/// must wait for it to fail, and it only fails once every finger has lifted, so they
/// never begin.
private final class PresentationGestureGate: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static func holdsBack(_ recognizer: UIGestureRecognizer) -> Bool {
        !(recognizer is PresentationGestureGate) && !(recognizer is UIHoverGestureRecognizer)
    }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if event.allTouches?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) != false { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view === view && Self.holdsBack(other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Hosts one SwiftUI page and remembers which item it shows.
final class ViewerPageController: UIHostingController<AnyView> {
    let itemID: MediaItem.ID

    init(item: MediaItem, model: ViewerModel, library: Library) {
        itemID = item.id
        super.init(rootView: AnyView(ViewerPage(item: item).environment(model).environment(library)))
        safeAreaRegions = []
        view.backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

private extension UIView {
    func firstDescendant<T: UIView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T ?? subview.firstDescendant(of: type) { return match }
        }
        return nil
    }
}

#elseif os(macOS)
import AppKit

/// On the Mac a single page is shown; arrow keys, hover buttons and a two-finger
/// trackpad swipe move between items.
struct ViewerPager: View {
    let model: ViewerModel
    let library: Library
    let currentID: MediaItem.ID?
    let itemsVersion: Int

    @State private var isHovering = false

    var body: some View {
        ZStack {
            if let item = model.currentItem {
                ViewerPage(item: item)
                    .id(item.id)
                    .transition(.opacity)
            }
            HStack {
                edgeButton("chevron.left", label: "Previous", enabled: model.canStepBackward) { model.step(by: -1) }
                Spacer()
                edgeButton("chevron.right", label: "Next", enabled: model.canStepForward) { model.step(by: 1) }
            }
            .padding(.horizontal, 14)
        }
        .animation(.easeOut(duration: 0.12), value: currentID)
        .background(SwipeMonitor(isEnabled: !model.isZoomed) { model.step(by: $0) })
        .onHover { isHovering = $0 }
    }

    private func edgeButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isHovering && enabled ? 1 : 0)
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Turns a horizontal two-finger trackpad swipe over the viewer into one page step.
private struct SwipeMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> SwipeMonitorView { SwipeMonitorView() }

    func updateNSView(_ view: SwipeMonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onSwipe = onSwipe
    }
}

private final class SwipeMonitorView: NSView {
    var isEnabled = true
    var onSwipe: (Int) -> Void = { _ in }

    private var monitor: Any?
    private var travelX: CGFloat = 0
    private var travelY: CGFloat = 0
    private var didFire = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        // A local monitor only sees this app's own events.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    private func handle(_ event: NSEvent) {
        guard isEnabled, event.window === window, event.hasPreciseScrollingDeltas,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.phase == .began {
            travelX = 0
            travelY = 0
            didFire = false
        }
        guard event.phase == .began || event.phase == .changed, !didFire else { return }
        travelX += event.scrollingDeltaX
        travelY += abs(event.scrollingDeltaY)
        if abs(travelX) > 60, abs(travelX) > travelY * 2 {
            didFire = true
            onSwipe(travelX < 0 ? 1 : -1)
        }
    }
}
#endif
