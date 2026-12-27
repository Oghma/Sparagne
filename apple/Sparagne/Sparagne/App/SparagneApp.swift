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
                    if let store { DueReminders.shared.start(store) }
                }
        }
        // No system title bar and no toolbar: the window draws its own top
        // bar (`TopBar`), and `WindowChrome` moves the traffic lights into it.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                post(AppShortcut.quickAdd.title, .focusQuickAdd)
                    .appShortcut(.quickAdd)
                    .disabled(store?.canWrite == false)

                // Not only a `>` typed in the quick-add line: a vault that is
                // only read has no line, and keeps its commands.
                post(AppShortcut.commandPalette.title, .openCommandPalette)
                    .appShortcut(.commandPalette)

                post(AppShortcut.duplicateLastRow.title, .duplicateLastRow)
                    .appShortcut(.duplicateLastRow)
                    .disabled(store?.canWrite == false)
            }

            // The standard View menu: the column is a property of the view,
            // not of the ledger's filters.
            CommandGroup(after: .toolbar) {
                Toggle(AppShortcut.showWalletColumn.title, isOn: storeToggle(\.showWalletColumn))
                    .appShortcut(.showWalletColumn)
                    .disabled(store == nil)
                // The widths dragged in the ledger's header.
                Button(String(localized: "Reset Column Widths")) { store?.resetLedgerColumns() }
                    .disabled(store?.ledgerColumns.isStandard ?? true)

                Divider()

                // The sheet tabs, ⌘1 to ⌘6 in the tab bar's order, as a
                // browser's tabs.
                ForEach(LedgerTab.allCases) { tab in
                    Button(tab.label) { store?.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(tab.shortcut))), modifiers: .command)
                }
            }

            CommandGroup(after: .importExport) {
                post(AppShortcut.importStatement.title, .importStatement)
                    .appShortcut(.importStatement)
                    .disabled(store?.currentVault == nil || store?.isReadOnly == true)

                post(AppShortcut.exportCSV.title, .exportCSV)
                    .appShortcut(.exportCSV)

                post(String(localized: "Export All Transactions\u{2026}"), .exportAllTransactions)
                    .disabled(store?.currentVault == nil)

                Divider()

                post(String(localized: "Back Up Database\u{2026}"), .backupDatabase)
                    .disabled(store == nil)
            }

            CommandMenu(String(localized: "Ledger")) {
                Button(AppShortcut.previousMonth.title) { store?.stepMonth(by: -1) }
                .appShortcut(.previousMonth)

                Button(AppShortcut.nextMonth.title) { store?.stepMonth(by: 1) }
                .appShortcut(.nextMonth)

                Divider()

                post(AppShortcut.find.title, .focusSearch)
                    .appShortcut(.find)

                Divider()

                Toggle(AppShortcut.showDeleted.title, isOn: storeToggle(\.showVoided))
                    .appShortcut(.showDeleted)
                    .disabled(store == nil)
                Toggle(AppShortcut.showTransfers.title, isOn: storeToggle(\.showTransfers))
                    .appShortcut(.showTransfers)
                    .disabled(store == nil)
            }

            CommandMenu(String(localized: "Vault")) {
                post(String(localized: "New Vault\u{2026}"), .newVault)
                post(String(localized: "Rename Vault\u{2026}"), .renameVault)
                    .disabled(!permissions.mayRename)
                // Greyed out for a shared vault I do not own: the core and
                // the server would both refuse the command anyway.
                post(String(localized: "Delete Vault\u{2026}"), .deleteVault)
                    .disabled(!permissions.mayDelete)
                // A member's way out of a shared vault; the owner deletes it.
                post(String(localized: "Leave Vault\u{2026}"), .leaveVault)
                    .disabled(!permissions.mayLeave)

                Divider()

                post(AppShortcut.manage.title, .openManagement)
                    .appShortcut(.manage)

                Button(AppShortcut.setup.title) { store?.tab = .setup }
                .appShortcut(.setup)

                Button(String(localized: "New Recurring\u{2026}")) { store?.requestNewRecurring() }
                .disabled(store?.canWrite != true)

                post(String(localized: "Move Between Flows\u{2026}"), .moveBetweenFlows)
                    .disabled(store?.canWrite != true)
                post(String(localized: "Move Between Wallets\u{2026}"), .moveBetweenWallets)
                    .disabled(store?.canWrite != true)
                post(String(localized: "New Loan\u{2026}"), .newLoan)
                    .disabled(store?.canWrite != true)
                post(String(localized: "New Home\u{2026}"), .newHome)
                    .disabled(store?.canWrite != true)
            }

            CommandGroup(replacing: .help) {
                post(AppShortcut.help.title, .showHelp)
                    .appShortcut(.help)
            }
        }

        Settings {
            SettingsView(engine: engine)
                .preferredColorScheme(.dark)
                .followsSystemContrast()
        }
    }

    /// A menu item that only tells the window it was chosen.
    private func post(_ title: String, _ name: Notification.Name) -> some View {
        Button(title) { NotificationCenter.default.post(name: name, object: nil) }
    }

    /// A menu toggle that is the store's own setting, which the palette also
    /// flips and the store remembers.
    private func storeToggle(_ setting: ReferenceWritableKeyPath<AppStore, Bool>) -> Binding<Bool> {
        Binding(
            get: { store?[keyPath: setting] ?? false },
            set: { store?[keyPath: setting] = $0 }
        )
    }

    /// The same rules as the top bar's vault selector and the palette
    /// (`VaultPermissions`).
    private var permissions: VaultPermissions {
        VaultPermissions(vault: store?.currentVault, engine: engine)
    }
}

/// Menu commands that act on the window's own views (a focus, a sheet, a file panel) reach them by name.
extension Notification.Name {
    /// ⌘K: opens the quick-add line over the grid.
    static let focusQuickAdd = Notification.Name("it.oghma.sparagne.focusQuickAdd")
    /// ⇧⌘P: opens the same panel as the command palette alone.
    static let openCommandPalette = Notification.Name("it.oghma.sparagne.openCommandPalette")
    /// ⌘?: the page with the quick-add grammar and the shortcuts.
    static let showHelp = Notification.Name("it.oghma.sparagne.showHelp")
    /// ⌘F: focuses the search field of the ledger header.
    static let focusSearch = Notification.Name("it.oghma.sparagne.focusSearch")
    /// ⌘D: copies the last row of the month into the empty line.
    static let duplicateLastRow = Notification.Name("it.oghma.sparagne.duplicateLastRow")
    /// ⌘⇧M: opens the management sheet.
    static let openManagement = Notification.Name("it.oghma.sparagne.openManagement")
    /// ⌥⌘E: exports the rows on screen as CSV.
    static let exportCSV = Notification.Name("it.oghma.sparagne.exportCSV")
    /// Vault menu and palette: the onboarding sheet again, for another vault.
    static let newVault = Notification.Name("it.oghma.sparagne.newVault")
    /// Vault menu and palette: rename the vault on screen.
    static let renameVault = Notification.Name("it.oghma.sparagne.renameVault")
    /// Vault menu and palette: the confirmation that deletes the vault on
    /// screen.
    static let deleteVault = Notification.Name("it.oghma.sparagne.deleteVault")
    /// Vault menu and palette: a member leaves the shared vault on screen.
    static let leaveVault = Notification.Name("it.oghma.sparagne.leaveVault")
    /// ⌘⇧I: imports a bank or card statement into the vault on screen.
    static let importStatement = Notification.Name("it.oghma.sparagne.importStatement")
    /// Vault menu, palette and the Riparto tab's top bar: money from one
    /// flow into several, once.
    static let moveBetweenFlows = Notification.Name("it.oghma.sparagne.moveBetweenFlows")
    /// Vault menu and palette: the same sheet on the wallets, money from one
    /// wallet into several.
    static let moveBetweenWallets = Notification.Name("it.oghma.sparagne.moveBetweenWallets")
    /// Vault menu, palette, the Patrimonio's top bar and its table: the
    /// «Nuovo prestito» sheet.
    static let newLoan = Notification.Name("it.oghma.sparagne.newLoan")
    /// The Patrimonio tab: one of a loan's sheets, the `LoanSheetRequest`
    /// as the object.
    static let loanSheet = Notification.Name("it.oghma.sparagne.loanSheet")
    /// Vault menu, palette, the Patrimonio's top bar and its «Case» card:
    /// the «Nuova casa» sheet.
    static let newHome = Notification.Name("it.oghma.sparagne.newHome")
    /// The Patrimonio tab: «Modifica casa», the home's id as the object.
    static let editHome = Notification.Name("it.oghma.sparagne.editHome")
    /// File menu: every transaction of the vault on screen as CSV.
    static let exportAllTransactions = Notification.Name("it.oghma.sparagne.exportAllTransactions")
    /// File menu: a copy of the whole database file.
    static let backupDatabase = Notification.Name("it.oghma.sparagne.backupDatabase")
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
