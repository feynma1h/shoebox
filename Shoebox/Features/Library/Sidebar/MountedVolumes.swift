#if os(macOS)
import AppKit
import SwiftUI

/// An external / removable volume currently mounted on this Mac.
nonisolated struct MountedVolume: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String

    var id: URL { url }
}

/// Watches which external volumes are mounted (local file-system metadata
/// only). Shoebox can list them, but the sandbox still requires the user to
/// grant access through the folder picker before anything can be read.
@Observable
final class MountedVolumeMonitor {
    private(set) var volumes: [MountedVolume] = []
    /// Bumps on every mount / unmount / rename.
    private(set) var changeCount = 0

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.changeCount += 1
                }
            }
        }
    }

    isolated deinit {
        stop()
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers = []
    }

    private func refresh() {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
            .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsRootFileSystem != true,
                  values.volumeIsBrowsable != false else { return nil }
            let isExternal = values.volumeIsInternal == false
                || values.volumeIsRemovable == true
                || values.volumeIsEjectable == true
            guard isExternal else { return nil }
            return MountedVolume(url: url, name: values.volumeName ?? url.lastPathComponent)
        }
    }
}

/// "Connect" suggestions for mounted volumes that are not in Shoebox yet.
struct AvailableVolumesSection: View {
    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState
    /// Owned and started by the sidebar: this section is empty (so gets no lifecycle
    /// callbacks of its own) exactly when it most needs to be watching for volumes.
    let monitor: MountedVolumeMonitor

    var body: some View {
        let suggestions = suggestions
        Group {
            if !suggestions.isEmpty {
                Section("Available Volumes") {
                    ForEach(suggestions) { volume in
                        HStack {
                            Label(volume.name, systemImage: "externaldrive.badge.plus")
                                .lineLimit(1)
                            Spacer()
                            Button("Connect") { appState.presentFolderPicker(startingAt: volume.url) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                // Its whole word: in a narrow sidebar the name gives way, not the button.
                                .fixedSize()
                                .help("Choose this volume in the folder picker to let Shoebox read it")
                        }
                        .selectionDisabled()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var suggestions: [MountedVolume] {
        // Reading `sources` keeps this in step with adds / removes, and each source's status
        // with a drive coming back: its root is not observable, and it is set when the drive
        // reconnects, after the mount that refreshed the volumes. Without the status, a drive
        // already in Shoebox was offered again after it was unplugged and plugged back in.
        let added = Set(library.sources.compactMap { source in
            library.status(of: source.id) == .disconnected ? nil : library.rootURL(of: source.id)?.standardizedFileURL.path
        })
        return monitor.volumes.filter { !added.contains($0.url.standardizedFileURL.path) }
    }
}
#endif
