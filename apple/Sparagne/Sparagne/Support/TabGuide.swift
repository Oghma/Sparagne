import Foundation

/// What each tab is for and where to start on it, in the words of the Help
/// page, and in one sentence for the tooltip of its button.
extension LedgerTab {
    /// `"⌘2"`, as the View menu draws it.
    var symbols: String { "\u{2318}\(shortcut)" }

    /// One sentence.
    var purpose: String {
        switch self {
        case .summary: String(localized: "The year at a glance: what came in, what went out and what is left")
        case .ledger: String(localized: "The entries of the month, one per row, to write and correct")
        case .recurring: String(localized: "What repeats, such as rent, salary and subscriptions, to confirm when it falls due")
        case .allocation: String(localized: "Shares the money that came in among the flows, once per period")
        case .wealth: String(localized: "What you have and what you owe as of today: wallets, homes, loans and mortgages")
        case .setup: String(localized: "The vault's wallets, flows and categories, to create, rename and archive")
        }
    }

    /// What to do there, the first thing first.
    var steps: [String] {
        switch self {
        case .summary:
            [
                String(localized: "Start by recording an expense with \(AppShortcut.quickAdd.symbols): the figures fill in by themselves, up to the month chosen at the top."),
                String(localized: "When something waits for you, a strip at the top says so, and a click opens the tab that deals with it."),
            ]
        case .ledger:
            [
                String(localized: "Start from the empty line of the grid, or press \(AppShortcut.quickAdd.symbols) to write an entry on one line from any tab."),
                String(localized: "To correct an entry, select a cell and type; \(AppShortcut.undoSymbols) takes it back."),
                String(localized: "Import… at the top reads the statement your bank or card exports, or drop the file on the window."),
            ]
        case .recurring:
            [
                String(localized: "Start with New recurring entry at the top: how much, on which wallet and flow, and how often."),
                String(localized: "When one falls due it waits here: record it, with another amount if it changed, or skip it. Nothing reaches the Ledger by itself."),
            ]
        case .allocation:
            [
                String(localized: "Start with a plan: one line per flow, with a fixed amount, a percentage or whatever fills it up to its cap. The first lines are served first."),
                String(localized: "When a period is due, look at what each line would get and share it out, or skip it. Nothing moves by itself."),
                String(localized: "To move money just once, use Move… at the top."),
            ]
        case .wealth:
            [
                String(localized: "Start with New at the top, to add a loan or a home: the wallets' balances are already counted."),
                String(localized: "Select a loan to see its installments, what is left to pay and its schedule, and to add a rate change or an early repayment."),
            ]
        case .setup:
            [
                String(localized: "Start with the wallets, one for each place you keep money: an account, a card, cash."),
                String(localized: "Then the flows, what the money is meant for: groceries, holidays, emergencies. Type a name in the empty line of a table to add one."),
                String(localized: "The Vault card exports every entry and backs the database up."),
            ]
        }
    }
}
