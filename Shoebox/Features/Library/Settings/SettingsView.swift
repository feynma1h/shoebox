import SwiftUI

/// Settings content, shared by the macOS Settings scene and the iOS sheet.
struct SettingsView: View {
    @Environment(Library.self) private var library
    @State private var cacheSize: Int64?
    @State private var isClearing = false

    var body: some View {
        Form {
            Section("Privacy") {
                Label {
                    Text("Shoebox works entirely on this device. It has no network access; your photos are never uploaded, and files on your drives change only when you duplicate, delete or recover them.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.tint)
                }
            }

            Section {
                LabeledContent("Thumbnail Cache", value: cacheSize.map { $0.formatted(.byteCount(style: .file)) } ?? "—")
                Button("Clear Cache") {
                    Task {
                        isClearing = true
                        await library.clearCaches()
                        CellThumbnailCache.shared.removeAll()
                        cacheSize = await library.cacheSizeInBytes()
                        isClearing = false
                    }
                }
                .disabled(isClearing || cacheSize == 0)
            } header: {
                Text("Storage")
            } footer: {
                Text("Shoebox keeps thumbnails in its own cache on this device so drives browse quickly. Clearing it never touches your drives.")
            }

            Section("About") {
                LabeledContent("Version", value: Self.version)
            }
        }
        .formStyle(.grouped)
        .task { cacheSize = await library.cacheSizeInBytes() }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}

#if os(iOS)
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsView()
                .navigationTitle("Settings")
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        // Regular, not prominent: settings apply as they change, so Done only
                        // closes the sheet and confirms nothing.
                        Button("Done") { dismiss() }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            // Its whole word; the bar would otherwise squeeze it.
                            .fixedSize()
                    }
                    // The button draws its own glass.
                    .sharedBackgroundVisibility(.hidden)
                }
        }
    }
}
#endif
