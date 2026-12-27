import SwiftUI

@main
struct SparagneApp: App {
    /// Opened once, in `ContentView`; the Settings scene shares the engine
    /// built with it.
    @State private var store: AppStore?
    /// Created with the store, and shared with the Settings scene so the
    /// account lives in one place.
    @State private var engine: SyncEngine?
    @State private var launchFailure: String?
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
            SettingsView(engine: engine)
                .preferredColorScheme(.dark)
                .followsSystemContrast()
        }
    }
}

/// The Settings window: the account with a sync engine, where the data lives without one, then what is about this Mac.
private struct SettingsView: View {
    let engine: SyncEngine?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let engine {
                AccountSettingsView(engine: engine)
            } else {
                FormGroup(String(localized: "Status")) {
                    Text(String(localized: "Sparagne stores everything locally, in Application Support."))
                        .font(Face.ui(13))
                        .foregroundStyle(Ink.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(width: Metrics.scaled(460), alignment: .topLeading)
                .environment(\.formMetrics, .sheet)
            }
            AppSettingsView()
        }
        .background(Ink.sheet)
        .containerBackground(Ink.sheet, for: .window)
    }
}
