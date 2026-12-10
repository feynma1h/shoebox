import SwiftUI

/// Metadata for the current item, as a grouped form: a summary of when it was taken, its
/// name and the camera, then one section per kind of detail. The viewer shows it in an
/// inspector, which the system turns into a sheet on a narrow screen (iPhone) and a
/// column beside the media on iPad and the Mac.
/// Text only. Location is shown as coordinates, never on a map or as a place name
/// (both would need the network). Nothing here can be edited.
struct InfoPanelView: View {
    let item: MediaItem

    @Environment(Library.self) private var library
    @State private var details: MediaDetails?
    @State private var detailsID: MediaItem.ID?

    private var sourceName: String? {
        library.sources.first { $0.id == item.sourceID }?.name
    }

    private var loaded: MediaDetails? { detailsID == item.id ? details : nil }

    var body: some View {
        let _ = EditActivity.shared.revision // a video's length follows its trim
        let summary = ViewerFormat.infoSummary(item: item, details: loaded)
        Form {
            Section {
                VStack(alignment: .leading) {
                    Text(summary.dateLine)
                        .font(.headline)
                    Text(summary.filename)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

                LabeledContent(summary.camera ?? (item.kind == .video ? "Video" : "Photo")) {
                    Text(summary.badges.joined(separator: " · "))
                }
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading) {
                    if let lens = summary.lens { Text(lens) }
                    Text(summary.specs)
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)

                if !summary.exposure.isEmpty {
                    exposure(summary.exposure)
                }
            }
            ForEach(ViewerFormat.infoSections(item: item, details: loaded, sourceName: sourceName)) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        LabeledContent(row.label) {
                            Text(row.value)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: item.id) { await loadDetails() }
    }

    /// ISO, focal length, aperture, shutter… in one row, or one under another when the row
    /// does not fit (large text sizes, a narrow column).
    private func exposure(_ values: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    if index > 0 { Divider() }
                    Text(value)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(alignment: .leading) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    Text(value)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func loadDetails() async {
        let result = await library.details(for: item)
        guard !Task.isCancelled else { return }
        details = result
        detailsID = item.id
    }
}
