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
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        #endif
        .commands {
            ShoeboxCommands(library: library)
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(library)
                .frame(width: 480)
                .fixedSize(horizontal: false, vertical: true)
        }
        #endif
    }
}
