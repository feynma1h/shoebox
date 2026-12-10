import SwiftUI

/// The iPad's mode switch, as Photos for iPad's: one glass capsule beside the picture's leading
/// edge, with a button for each mode, its icon over its name. The chosen mode is drawn in the
/// primary style, the others in the secondary one.
///
/// It takes only the room its content needs: every button is as wide as the widest one and has
/// the system's default padding above and below it, so the whole capsule can be tapped, and the
/// capsule hugs them with that padding again (as Photos spaces its buttons).
/// What each button says comes from the caller (`title`), so it can follow the editor's state.
struct EditorModePill<Mode: Hashable & Identifiable>: View {
    let modes: [Mode]
    @Binding var mode: Mode
    let symbol: (Mode) -> String
    let title: (Mode) -> String

    var body: some View {
        VStack(spacing: 0) {
            ForEach(modes) { item in
                let isChosen = item == mode
                Button {
                    withAnimation(.snappy) { mode = item }
                } label: {
                    VStack {
                        Image(systemName: symbol(item))
                            .imageScale(.large)
                        Text(title(item))
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding()
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
    }
}
