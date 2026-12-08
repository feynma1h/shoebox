#if os(iOS)
import SwiftUI
import UIKit

/// The viewer's trash button: asks before deleting in a pop-up that grows out of the
/// button itself, as Photos' trash button does. The system only morphs a pop-up out of
/// a toolbar item (one presented from a custom button, SwiftUI or UIKit, just points at
/// it), so the button is the only item of a toolbar of its own.
struct DeletePopUpButton: UIViewRepresentable {
    let item: MediaItem
    let title: String
    let systemImage: String
    let isEnabled: Bool
    /// False inside a glass group that already draws the background (the viewer's
    /// landscape and iPad top row): the item then drops its own glass circle.
    var drawsOwnBackground = true

    @Environment(\.mediaActions) private var actions
    @Environment(Library.self) private var library

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIToolbar {
        let toolbar = UIToolbar()
        toolbar.setBackgroundImage(UIImage(), forToolbarPosition: .any, barMetrics: .default)
        toolbar.setShadowImage(UIImage(), forToolbarPosition: .any)
        let coordinator = context.coordinator
        let trash = UIBarButtonItem(image: UIImage(systemName: systemImage), primaryAction: nil)
        trash.primaryAction = UIAction(image: UIImage(systemName: systemImage)) { [weak trash, weak toolbar] _ in
            guard let trash, let toolbar else { return }
            coordinator.confirm(from: trash, in: toolbar)
        }
        trash.hidesSharedBackground = !drawsOwnBackground
        toolbar.items = [trash]
        coordinator.item = trash
        return toolbar
    }

    func updateUIView(_ toolbar: UIToolbar, context: Context) {
        let coordinator = context.coordinator
        coordinator.item?.isEnabled = isEnabled
        coordinator.item?.accessibilityLabel = title
        coordinator.message = DeleteConfirmationText.message(for: item, library: library)
        coordinator.deleteTitle = DeleteConfirmationText.button(for: item)
        let item = item, actions = actions
        coordinator.delete = { actions?.delete(item) }
    }

    @MainActor
    final class Coordinator {
        weak var item: UIBarButtonItem?
        var message = ""
        var deleteTitle = ""
        var delete: () -> Void = {}

        func confirm(from button: UIBarButtonItem, in toolbar: UIToolbar) {
            guard let presenter = Self.presenter(for: toolbar) else { return }
            let sheet = UIAlertController(title: nil, message: message, preferredStyle: .actionSheet)
            let delete = delete
            sheet.addAction(UIAlertAction(title: deleteTitle, style: .destructive) { _ in delete() })
            sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            sheet.popoverPresentationController?.sourceItem = button
            presenter.present(sheet, animated: true)
        }

        /// The view controller showing `view`, or the one it presents on top.
        private static func presenter(for view: UIView) -> UIViewController? {
            var responder: UIResponder? = view
            while let next = responder?.next {
                if let controller = next as? UIViewController {
                    var top = controller
                    while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
                    return top
                }
                responder = next
            }
            return nil
        }
    }
}
#endif
