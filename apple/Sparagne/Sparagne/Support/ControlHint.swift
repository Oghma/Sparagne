import Foundation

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
}
