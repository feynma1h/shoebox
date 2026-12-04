import SwiftUI

/// One row of square thumbnails. Rows (not cells) are the lazy unit, which
/// keeps the number of lazily managed views small for very large libraries.
struct GridRowView: View {
    let items: ArraySlice<MediaItem>
    let columns: Int
    let side: CGFloat
    let pixelSize: Int
    let selectedID: MediaItem.ID?
    let onOpen: (MediaItem) -> Void
    let onSelect: (MediaItem) -> Void

    var body: some View {
        HStack(spacing: GridMetrics.spacing) {
            ForEach(items) { item in
                MediaCell(
                    item: item,
                    pixelSize: pixelSize,
                    isSelected: item.id == selectedID,
                    onOpen: { onOpen(item) },
                    onSelect: { onSelect(item) }
                )
                .frame(width: side, height: side)
            }
        }
        .frame(maxWidth: .infinity, minHeight: side, maxHeight: side, alignment: .leading)
    }
}

struct MediaCell: View {
    let item: MediaItem
    let pixelSize: Int
    let isSelected: Bool
    let onOpen: () -> Void
    let onSelect: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(Library.self) private var library
    @Environment(\.thumbnailNamespace) private var namespace
    @State private var isHovering = false

    var body: some View {
        ThumbnailView(item: item, pixelSize: pixelSize)
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .video { VideoBadge(duration: item.duration) }
            }
            .overlay { highlight }
            .contentShape(.rect)
            .zoomTransitionSource(id: item.id, in: namespace)
            .cellGestures(onOpen: onOpen, onSelect: onSelect)
            #if os(macOS)
            .onHover { isHovering = $0 }
            #endif
            .contextMenu { menu }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(isSelected ? [.isButton, .isImage, .isSelected] : [.isButton, .isImage])
            .accessibilityAction { onOpen() }
    }

    @ViewBuilder
    private var highlight: some View {
        if isSelected {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
        } else if isHovering {
            Rectangle().fill(.white.opacity(0.12))
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Open", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpen)
        Button("Show in Folder", systemImage: "folder") {
            let folder = item.folderPath
            appState.show(folder.isEmpty ? .source(item.sourceID) : .folder(sourceID: item.sourceID, path: folder))
        }
        #if os(macOS)
        if let url = library.url(for: item) {
            Divider()
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        #endif
    }

    private var accessibilityLabel: String {
        let date = item.date.formatted(date: .long, time: .shortened)
        switch item.kind {
        case .photo:
            return String(localized: "Photo, \(item.filename), \(date)")
        case .video:
            if let duration = item.duration {
                let length = Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
                return String(localized: "Video, \(length), \(item.filename), \(date)")
            }
            return String(localized: "Video, \(item.filename), \(date)")
        }
    }
}

/// Duration (or a video glyph when the duration is unknown) in the cell corner.
struct VideoBadge: View {
    let duration: TimeInterval?

    var body: some View {
        Group {
            if let duration {
                Text(Duration.seconds(duration.rounded()).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                    .monospacedDigit()
            } else {
                Image(systemName: "video.fill")
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.7), radius: 2, y: 0.5)
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .lineLimit(1)
    }
}

private extension View {
    /// iOS: tap opens. macOS: click selects, double-click opens (like Photos).
    @ViewBuilder
    func cellGestures(onOpen: @escaping () -> Void, onSelect: @escaping () -> Void) -> some View {
        #if os(macOS)
        self
            .gesture(TapGesture(count: 2).onEnded { onOpen() })
            .simultaneousGesture(TapGesture().onEnded { onSelect() })
        #else
        self.onTapGesture { onOpen() }
        #endif
    }

    /// Marks the cell as the origin of the viewer's zoom transition (iOS).
    @ViewBuilder
    func zoomTransitionSource(id: MediaItem.ID, in namespace: Namespace.ID?) -> some View {
        #if os(iOS)
        if let namespace {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
