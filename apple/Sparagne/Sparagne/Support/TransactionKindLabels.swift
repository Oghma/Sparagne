import Foundation
import SparagneCore

/// A transaction's kind in words, one property per place that needs its own.
nonisolated extension TransactionKind {
    /// The kind as one entry, singular: "Uscita", not the list's "Uscite".
    var title: String {
        switch self {
        case .expense: String(localized: "Expense")
        case .income: String(localized: "Income entry")
        case .refund: String(localized: "Refund")
        case .transferWallet, .transferFlow: String(localized: "Transfer")
        }
    }

    /// The kind of a recurring template: Uscita / Entrata / Rimborso /
    /// Trasferimento. The income key is not "Income", whose Italian is the
    /// plural "Entrate" of the summary's columns.
    var recurringTitle: String {
        switch self {
        case .income: String(localized: "recurring.kind.income", defaultValue: "Income")
        case .expense, .refund, .transferWallet, .transferFlow: title
        }
    }

    /// The kind inside a sentence or a column of words: "uscita". VoiceOver
    /// says it after a template's amount, since the color that tells an
    /// income from an expense is not read.
    var lowercaseTitle: String {
        switch self {
        case .expense: String(localized: "expense")
        case .income: String(localized: "income")
        case .refund: String(localized: "refund")
        case .transferWallet, .transferFlow: String(localized: "transfer")
        }
    }

    /// "Cambia in entrata": the command palette's entry that turns a row into
    /// this kind, and the row's VoiceOver action of the same name. A transfer
    /// is never offered, so it has no words of its own.
    var changeTitle: String {
        switch self {
        case .income: String(localized: "Change to Income")
        case .expense: String(localized: "Change to Expense")
        case .refund: String(localized: "Change to Refund")
        case .transferWallet, .transferFlow: title
        }
    }

    /// The kind as the CSV exports write it, never translated.
    var csvName: String {
        switch self {
        case .income: "income"
        case .expense: "expense"
        case .refund: "refund"
        case .transferWallet: "transfer_wallet"
        case .transferFlow: "transfer_flow"
        }
    }
}
