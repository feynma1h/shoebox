#if DEBUG && os(macOS)
import AppKit

/// Test hook for scripted screenshots of the Mac viewer (nobody can click in CI).
///
/// `SHOEBOX_DEBUG_ACTIONS=<a>,<b>,…` replays real input events through the window, one a
/// second, starting `SHOEBOX_DEBUG_ACTIONS_DELAY` (default 4) seconds after the viewer opens:
/// `left` `right` `esc` `space` `info` (⌘I) are key presses; `click` / `dblclick` hit the
/// photo or the video, optionally at a fractional position (`dblclick@0.25:0.75`, origin top-left);
/// `drag` drags the photo 120 pt right and up; `wait` does nothing.
enum ViewerDebugHooks {
    private static var didRun = false

    static func runActionsIfRequested() async {
        let environment = ProcessInfo.processInfo.environment
        guard !didRun, let script = environment["SHOEBOX_DEBUG_ACTIONS"] else { return }
        didRun = true
        let delay = environment["SHOEBOX_DEBUG_ACTIONS_DELAY"].flatMap(Double.init) ?? 4
        try? await Task.sleep(for: .seconds(delay))
        for action in script.split(separator: ",") {
            perform(String(action))
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private static func perform(_ action: String) {
        // The window showing the viewer (state restoration may bring back others).
        let candidates = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.canBecomeMain }
        guard let window = candidates.first(where: { zoomView(in: $0.contentView?.superview) != nil }) ?? candidates.first else { return }
        window.makeKeyAndOrderFront(nil)
        let parts = action.split(separator: "@")
        switch parts.first.map(String.init) {
        case "left": key(123, characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!), flags: [.function, .numericPad], in: window)
        case "right": key(124, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!), flags: [.function, .numericPad], in: window)
        case "esc": key(53, characters: "\u{1B}", flags: [], in: window)
        case "space": key(49, characters: " ", flags: [], in: window)
        case "info": key(34, characters: "i", flags: .command, in: window)
        case "click": click(count: 1, at: fraction(parts), in: window)
        case "dblclick": click(count: 2, at: fraction(parts), in: window)
        case "drag": drag(in: window)
        default: break
        }
    }

    private static func fraction(_ parts: [Substring]) -> CGPoint {
        guard parts.count > 1 else { return CGPoint(x: 0.5, y: 0.5) }
        let numbers = parts[1].split(separator: ":").compactMap { Double($0) }
        return numbers.count == 2 ? CGPoint(x: numbers[0], y: numbers[1]) : CGPoint(x: 0.5, y: 0.5)
    }

    private static func key(_ code: UInt16, characters: String, flags: NSEvent.ModifierFlags, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
    }

    /// The photo's zoom view, or the video's player.
    private static func zoomView(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        // The page on screen, not a neighbour the pager keeps ready off to the side.
        if view is ZoomingScrollView || view is ViewerAVPlayerView || view is VideoFrameAnalysisNSView,
           !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty { return view }
        for subview in view.subviews {
            if let found = zoomView(in: subview) { return found }
        }
        return nil
    }

    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, count: Int, in window: NSWindow) {
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) {
            NSApp.sendEvent(event)
        }
    }

    private static func click(count: Int, at fraction: CGPoint, in window: NSWindow) {
        guard let target = zoomView(in: window.contentView?.superview) else {
            DebugHooks.trace("debug click: no photo or video view in \(NSApp.windows.count) windows")
            return
        }
        let local = CGPoint(x: target.bounds.width * fraction.x, y: target.bounds.height * fraction.y)
        let point = target.convert(local, to: nil)
        for number in 1...count {
            mouse(.leftMouseDown, at: point, count: number, in: window)
            mouse(.leftMouseUp, at: point, count: number, in: window)
        }
    }

    private static func drag(in window: NSWindow) {
        guard let target = zoomView(in: window.contentView?.superview) else { return }
        let start = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        mouse(.leftMouseDown, at: start, count: 1, in: window)
        for step in 1...6 {
            // Sent straight to the view: a synthetic drag has no real mouse-tracking loop behind it.
            if let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: start.x + CGFloat(step) * 20, y: start.y + CGFloat(step) * 20),
                                              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                (target as? ZoomingScrollView)?.mouseDragged(with: event)
            }
        }
        mouse(.leftMouseUp, at: NSPoint(x: start.x + 120, y: start.y + 120), count: 1, in: window)
    }
}
#endif
