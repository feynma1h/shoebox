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
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model, library: library) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                              options: [.interPageSpacing: 24])
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDismissPan(_:)))
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        controller.view.addGestureRecognizer(pan)
        context.coordinator.pageController = controller
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.onClose = onClose
        context.coordinator.sync(controller, itemsVersion: itemsVersion)
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        let model: ViewerModel
        let library: Library
        var onClose: () -> Void = {}
        weak var pageController: UIPageViewController?
        private var syncedVersion = -1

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

        // MARK: Swipe down to dismiss

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, !model.isZoomed else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.y > 0 && velocity.y > abs(velocity.x) * 1.5
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleDismissPan(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view)
            switch pan.state {
            case .began:
                setPagingEnabled(false) // a diagonal drag must not also nudge the pages sideways
                model.isDismissDragging = true
                model.dismissTranslation = CGSize(width: translation.x, height: translation.y)
            case .changed:
                model.dismissTranslation = CGSize(width: translation.x, height: translation.y)
            case .ended, .cancelled, .failed:
                setPagingEnabled(true)
                let velocity = pan.velocity(in: pan.view)
                if pan.state == .ended, ViewerMath.shouldDismiss(translationY: translation.y, velocityY: velocity.y) {
                    onClose() // keep the dragged pose; the presenter animates the rest away
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        model.dismissTranslation = .zero
                        model.isDismissDragging = false
                    }
                }
            default:
                break
            }
        }

        private func setPagingEnabled(_ enabled: Bool) {
            guard let view = pageController?.view else { return }
            for case let scrollView as UIScrollView in view.subviews { scrollView.isScrollEnabled = enabled }
        }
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

#elseif os(macOS)
import AppKit

/// On the Mac a single page is shown; arrow keys, hover buttons and a two-finger
/// trackpad swipe move between items.
struct ViewerPager: View {
    let model: ViewerModel
    let library: Library
    let currentID: MediaItem.ID?
    let itemsVersion: Int
    let onClose: () -> Void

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
