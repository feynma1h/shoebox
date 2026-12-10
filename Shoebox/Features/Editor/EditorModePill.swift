import SwiftUI

/// The iPad's mode switch, as Photos for iPad's: one glass capsule beside the picture's leading
/// edge, with a button for each mode, its icon over its name. The chosen mode is drawn in the
/// primary style with a small yellow marker beside its icon, the others in the secondary style.
/// The current tool's and filter's names stay with their controls in the column, as in Photos.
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
                        // Photos' small yellow marker beside the chosen icon, at the system's
                        // spacing; a hidden one on the other side keeps the icon centred.
                        HStack {
                            marker.opacity(isChosen ? 1 : 0)
                            Image(systemName: symbol(item))
                                .imageScale(.large)
                            marker.hidden()
                        }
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

    private var marker: some View {
        Image(systemName: "arrowtriangle.right.fill")
            .imageScale(.small)
            .font(.caption2)
            .foregroundStyle(.yellow)
            .accessibilityHidden(true)
    }
}
