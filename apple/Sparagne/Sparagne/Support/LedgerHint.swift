import Foundation
import SparagneCore

/// What the Mastro's columns are and what their cells take, as their
/// tooltips and VoiceOver say it. Every example here is read by the cell's
/// own parser in the tests, so none of them can promise what a cell refuses.
enum LedgerHint {
    /// The column's heading: what it holds and, in a vault that may be
    /// written, what to type in it.
    static func heading(_ field: RowField, editable: Bool) -> String {
        let meaning = meaning(of: field)
        return editable ? "\(meaning) \(cell(field))" : meaning
    }

    private static func meaning(of field: RowField) -> String {
        switch field {
        case .date: String(localized: "The day the money moved.")
        case .wallet: String(localized: "Where the money sits: an account, a card, cash.")
        case .flow: String(localized: "What the money is set aside for.")
        case .category: String(localized: "What kind of expense or income it is.")
        case .note: String(localized: "What the transaction was, in your own words.")
        case .amount: String(localized: "In the vault's currency, without a sign; a refund carries a minus.")
        case .person: String(localized: "Who the transaction is for.")
        }
    }

    /// What the cell takes, on a row of `kind`; `nil` for the empty line and
    /// the heading. A transfer has two ends in place of its flow or wallet,
    /// and neither a category nor a person of its own.
    static func cell(_ field: RowField, of kind: TransactionKind? = nil) -> String {
        if kind == .transferWallet || kind == .transferFlow, let text = transferCell(field, of: kind) { return text }
        return switch field {
        case .date:
            String(localized: "Type a day: 29 is in the month on screen, 29/8 in its year; also 29/8/2026, yesterday or -3d.")
        case .wallet:
            String(localized: "Type a wallet's name, or enough of it to tell it from the others.")
        case .flow:
            String(localized: "Pick from the list: typing part of a name narrows it, \u{21A9} takes the one highlighted.")
        case .category:
            String(localized: "Type a category or one of its aliases and pick it from the list; a new name creates the category.")
        case .note:
            String(localized: "Type any text.")
        case .amount:
            String(localized: "Type the amount, such as 12,50; put + before it for an income, - for an expense, r for a refund (r20).")
        case .person:
            String(localized: "Type a person's name, or enough of it to tell it from the others.")
        }
    }

    /// `nil` where a transfer's cell takes what any other row's does.
    private static func transferCell(_ field: RowField, of kind: TransactionKind?) -> String? {
        switch field {
        case .date, .note:
            nil
        case .amount:
            String(localized: "Type the amount, such as 12,50.")
        case .category:
            String(localized: "A transfer has no category.")
        case .person:
            String(localized: "A transfer belongs to whoever recorded it.")
        case .wallet, .flow:
            field == LedgerCursor.routeField(of: kind ?? .transferWallet)
                ? String(localized: "\u{21A9} or a double click changes where the money comes from and where it goes.")
                : String(localized: "This transfer only moves money between two flows or two wallets: it has nothing here.")
        }
    }
}
