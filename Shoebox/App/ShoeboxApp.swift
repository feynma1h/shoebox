import SwiftUI

@main
struct ShoeboxApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .task { await library.bootstrap() }
        }
        #if os(macOS)
        .windowResizability(.contentMinSize)
        #endif
        .commands {
            ShoeboxCommands(library: library)
            EditorCommands()
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(library)
        }
        #endif
    }
}
