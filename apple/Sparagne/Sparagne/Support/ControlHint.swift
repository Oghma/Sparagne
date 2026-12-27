import Foundation
import SparagneCore

/// The explanations more than one view gives of the same thing, so a control
/// says the same wherever it is.
enum ControlHint {
    static var skipPeriod: String {
        String(localized: "Passes over this period: nothing is written, and the next one comes due as usual")
    }

    static var recordPeriod: String {
        String(localized: "Writes this period's transaction in the Ledger, dated the day it fell due")
    }

    static var periodToConfirm: String {
        String(localized: "A recurring entry that fell due: nothing is written until you record it")
    }

    static var refund: String {
        String(localized: "Money that comes back: it lowers the expenses instead of counting as income")
    }

    static var savings: String {
        String(localized: "Income less the expenses, refunds taken off them")
    }

    static var monthInProgress: String {
        String(localized: "The month is not over: its figures still change")
    }

    static var savingsRate: String {
        String(localized: "The savings as a share of the income")
    }

    static var balanceCap: String {
        String(localized: "The flow never holds more than its cap: spending from it makes room again")
    }

    static var incomeCap: String {
        String(localized: "All that ever comes into the flow stops at the cap: spending from it makes no room")
    }

    static var capReached: String {
        String(localized: "The flow has reached its cap")
    }

    static var room: String {
        String(localized: "What the flow can still take before its cap; a dash without a cap")
    }

    static var recurringEnabled: String {
        String(localized: "Off, nothing falls due; switched back on, the periods missed meanwhile wait to be confirmed")
    }

    /// What a recurring entry of `kind` records.
    static func recurring(_ kind: TransactionKind) -> String {
        switch kind {
        case .income: String(localized: "Money that comes in every period, such as a salary")
        case .expense: String(localized: "Money that goes out every period, such as a rent")
        case .refund: refund
        case .transferWallet, .transferFlow:
            String(localized: "Money moved between two wallets: neither income nor expense")
        }
    }

    static var recurringOwner: String {
        String(localized: "The person its transactions are recorded for")
    }

    static var recurringRestore: String {
        String(localized: "Back in use; the periods missed meanwhile wait to be confirmed, unless it was paused")
    }

    static var personShare: String {
        String(localized: "The share of the person chosen in the top bar: the figures are their part")
    }

    static var archive: String {
        String(localized: "Archive: no longer offered and out of the way, its history kept; it can be restored")
    }

    /// Wallets and flows: the core refuses one that still holds money.
    static var archiveEmpty: String {
        String(localized: "Archive: no longer offered, its history kept; only once its balance is zero")
    }

    static var restoreArchived: String {
        String(localized: "Restore: back in use as it was")
    }

    static var setupName: String {
        String(localized: "Click a name to change it: \u{21A9} saves, esc leaves it as it was")
    }

    static var newSetupLine: String {
        String(localized: "Type a name and \u{21A9} to add it")
    }
}
