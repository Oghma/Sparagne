import Foundation
import Observation
import SparagneCore

/// What a menu item, the palette or a button asks of the window it is in: a
/// focus, a sheet, a file panel, all state that belongs to the window's views.
enum WindowCommand: Equatable {
    /// ⌘K: opens the quick-add line over the grid.
    case focusQuickAdd
    /// ⇧⌘P: opens the same panel as the command palette alone.
    case openCommandPalette
    /// ⌘?: the page with the quick-add grammar and the shortcuts.
    case showHelp
    /// ⌘F: focuses the search field of the tab on screen.
    case focusSearch
    /// ⌘D: copies the last row of the month into the empty line.
    case duplicateLastRow
    /// ⌘⇧M: opens the management sheet.
    case openManagement
    /// ⌥⌘E: exports the rows on screen as CSV.
    case exportCSV
    /// The onboarding sheet again, for another vault.
    case newVault
    /// Rename the vault on screen.
    case renameVault
    /// The confirmation that deletes the vault on screen.
    case deleteVault
    /// A member leaves the shared vault on screen.
    case leaveVault
    /// ⌘⇧I: imports a bank or card statement into the vault on screen.
    case importStatement
    /// Money from one flow into several, once.
    case moveBetweenFlows
    /// The same sheet on the wallets, money from one wallet into several.
    case moveBetweenWallets
    /// The «Nuovo prestito» sheet.
    case newLoan
    /// One of a loan's sheets.
    case loanSheet(LoanSheetRequest)
    /// The «Nuova casa» sheet.
    case newHome
    /// «Modifica casa», for the home with this id.
    case editHome(Uuid)
    /// The «Nuovo investimento» sheet.
    case newHolding
    /// «Modifica investimento», for the one with this id.
    case editHolding(Uuid)
    /// Another of an investment's sheets.
    case holdingSheet(HoldingSheetRequest)
    /// Every transaction of the vault on screen as CSV.
    case exportAllTransactions
    /// A copy of the whole database file.
    case backupDatabase
    /// A backup in the place of the database.
    case restoreBackup
}

/// The commands of one window, made by it (`ContentView`) and put in its
/// environment; the menus reach the key window's through `FocusedValue`
/// (`SparagneCommands`).
///
/// A command is a moment, not a state: the views on screen hear it once
/// (`View.onWindowCommand`), and one that appears later does not.
@Observable
final class WindowCommands {
    struct Request {
        /// Counts up, so the same command asked twice is two requests.
        let id: Int
        let command: WindowCommand
    }

    /// The last command asked for, `nil` before the first.
    private(set) var latest: Request?

    func send(_ command: WindowCommand) {
        latest = Request(id: (latest?.id ?? 0) + 1, command: command)
    }
}
