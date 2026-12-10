import SwiftUI

/// Subfolders of the folder being browsed, as tiles with a cover thumbnail.
struct FolderTilesView: View {
    let folders: [FolderNode]
    let onOpen: (FolderNode) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var minimum = Metrics.Library.Scaled.folderTileMinimum

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), alignment: .top)], alignment: .leading) {
            ForEach(folders) { folder in
                // An adaptive column is narrower than two minimums, or another column would fit.
                FolderTile(folder: folder, maximumSide: 2 * minimum) { onOpen(folder) }
            }
        }
        .scenePadding()
    }
}

struct FolderTile: View {
    let folder: FolderNode
    /// The widest the tile can get, for the cover's thumbnail size.
    var maximumSide: CGFloat
    let action: () -> Void

    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .subheadline) private var corner = Metrics.Library.Scaled.cardCorner

    private var shape: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(corner)), isUniform: true)
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading) {
                cover
                VStack(alignment: .leading, spacing: 0) {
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
                    ThumbnailView(item: item, pixelSize: ThumbnailTier.pixelSize(points: maximumSide, scale: displayScale))
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay {
                            Image(systemName: "folder")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .clipShape(shape)
            .overlay {
                // A hairline: one pixel.
                shape.stroke(.separator, lineWidth: 1 / displayScale)
            }
            .contentShape(shape)
    }
}
