import Foundation

/// The Patrimonio's banking words and rules, said in a sentence on hover: the
/// same in the tables, the inspector, the sheets and the schedule.
enum WealthHint {
    static var nominalRate: String {
        String(localized: "The nominal rate (TAN): the yearly interest on the debt, without fees")
    }

    static var apr: String {
        String(localized: "The yearly cost with the bank's fees in it (TAEG): the figure to compare offers by")
    }

    static var remainingDebt: String {
        String(localized: "The capital still to pay back as of today, without the interest to come")
    }

    static var equity: String {
        String(localized: "The deed price less the debt still on the home; it can go below zero")
    }

    static var deedPrice: String {
        String(localized: "The price on the deed: it does not follow the market")
    }

    static var installmentFee: String {
        String(localized: "Paid with every installment, on top of it")
    }

    static var upfrontFees: String {
        String(localized: "Paid once at the start: they count in the APR and in the total cost")
    }

    static var totalCost: String {
        String(localized: "What the loan costs beyond the money lent: interest, fees and penalties")
    }

    static var ownersToConfirm: String {
        String(localized: "Nobody has set the owners yet: until then it is whoever created the loan")
    }

    static var variable: String {
        String(localized: "Its rate has changed at least once: the events are in the panel on the right")
    }

    static var paidOff: String {
        String(localized: "Nothing is left to pay")
    }

    static var archived: String {
        String(localized: "Out of the totals, its history kept; it can be restored")
    }

    static var computedInstallment: String {
        String(localized: "Worked out from the amount, the rate and the duration")
    }

    static var contractInstallment: String {
        String(localized: "Typed as the contract has it; leave the rate empty and it is worked out from this")
    }

    static var letterInstallment: String {
        String(localized: "Typed as the bank's letter has it")
    }
}
