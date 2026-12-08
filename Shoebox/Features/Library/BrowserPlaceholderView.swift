import SwiftUI

/// Why a browser page has no grid to show.
enum BrowserPlaceholder: Equatable {
    case welcome
    case loading
    case scanning(found: Int)
    case disconnected(name: String)
    case allDisconnected
    case failed(name: String, message: String)
    case noSearchResults(String)
    case noFilterResults(MediaFilter)
    case empty
}

struct BrowserPlaceholderView: View {
    let placeholder: BrowserPlaceholder

    @Environment(Library.self) private var library
    @Environment(AppState.self) private var appState

    var body: some View {
        switch placeholder {
        case .welcome:
            welcome
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .scanning(let found):
            ContentUnavailableView {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Scanning…")
                }
            } description: {
                Text("\(found) photos and videos found so far.")
                    .monospacedDigit()
            }
        case .disconnected(let name):
            ContentUnavailableView {
                Label("Drive Not Connected", systemImage: "externaldrive.badge.xmark")
            } description: {
                Text("Plug in “\(name)” to see its photos and videos. Shoebox remembers the drive, so there is nothing to set up again.")
            } actions: {
                Button("Check Again") { library.refreshAvailability() }
            }
        case .allDisconnected:
            ContentUnavailableView {
                Label("No Drives Connected", systemImage: "externaldrive.badge.xmark")
            } description: {
                Text("Plug in one of your drives to see its photos and videos, or add another drive or folder.")
            } actions: {
                Button("Check Again") { library.refreshAvailability() }
                addButton
            }
        case .failed(let name, let message):
            ContentUnavailableView {
                Label("Can’t Read “\(name)”", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { appState.rescan(in: library) }
            }
        case .noSearchResults(let text):
            ContentUnavailableView.search(text: text)
        case .noFilterResults(let filter):
            ContentUnavailableView {
                Label(filter == .videos ? "No Videos" : "No Photos", systemImage: filter == .videos ? "video.slash" : "photo")
            } description: {
                Text("Nothing here matches the current filter.")
            } actions: {
                Button("Show All Items") { appState.filter = .all }
            }
        case .empty:
            ContentUnavailableView(
                "No Photos or Videos",
                systemImage: "photo.on.rectangle.angled",
                description: Text("Shoebox didn’t find any photos or videos here.")
            )
        }
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Welcome to Shoebox", systemImage: "externaldrive.badge.plus")
        } description: {
            Text("Plug in a drive or memory card, then add it to browse its photos and videos.")
            Label("Everything stays on this device. Nothing is uploaded, and your files change only when you ask.", systemImage: "lock.shield")
                .font(.footnote)
                .padding(.top, 6)
        } actions: {
            addButton
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }

    private var addButton: some View {
        Button("Add Drive or Folder", systemImage: "plus") { appState.presentFolderPicker() }
    }
}
