import SwiftUI

/// Subfolders of the folder being browsed, as tiles with a cover thumbnail.
struct FolderTilesView: View {
    let folders: [FolderNode]
    let onOpen: (FolderNode) -> Void

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 190), spacing: 14, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(folders) { folder in
                FolderTile(folder: folder) { onOpen(folder) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 18)
    }
}

struct FolderTile: View {
    let folder: FolderNode
    let action: () -> Void

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                cover
                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(folder.itemCount, format: .number)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Folder \(folder.name), \(folder.itemCount) items")
        .accessibilityAddTraits(.isButton)
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let item = folder.cover {
                    ThumbnailView(item: item, pixelSize: ThumbnailTier.pixelSize(points: 190, scale: displayScale))
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay {
                            Image(systemName: "folder")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5)
            }
            .contentShape(.rect(cornerRadius: 12))
    }
}
