import SwiftUI

@main
struct SparagneApp: App {
    /// Opened once, in `ContentView`; the Settings scene shares the engine
    /// built with it.
    @State private var store: AppStore?
    /// Created with the store, and shared with the Settings scene so the
    /// account lives in one place.
    @State private var engine: SyncEngine?
    @State private var launchFailure: LaunchFailure?
    /// Quitting waits for the pending void to be applied (`AppDelegate`).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView(store: $store, engine: $engine, launchFailure: $launchFailure)
                .onChange(of: store.map(ObjectIdentifier.init)) {
                    appDelegate.store = store
                    if let store {
                        DueReminders.shared.start(store)
                        // A demo database is not the user's money.
                        if LaunchOptions.database == nil { AutomaticBackups.shared.start(store.core) }
                    }
                }
        }
        // No system title bar and no toolbar: the window draws its own top
        // bar (`TopBar`), and `WindowChrome` moves the traffic lights into it.
        .windowStyle(.hiddenTitleBar)
        .commands { SparagneCommands(store: store, engine: engine) }

        Settings {
            SettingsView(store: store, engine: engine)
                .preferredColorScheme(.dark)
                .followsSystemContrast()
        }
    }
}
