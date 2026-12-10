import SwiftUI

#if os(macOS)
/// Undo and Redo of the Mac editors: a pair of toolbar buttons, with ⌘Z and ⇧⌘Z. (On
/// iPhone and iPad they are items of `EditorToolbar`.)
struct EditorUndoControls: View {
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        ControlGroup {
            Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                .disabled(!canUndo)
                .keyboardShortcut("z", modifiers: .command)
                .help("Undo (⌘Z)")
            Button("Redo", systemImage: "arrow.uturn.forward", action: redo)
                .disabled(!canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .help("Redo (⇧⌘Z)")
        }
        .labelStyle(.iconOnly)
        .fixedSize()
    }
}
#endif
