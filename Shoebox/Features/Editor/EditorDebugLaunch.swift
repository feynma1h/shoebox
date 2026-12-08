#if DEBUG
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Test hook until the viewer has an Edit button:
///
/// - `SHOEBOX_DEBUG_EDIT=<filename fragment>` opens the editor on the first matching
///   photo or video once the library has loaded (full screen on iOS, a window on macOS).
/// - `SHOEBOX_DEBUG_EDIT_MODE=adjust|filters|crop` starts in that mode.
/// - `SHOEBOX_DEBUG_EDIT_DEMO=1` starts with a sample edit (Auto, Exposure, Vivid Warm,
///   a 4:3 crop, a slight straighten), to show each mode with something applied.
/// - `SHOEBOX_DEBUG_EDIT_TOOL=<adjustment>` selects that slider (e.g. `warmth`).
/// - `SHOEBOX_DEBUG_EDIT_OFF=1` switches the selected slider off (with the demo edit).
/// - `SHOEBOX_DEBUG_EDIT_TRIM=<start>,<end>` trims a video (seconds).
/// - `SHOEBOX_DEBUG_APPEARANCE=dark|light` (macOS) shows the app in that appearance.
///
/// It is started from the grid's thumbnails, the first view that has the library.
enum EditorDebugLaunch {
    private static var started = false
    private static let environment = ProcessInfo.processInfo.environment

    #if os(macOS)
    private static var window: NSWindow?
    #endif

    static func startIfRequested(library: Library) {
        guard !started, let fragment = environment["SHOEBOX_DEBUG_EDIT"] else { return }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            await library.waitUntilIdle()
            let items = library.items(in: .everything)
            guard let item = items.first(where: { $0.relativePath.contains(fragment) }) else {
                print("SHOEBOX_DEBUG_EDIT: no item matches \(fragment)")
                return
            }
            present(item, library: library)
        }
    }

    /// Applies the mode / demo / tool options to a freshly loaded editor.
    static func configure(_ model: EditorModel) {
        guard environment["SHOEBOX_DEBUG_EDIT"] != nil else { return }
        if environment["SHOEBOX_DEBUG_EDIT_DEMO"] != nil, model.recipe.isIdentity {
            model.applyAuto()
            model.recipe[.exposure] = 0.2
            model.recipe[.vibrance] = 0.3
            model.recipe[.definition] = 0.4
            model.recipe[.vignette] = 0.35
            model.recipe.filter = .vividWarm
            model.recipe.straighten = 4
            model.setAspect(.ratio4x3, portrait: false)
            if let crop = model.recipe.crop {
                model.recipe.crop = EditCropRect(x: crop.x + crop.width * 0.08, y: crop.y + crop.height * 0.08,
                                                 width: crop.width * 0.84, height: crop.height * 0.84)
            }
        }
        if let tool = environment["SHOEBOX_DEBUG_EDIT_TOOL"].flatMap(EditAdjustment.init(rawValue:)) {
            model.selectedTool = .adjustment(tool)
            if environment["SHOEBOX_DEBUG_EDIT_OFF"] != nil { model.toggle(.adjustment(tool)) }
        }
        if let mode = environment["SHOEBOX_DEBUG_EDIT_MODE"].flatMap(EditorModel.Mode.init(rawValue:)) {
            model.mode = mode
        }
    }

    /// `SHOEBOX_DEBUG_EDIT_TRIM=<start>,<end>` (seconds) starts the video editor with that trim.
    static func configure(_ model: VideoTrimModel) {
        guard environment["SHOEBOX_DEBUG_EDIT"] != nil, let value = environment["SHOEBOX_DEBUG_EDIT_TRIM"] else { return }
        let parts = value.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return }
        model.nudge(.start, by: parts[0] - model.trim.start)
        model.nudge(.end, by: parts[1] - model.trim.end)
    }

    private static func present(_ item: MediaItem, library: Library) {
        #if os(iOS)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        weak var host: UIViewController?
        let controller = UIHostingController(rootView: AnyView(
            EditorView(item: item) { host?.dismiss(animated: true) }
                .environment(library)
        ))
        controller.modalPresentationStyle = .fullScreen
        host = controller
        top.present(controller, animated: true)
        #else
        switch environment["SHOEBOX_DEBUG_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        let controller = NSHostingController(rootView: AnyView(
            EditorView(item: item) { EditorDebugLaunch.window?.close() }
                .environment(library)
        ))
        let window = NSWindow(contentViewController: controller)
        window.title = "Edit – \(item.filename)"
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        #endif
    }
}
#endif
