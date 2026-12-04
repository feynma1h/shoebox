import SwiftUI

/// Menu-bar commands (macOS) and hardware-keyboard shortcuts (iPadOS).
struct ShoeboxCommands: Commands {
    let library: Library

    @FocusedValue(\.appState) private var appState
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
}
