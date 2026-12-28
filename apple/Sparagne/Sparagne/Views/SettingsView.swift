import AppKit
import SparagneCore
import SwiftUI

/// The Settings window: a pane per subject in its toolbar, as macOS apps have
/// them. Every choice is followed by what it does.
struct SettingsView: View {
    /// `nil` until the database is open, as the engine is; the engine also in
    /// a demo database.
    let store: AppStore?
    let engine: SyncEngine?
    @Bindable var navigation = SettingsNavigation.shared

    var body: some View {
        TabView(selection: $navigation.pane) {
            ForEach(SettingsPane.allCases) { pane in
                content(pane)
                    .frame(width: Metrics.scaled(480), alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Ink.sheet)
                    .environment(\.formMetrics, .sheet)
                    .tabItem { Label(pane.label, systemImage: pane.symbol) }
                    .tag(pane)
            }
        }
        .containerBackground(Ink.sheet, for: .window)
    }

    @ViewBuilder
    private func content(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general: GeneralSettings(store: store)
        case .appearance: AppearanceSettings()
        case .reminders: ReminderSettings()
        case .backups: BackupSettings()
        case .account:
            if let engine {
                AccountSettingsView(engine: engine)
            } else {
                SettingsPage {
                    FormGroup(String(localized: "Status")) {
                        FormNote(
                            String(localized: "Sparagne stores everything locally, in Application Support."),
                            indented: false
                        )
                    }
                }
            }
        }
    }
}

/// The groups of one pane.
private struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A choice and, under it, what it does. The note goes to the control too,
/// which says it on hover and to VoiceOver: on the row it would reach
/// whatever else stands there, over what that says of itself.
private struct SettingRow<Content: View>: View {
    let label: String
    let note: String
    @ViewBuilder var content: (_ note: String) -> Content

    var body: some View {
        FormRow(label, help: note) { content(note) }
        FormNote(note)
            // VoiceOver has it as the control's hint.
            .accessibilityHidden(true)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    let store: AppStore?
    @Bindable var preferences = AppPreferences.shared

    var body: some View {
        SettingsPage {
            FormGroup(String(localized: "At launch")) {
                SettingRow(
                    label: String(localized: "Open on"),
                    note: String(localized: "The tab Sparagne shows when it opens, from the next time.")
                ) { note in
                    FormPicker(
                        label: String(localized: "Open on"),
                        selection: $preferences.openingTab,
                        options: LedgerTab.allCases,
                        title: { $0.label }
                    )
                    .frame(width: Metrics.scaled(180))
                    .accessibilityHint(note)
                }
            }

            FormGroup(String(localized: "Quick Add")) {
                SettingRow(
                    label: String(localized: "List of symbols"),
                    note: String(localized: "Shows under the line every symbol that can be typed, with an example, as the ? beside it does.")
                ) { note in
                    FormSwitch(label: String(localized: "List of symbols"), isOn: preferences.showsQuickAddGuide, help: note) {
                        preferences.showsQuickAddGuide = $0
                    }
                }
            }

            FormGroup(String(localized: "New entries")) {
                SettingRow(
                    label: String(localized: "Default wallet"),
                    note: String(localized: "The wallet of a new entry that names none, in the open vault. It is a choice of this Mac: it does not sync.")
                ) { note in
                    FormPicker(
                        label: String(localized: "Default wallet"),
                        selection: Binding(
                            get: { store?.chosenWalletId },
                            set: { store?.chosenWalletId = $0 }
                        ),
                        options: walletChoices,
                        title: walletTitle
                    )
                    .frame(width: Metrics.scaled(180))
                    .accessibilityHint(note)
                }
            }
            .disabled(store?.currentVault == nil)

            FormGroup(String(localized: "Investments")) {
                SettingRow(
                    label: String(localized: "Automatic prices"),
                    note: String(localized: "Once a day, when you open Wealth, asks CoinGecko (api.coingecko.com) for the coins' prices and Yahoo Finance (query1.finance.yahoo.com) for the prices of ETFs and shares; and, when you open the installments of a savings plan that wait, for the prices of their days. They get the coins' ids, the symbols of the listings, those days and your address on the network, never how many you hold or for how much; when you look one up, also the ISIN, the symbol or the name you typed. Off, they are asked only when you press Update prices, Look up or Ask for the price.")
                ) { note in
                    FormSwitch(label: String(localized: "Automatic prices"), isOn: preferences.updatesHoldingPrices, help: note) {
                        preferences.updatesHoldingPrices = $0
                    }
                }
            }

            FormGroup(LedgerTab.ledger.label) {
                SettingRow(
                    label: String(localized: "Search in"),
                    note: String(localized: "How far a search looks to start with; the control beside the field changes it.")
                ) { note in
                    FormPicker(
                        label: String(localized: "Search in"),
                        selection: Binding(
                            get: { preferences.searchScope },
                            set: { scope in
                                preferences.searchScope = scope
                                // Now too, or the choice would seem to do
                                // nothing.
                                store?.searchScope = scope
                            }
                        ),
                        options: SearchScope.allCases,
                        title: { $0.label }
                    )
                    .frame(width: Metrics.scaled(180))
                    .accessibilityHint(note)
                }
                toggle(.showDeleted, \.showVoided, String(localized: "Deleted entries stay among the others, struck through."))
                toggle(.showTransfers, \.showTransfers, String(localized: "Money moved between your own wallets or flows shows beside expenses and income."))
                toggle(.showWalletColumn, \.showWalletColumn, String(localized: "A column with the wallet of each entry."))
            }
            // The store has these three, which the menus flip as well.
            .disabled(store == nil)
        }
    }

    /// The last one used, then every active wallet of the open vault.
    private var walletChoices: [Uuid?] {
        [nil] + (store?.wallets ?? []).map { Optional($0.id) }
    }

    private func walletTitle(_ id: Uuid?) -> String {
        store?.wallets.first { $0.id == id }?.name ?? String(localized: "The last one used")
    }

    private func toggle(
        _ shortcut: AppShortcut,
        _ setting: ReferenceWritableKeyPath<AppStore, Bool>,
        _ note: String
    ) -> some View {
        SettingRow(label: shortcut.title, note: note) { note in
            HStack(spacing: 8) {
                FormSwitch(label: shortcut.title, isOn: store?[keyPath: setting] ?? false, help: note) {
                    store?[keyPath: setting] = $0
                }
                KeyCap(text: shortcut.symbols)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @Bindable var display = DisplaySettings.shared

    var body: some View {
        SettingsPage {
            FormGroup(String(localized: "Appearance")) {
                SettingRow(
                    label: String(localized: "Text size"),
                    note: String(localized: "Scales every text of the app, and the rows and columns that hold it.")
                ) { note in
                    FormPicker(
                        label: String(localized: "Text size"),
                        selection: $display.textSize,
                        options: TextSize.allCases,
                        title: { $0.label }
                    )
                    .frame(width: Metrics.scaled(180))
                    .accessibilityHint(note)
                }
                FormNote(String(localized: "Motion, contrast and colors follow System Settings, under Accessibility \u{25B8} Display."))
            }
        }
    }
}

// MARK: - Reminders

private struct ReminderSettings: View {
    private let reminders = DueReminders.shared

    var body: some View {
        SettingsPage {
            FormGroup(String(localized: "Reminders")) {
                SettingRow(
                    label: String(localized: "Notifications"),
                    note: String(localized: "At 9, on the days a recurring entry, an allocation or a savings plan installment falls due in any vault, with Sparagne closed too. The Dock icon always shows how many are waiting.")
                ) { note in
                    FormSwitch(label: String(localized: "Notifications"), isOn: reminders.isOn, help: note) { on in
                        Task { await reminders.setOn(on) }
                    }
                }
                if reminders.isRefused {
                    FormNote(
                        String(localized: "macOS does not let Sparagne notify you: allow it in System Settings, under Notifications."),
                        tone: .warning
                    )
                    if let url = DueNotification.systemSettings {
                        Button(String(localized: "Open System Settings")) { NSWorkspace.shared.open(url) }
                            .buttonStyle(.chrome(.bordered, small: true))
                            .explained(String(localized: "Open Sparagne's page under Notifications"))
                    }
                }
            }
        }
        .task { await reminders.checkPermission() }
    }
}

// MARK: - Backups

private struct BackupSettings: View {
    private let backups = AutomaticBackups.shared

    var body: some View {
        SettingsPage {
            FormGroup(String(localized: "Backups")) {
                SettingRow(
                    label: String(localized: "Automatic backup"),
                    note: String(localized: "Once a week Sparagne copies the database into its own folder and keeps the last four copies: File \u{25B8} Restore from Backup\u{2026} opens there. They are on this Mac: for a copy elsewhere, use Back Up Database\u{2026}")
                ) { note in
                    HStack(spacing: 8) {
                        FormSwitch(label: String(localized: "Automatic backup"), isOn: backups.isOn, help: note) { on in
                            Task { await backups.setOn(on) }
                        }
                        Spacer(minLength: 8)
                        if backups.last != nil, let folder = backups.folder {
                            Button(String(localized: "Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                            .buttonStyle(.chrome(.bordered, small: true))
                            .explained(String(localized: "Open the folder with the automatic backups"))
                        }
                    }
                }
                if let last = backups.last {
                    FormValueRow(String(localized: "Last one"), value: RecurringDayText.full(last))
                }
                if let failure = backups.failure {
                    FormNote(
                        String(localized: "The last automatic backup did not go through."),
                        tone: .warning,
                        detail: failure
                    )
                }
            }
        }
    }
}
