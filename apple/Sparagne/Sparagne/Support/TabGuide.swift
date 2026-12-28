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
        case .wealth: String(localized: "What you have and what you owe as of today: wallets, homes, investments, loans and mortgages")
        case .setup: String(localized: "The vault's wallets, flows and categories, to create, rename and archive")
        }
    }

    /// What the figures at the right of the tab bar are, on this tab.
    func statusHelp(searching: Bool) -> String {
        switch self {
        case .summary: String(localized: "What you saved this year up to the month on screen, and the total you had at its end")
        case .ledger:
            searching
                ? String(localized: "How many entries the search has found so far")
                : String(localized: "Average, count and sum of the entries on screen, or of the ones selected")
        case .recurring: String(localized: "How many recurring entries there are, and about how much they cost and bring in a month")
        case .allocation: String(localized: "How many lines the plan has, what they ask for, and when money was last shared out")
        case .wealth: String(localized: "How many loans are still running, and what their installments cost a month")
        case .setup: String(localized: "How many wallets, flows and categories are in use, the archived ones left out")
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
                String(localized: "Start with New at the top, to add a loan, a home or an investment: the wallets' balances are already counted."),
                String(localized: "Select a loan to see its installments and its schedule, and to add a rate change or an early repayment; select an investment to write its purchases and sales and to set up a savings plan, whose installments then wait here until you confirm what the broker bought."),
                String(localized: "An investment stays out of the Ledger: take the money moved to the broker out of its wallet with an expense, or it counts twice. The price of a coin comes by itself, and so does the one of an ETF or a share once you choose its listing by ISIN; the others you type. With Automatic prices off in Settings, no price is asked for until you press a button that does."),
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
