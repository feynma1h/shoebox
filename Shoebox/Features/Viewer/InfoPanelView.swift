import SwiftUI

/// Metadata for the current item, led by a summary card laid out like the one in Photos.
/// Beside the media on Mac, iPad and a landscape iPhone; under it on a portrait iPhone.
/// Text only. Location is shown as coordinates, never on a map or as a place name
/// (both would need the network). Read-only: nothing here can be edited.
struct InfoPanelView: View {
    let item: MediaItem

    @Environment(Library.self) private var library
    @State private var details: MediaDetails?
    @State private var detailsID: MediaItem.ID?

    private var sourceName: String? {
        library.sources.first { $0.id == item.sourceID }?.name
    }

    var body: some View {
        let loaded = detailsID == item.id ? details : nil
        let summary = ViewerFormat.infoSummary(item: item, details: loaded)
        Form {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.dateLine)
                        .font(.callout.weight(.medium))
                    Text(summary.filename)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .accessibilityElement(children: .combine)

                if summary.camera != nil || !summary.badges.isEmpty {
                    HStack(spacing: 6) {
                        Text(summary.camera ?? (item.kind == .video ? "Video" : "Photo"))
                            .font(.callout)
                        Spacer(minLength: 8)
                        ForEach(summary.badges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let lens = summary.lens { Text(lens) }
                    Text(summary.specs)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)

                if !summary.exposure.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(Array(summary.exposure.enumerated()), id: \.offset) { index, value in
                            if index > 0 { Divider() }
                            Text(value)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .accessibilityElement(children: .combine)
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
        .task(id: item.id) {
            let result = await library.details(for: item)
            guard !Task.isCancelled else { return }
            details = result
            detailsID = item.id
        }
    }
}
