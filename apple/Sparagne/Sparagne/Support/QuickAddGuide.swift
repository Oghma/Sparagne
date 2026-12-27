import Foundation

/// One piece of the quick-add grammar: what is typed, what it means, and a
/// whole line using it.
struct QuickAddRule: Identifiable {
    let marker: String
    /// The word that may be typed instead, in the app's language.
    var word: String?
    let meaning: String
    let example: String

    var id: String { marker }
}

/// The quick-add grammar (`core/src/quick_add.rs`) as the panel's cheat sheet
/// and the Help page list it, for who would rather type than pick. The tests parse every example with the core, so
/// the list cannot teach a line the grammar refuses.
enum QuickAddGuide {
    static var rules: [QuickAddRule] {
        [
            QuickAddRule(
                marker: "-",
                word: String(localized: "expense"),
                meaning: String(localized: "An expense; the sign may be left out"),
                example: String(localized: "-12.50 pizza")
            ),
            QuickAddRule(
                marker: "+",
                word: String(localized: "income"),
                meaning: String(localized: "An income"),
                example: String(localized: "+1800 salary")
            ),
            QuickAddRule(
                marker: "r",
                word: String(localized: "refund"),
                meaning: String(localized: "A refund"),
                example: String(localized: "refund 20 shoes")
            ),
            QuickAddRule(
                marker: "#",
                meaning: String(localized: "The category"),
                example: String(localized: "-30 #food")
            ),
            QuickAddRule(
                marker: "@",
                meaning: String(localized: "The wallet; without it, the last one used"),
                example: String(localized: "-30 @cash")
            ),
            QuickAddRule(
                marker: ">",
                meaning: String(localized: "The flow; without it, the last one used"),
                example: String(localized: "-30 >groceries")
            ),
            QuickAddRule(
                marker: "!",
                meaning: String(localized: "Who it is for, when it is not you"),
                example: String(localized: "-30 pizza !elisa")
            ),
            QuickAddRule(
                marker: "5/9",
                meaning: String(localized: "The day; also 5/9/2026, 2026-09-05, yesterday or -3d"),
                example: String(localized: "-30 pizza yesterday")
            ),
            QuickAddRule(
                marker: "tw>",
                meaning: String(localized: "A transfer from the first wallet to the second"),
                example: String(localized: "tw> 100 @bank @cash")
            ),
            QuickAddRule(
                marker: "tf>",
                meaning: String(localized: "A transfer from the first flow to the second"),
                example: String(localized: "tf> 50 >unallocated >groceries")
            ),
        ]
    }

    /// What the list of markers does not say.
    static var notes: [String] {
        [
            String(localized: "Expense, income and refund can be a word instead of the sign, in English (expense, income, refund) or in Italian (uscita or spesa, entrata, rimborso): the word, a space, the amount."),
            String(localized: "Anything else on the line is the description. Part of a wallet's, a flow's or a person's name is enough: @ca finds Cash."),
            String(localized: "A name with spaces takes dashes in their place: #eating-out, @joint-account."),
            String(localized: "A > at the start of the line lists the commands, as \(AppShortcut.commandPalette.symbols) does."),
        ]
    }
}
