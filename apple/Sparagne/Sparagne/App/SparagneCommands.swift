import SwiftUI
import SparagneCore

/// The menu bar. What belongs to the store goes to it; what belongs to a
/// window (a focus, a sheet, a file panel) to the key window's
/// `WindowCommands`.
struct SparagneCommands: Commands {
    let store: AppStore?
    let engine: SyncEngine?
    /// The key window's, which it publishes in `ContentView`.
    @FocusedValue(WindowCommands.self) private var window

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(AppShortcut.quickAdd.title, .focusQuickAdd)
                .appShortcut(.quickAdd)
                .disabled(store?.canWrite == false)

            // Not only a `>` typed in the quick-add line: a vault that is
            // only read has no line, and keeps its commands.
            item(AppShortcut.commandPalette.title, .openCommandPalette)
                .appShortcut(.commandPalette)

            item(AppShortcut.duplicateLastRow.title, .duplicateLastRow)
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
            item(AppShortcut.importStatement.title, .importStatement)
                .appShortcut(.importStatement)
                .disabled(store?.currentVault == nil || store?.isReadOnly == true)

            item(AppShortcut.exportCSV.title, .exportCSV)
                .appShortcut(.exportCSV)

            item(String(localized: "Export All Transactions\u{2026}"), .exportAllTransactions)
                .disabled(store?.currentVault == nil)

            Divider()

            item(String(localized: "Back Up Database\u{2026}"), .backupDatabase)
                .disabled(store == nil)
            // Without a store too: the database that does not open is the
            // one to replace.
            item(String(localized: "Restore from Backup\u{2026}"), .restoreBackup)
                .disabled(LaunchOptions.database != nil)
        }

        CommandMenu(String(localized: "Ledger")) {
            Button(AppShortcut.previousMonth.title) { store?.stepMonth(by: -1) }
            .appShortcut(.previousMonth)

            Button(AppShortcut.nextMonth.title) { store?.stepMonth(by: 1) }
            .appShortcut(.nextMonth)

            Divider()

            item(AppShortcut.find.title, .focusSearch)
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
            item(String(localized: "New Vault\u{2026}"), .newVault)
            item(String(localized: "Rename Vault\u{2026}"), .renameVault)
                .disabled(!permissions.mayRename)
            // Greyed out for a shared vault I do not own: the core and
            // the server would both refuse the command anyway.
            item(String(localized: "Delete Vault\u{2026}"), .deleteVault)
                .disabled(!permissions.mayDelete)
            // A member's way out of a shared vault; the owner deletes it.
            item(String(localized: "Leave Vault\u{2026}"), .leaveVault)
                .disabled(!permissions.mayLeave)

            Divider()

            item(AppShortcut.manage.title, .openManagement)
                .appShortcut(.manage)

            Button(AppShortcut.setup.title) { store?.tab = .setup }
            .appShortcut(.setup)

            Button(String(localized: "New Recurring\u{2026}")) { store?.requestNewRecurring() }
            .disabled(store?.canWrite != true)

            item(String(localized: "Move Between Flows\u{2026}"), .moveBetweenFlows)
                .disabled(store?.canWrite != true)
            item(String(localized: "Move Between Wallets\u{2026}"), .moveBetweenWallets)
                .disabled(store?.canWrite != true)
            item(String(localized: "New Loan\u{2026}"), .newLoan)
                .disabled(store?.canWrite != true)
            item(String(localized: "New Home\u{2026}"), .newHome)
                .disabled(store?.canWrite != true)
            item(String(localized: "New Investment\u{2026}"), .newHolding)
                .disabled(store?.canWrite != true)
        }

        CommandGroup(replacing: .help) {
            item(AppShortcut.help.title, .showHelp)
                .appShortcut(.help)
        }
    }

    /// A menu item that only tells the key window it was chosen; greyed out
    /// when there is none, or when Settings is in front of it.
    private func item(_ title: String, _ command: WindowCommand) -> some View {
        Button(title) { window?.send(command) }
            .disabled(window == nil)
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
