import SwiftUI

/// Menu-bar commands (macOS) and hardware-keyboard shortcuts (iPadOS).
struct ShoeboxCommands: Commands {
    let library: Library

    @FocusedValue(\.appState) private var appState
    @FocusedValue(\.mediaActions) private var actions
    @FocusedValue(\.selectedMediaItems) private var selectedItems
    @FocusedValue(\.selectAllMedia) private var selectAll
    @AppStorage(GridZoom.storageKey) private var zoomLevel = GridZoom.defaultLevel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add Drive or Folder…") { appState?.presentFolderPicker() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(appState == nil)
            Button("Rescan") { appState?.rescan(in: library) }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState == nil || library.sources.isEmpty)
        }
        #if os(macOS)
        pasteboardCommands
        imageMenu
        #endif
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { stepZoom(1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(zoomLevel >= GridZoom.maxLevel)
            Button("Zoom Out") { stepZoom(-1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(zoomLevel <= 0)
            Divider()
        }
    }

    private func stepZoom(_ delta: Int) {
        withAnimation(.snappy(duration: 0.3)) {
            zoomLevel = GridZoom.clamp(zoomLevel + delta)
        }
    }

    #if os(macOS)
    /// What the Image menu and Edit ▸ Copy act on: the viewer's photo while it
    /// is open, otherwise the grid's selection, in grid order.
    private var targets: [MediaItem] {
        if let appState, let viewer = appState.viewer {
            return viewer.items.first { $0.id == appState.viewerCurrentID }.map { [$0] } ?? []
        }
        return selectedItems ?? []
    }

    private var canChangeTargets: Bool {
        library.canChange(targets)
    }

    /// Edit ▸ Cut / Copy / Paste / Select All. Copy puts the selected photos and
    /// videos on the pasteboard (this Mac only) and Select All selects the whole
    /// grid; in a text field, and for the other items, the standard actions go to
    /// whatever has focus.
    private var pasteboardCommands: some Commands {
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { sendToResponder(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") {
                let targets = targets
                if !isEditingText, !targets.isEmpty, let actions {
                    actions.copy(targets)
                } else {
                    sendToResponder(#selector(NSText.copy(_:)))
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            Button("Paste") { sendToResponder(#selector(NSText.paste(_:))) }
                .keyboardShortcut("v", modifiers: .command)
            Button("Select All") {
                if !isEditingText, appState?.isViewerOpen != true, let selectAll {
                    selectAll()
                } else {
                    sendToResponder(#selector(NSText.selectAll(_:)))
                }
            }
            .keyboardShortcut("a", modifiers: .command)
        }
    }

    /// Duplicate, Delete and Share for the selected photos and videos, like Photos' Image menu.
    private var imageMenu: some Commands {
        CommandMenu("Image") {
            let targets = targets
            let urls = targets.compactMap { library.url(for: $0) }
            if urls.isEmpty {
                Button("Share") {}.disabled(true)
            } else {
                ShareLink(items: urls) { Text("Share") }
            }
            Divider()
            Button("Duplicate") { actions?.duplicate(targets) }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!canChangeTargets || actions == nil)
            Divider()
            Button(deleteTitle(targets)) {
                if targets.count == 1 {
                    actions?.requestDelete(targets[0])
                } else {
                    actions?.requestDelete(targets)
                }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(!canChangeTargets || actions == nil || isEditingText)
            Button("Move to Recently Deleted") {
                if targets.count == 1 {
                    actions?.delete(targets[0])
                } else {
                    actions?.delete(targets)
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!canChangeTargets || actions == nil || isEditingText)
            let blocked = library.blockedSources(of: targets).filter { library.writeAccess(for: $0) != .unavailable }
            if let sourceID = blocked.first {
                Divider()
                Button("Why Can’t I Change This Drive?") { actions?.explainWriteAccess(for: sourceID) }
            }
        }
    }

    /// "Delete Photo…", "Delete Video…", "Delete 12 Items…".
    private func deleteTitle(_ targets: [MediaItem]) -> String {
        switch targets.count {
        case 0: String(localized: "Delete…")
        case 1: targets[0].kind == .video ? String(localized: "Delete Video…") : String(localized: "Delete Photo…")
        default: String(localized: "\(BulkActionText.deleteButton(targets))…")
        }
    }

    /// A text field (the search field) has focus: its own editing comes first.
    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    private func sendToResponder(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
    #endif
}
