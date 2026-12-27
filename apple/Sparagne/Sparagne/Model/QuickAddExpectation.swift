import Foundation
import SparagneCore

/// What the ⌘K line is waiting for: the amount, a symbol typed with nothing
/// after it yet, or the ends of a transfer.
///
/// Read off the core's own answer: a line it refuses for being unfinished
/// says here what comes next, any other refusal is an error.
enum QuickAddExpectation: Hashable, Sendable {
    case amount
    case field(QuickAddLine.Field, QuickAddLine.Kind)

    /// `nil` when nothing is missing, or when the line is wrong rather than
    /// unfinished. `needsWallet`: the vault has no wallet to fall back on.
    static func next(
        in line: QuickAddLine,
        reading: Result<QuickAdd, QuickAddError>,
        needsWallet: Bool = false
    ) -> Self? {
        switch reading {
        case .success:
            // The core leaves a symbol alone in the description: only one
            // just typed is unfinished, and only if its field is still free.
            if let field = line.unfinishedField, line.value(of: field) == nil { return .field(field, line.kind) }
            let isMissing = needsWallet && line.kind.fields.contains(.wallet) && line.value(of: .wallet) == nil
            return isMissing ? .field(.wallet, line.kind) : nil
        case .failure(.EmptyInput), .failure(.MissingAmount):
            return .amount
        // To the core a kind's word with no amount yet is a wrong amount.
        case .failure(.InvalidAmount) where line.wordLanguage != nil && line.amount == nil:
            return .amount
        case .failure(.MissingTransferTarget):
            return .field(line.value(of: .from) == nil ? .from : .to, line.kind)
        case .failure:
            return nil
        }
    }

    /// What to type next, or pick.
    var text: String {
        switch self {
        case .amount: String(localized: "amount: type a figure, such as 12.50")
        case .field(.category, _): String(localized: "category: type a name after #, or pick one above")
        case .field(.wallet, _): String(localized: "wallet: type its name after @, or pick one above")
        case .field(.flow, _): String(localized: "flow: type its name after >, or pick one above")
        case .field(.person, _): String(localized: "person: type a name after !, or pick one above")
        case .field(.date, _): String(localized: "day: type it as 5/9, or pick one above")
        case .field(.from, .transferFlow):
            String(localized: "the flow the money leaves: type its name after >, or pick one above")
        case .field(.to, .transferFlow):
            String(localized: "the flow it goes to: type its name after >, or pick one above")
        case .field(.from, _): String(localized: "the wallet the money leaves: type its name after @, or pick one above")
        case .field(.to, _): String(localized: "the wallet it goes to: type its name after @, or pick one above")
        }
    }
}
