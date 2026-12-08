import SwiftUI

/// Menu-bar commands (macOS) and hardware-keyboard shortcuts (iPadOS).
struct ShoeboxCommands: Commands {
    let library: Library

    @FocusedValue(\.appState) private var appState
    @FocusedValue(\.mediaActions) private var actions
    @FocusedValue(\.selectedMediaItem) private var selectedItem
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
    /// is open, otherwise the grid's selection.
    private var target: MediaItem? {
        if let appState, let viewer = appState.viewer {
            return viewer.items.first { $0.id == appState.viewerCurrentID }
        }
        return selectedItem
    }

    private var canChangeTarget: Bool {
        guard let target else { return false }
        return library.writeAccess(for: target.sourceID).isAllowed
    }

    /// Edit ▸ Cut / Copy / Paste / Select All. Copy puts the selected photo or
    /// video on the pasteboard (this Mac only); in a text field, and for the
    /// other items, the standard actions go to whatever has focus.
    private var pasteboardCommands: some Commands {
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { sendToResponder(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") {
                if !isEditingText, let target, let actions {
                    actions.copy(target)
                } else {
                    sendToResponder(#selector(NSText.copy(_:)))
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            Button("Paste") { sendToResponder(#selector(NSText.paste(_:))) }
                .keyboardShortcut("v", modifiers: .command)
            Button("Select All") { sendToResponder(#selector(NSText.selectAll(_:))) }
                .keyboardShortcut("a", modifiers: .command)
        }
    }

    /// Duplicate, Delete and Share for the selected photo or video, like Photos' Image menu.
    private var imageMenu: some Commands {
        CommandMenu("Image") {
            if let target, let url = library.url(for: target) {
                ShareLink(item: url) { Text("Share") }
            } else {
                Button("Share") {}.disabled(true)
            }
            Divider()
            Button("Duplicate") { if let target { actions?.duplicate(target) } }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!canChangeTarget || actions == nil)
            Divider()
            Button(target?.kind == .video ? "Delete Video…" : "Delete Photo…") {
                if let target { actions?.requestDelete(target) }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(!canChangeTarget || actions == nil || isEditingText)
            Button("Move to Recently Deleted") { if let target { actions?.delete(target) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!canChangeTarget || actions == nil || isEditingText)
            if let target, !canChangeTarget, library.writeAccess(for: target.sourceID) != .unavailable {
                Divider()
                Button("Why Can’t I Change This Drive?") { actions?.explainWriteAccess(for: target.sourceID) }
            }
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
