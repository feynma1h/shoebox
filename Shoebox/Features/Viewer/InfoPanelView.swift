import SwiftUI

/// Metadata for the current item: a trailing inspector on Mac / iPad, a sheet on iPhone.
/// Text only. Location is shown as coordinates, never on a map (maps need the network).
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
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.filename)
                        .font(.headline)
                        .lineLimit(3)
                    Text((loaded?.captureDate ?? item.date).formatted(date: .complete, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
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
