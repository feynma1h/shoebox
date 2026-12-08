import SwiftUI

/// Undo and Redo of the editors: on iPhone and iPad a glass capsule beside the ×
/// button, as in Photos; on the Mac a pair of toolbar buttons. ⌘Z and ⇧⌘Z work
/// with a Mac or iPad keyboard.
struct EditorUndoControls: View {
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        #if os(iOS)
        HStack(spacing: 0) {
            button("Undo", systemImage: "arrow.uturn.backward", enabled: canUndo, action: undo)
                .keyboardShortcut("z", modifiers: .command)
            button("Redo", systemImage: "arrow.uturn.forward", enabled: canRedo, action: redo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: Capsule())
        #else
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
        #endif
    }

    #if os(iOS)
    private func button(_ title: LocalizedStringKey, systemImage: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .font(.system(size: 19, weight: .medium))
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
            .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .buttonStyle(.plain)
            .disabled(!enabled)
    }
    #endif
}
