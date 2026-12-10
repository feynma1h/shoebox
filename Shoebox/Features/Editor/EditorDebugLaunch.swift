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
/// - `SHOEBOX_DEBUG_EDIT_TRIM=<start>,<end>` trims a video (seconds); `SHOEBOX_DEBUG_EDIT_MUTE=1`
///   removes its sound; `SHOEBOX_DEBUG_EDIT_MODE=video` is its Video tab.
/// - `SHOEBOX_DEBUG_APPEARANCE=dark|light` (macOS) shows the app in that appearance.
/// - `SHOEBOX_DEBUG_EDIT_IN_VIEWER=<seconds>` with `SHOEBOX_DEBUG_OPEN=<fragment>`: that long after
///   the viewer shows, it opens its editor on that item as its Edit button does (on the Mac, in
///   the viewer's window), instead of `SHOEBOX_DEBUG_EDIT`'s separate presentation.
/// - `SHOEBOX_DEBUG_EDIT_CLOSE_AFTER=<seconds>` closes the photo editor that long after it opens.
/// - `SHOEBOX_DEBUG_EDIT_GROUPS=all|<group>,<group>` (macOS, e.g. `blackAndWhite,vignette`) opens
///   those Adjust groups and their Options (the others closed).
///
/// It is started from the grid's thumbnails, the first view that has the library.
enum EditorDebugLaunch {
    private static var started = false
    private static let environment = ProcessInfo.processInfo.environment

    #if os(macOS)
    private static var window: NSWindow?
    #endif

    /// The viewer opens its editor as soon as it shows (see `SHOEBOX_DEBUG_EDIT_IN_VIEWER`).
    static var editsInViewer: Bool { environment["SHOEBOX_DEBUG_EDIT_IN_VIEWER"] != nil }

    /// How long the viewer shows before its editor opens: `SHOEBOX_DEBUG_EDIT_IN_VIEWER=<seconds>`
    /// (1 when not a number).
    static var editInViewerDelay: Double { environment["SHOEBOX_DEBUG_EDIT_IN_VIEWER"].flatMap(Double.init) ?? 1 }

    /// `SHOEBOX_DEBUG_EDIT_CLOSE_AFTER=<seconds>`: the photo editor closes (as Cancel does) that
    /// long after it opens, so the closing can be watched.
    static var closeAfter: Double? { environment["SHOEBOX_DEBUG_EDIT_CLOSE_AFTER"].flatMap(Double.init) }

    /// The Adjust groups the Mac sidebar opens (see `SHOEBOX_DEBUG_EDIT_GROUPS`); nil for its own choice.
    static var openGroups: Set<EditAdjustment.Group>? {
        guard let value = environment["SHOEBOX_DEBUG_EDIT_GROUPS"] else { return nil }
        if value == "all" { return Set(EditAdjustment.Group.allCases) }
        return Set(value.split(separator: ",").compactMap { EditAdjustment.Group(rawValue: String($0)) })
    }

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
        guard environment["SHOEBOX_DEBUG_EDIT"] != nil || editsInViewer else { return }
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

    /// The video editor: `SHOEBOX_DEBUG_EDIT_TRIM=<start>,<end>` (seconds) trims it,
    /// `SHOEBOX_DEBUG_EDIT_MUTE=1` removes its sound, `SHOEBOX_DEBUG_EDIT_MODE` also takes
    /// `video`, and the photo options (demo edit, tool, off) apply to its frame.
    static func configure(_ model: VideoEditorModel) {
        guard environment["SHOEBOX_DEBUG_EDIT"] != nil || editsInViewer else { return }
        if let value = environment["SHOEBOX_DEBUG_EDIT_TRIM"] {
            let parts = value.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                model.nudge(.start, by: parts[0] - model.trim.start)
                model.nudge(.end, by: parts[1] - model.trim.end)
            }
        }
        if environment["SHOEBOX_DEBUG_EDIT_MUTE"] != nil { model.toggleMute() }
        if let tab = environment["SHOEBOX_DEBUG_EDIT_MODE"].flatMap(VideoEditorModel.Tab.init(rawValue:)) {
            model.tab = tab
        }
        Task {
            // The tools need the frame first.
            while model.editor.state == .loading { try? await Task.sleep(for: .milliseconds(50)) }
            configure(model.editor)
        }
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
                .editorPanelHost()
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
