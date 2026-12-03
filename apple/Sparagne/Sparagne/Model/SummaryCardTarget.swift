import Foundation
import SparagneCore

/// Where a click on a RIEPILOGO card goes. The mapping is pure so it can be
/// checked without a window; `open(in:)` is the one place that touches the
/// store.
///
/// Only three kinds of card are clickable: a flow's, the month's income and
/// expenses, and the fixed costs. The year's cards and the savings, rate and
/// autonomy ones have no list of rows behind them, so they have no target.
enum SummaryCardTarget: Equatable {
    case ledger(month: MonthKey, direction: LedgerDirection, flow: Uuid?, clearPerson: Bool)
    case recurring

    /// A flow card: the month on screen, expenses, or income when the month
    /// has income and no expense. The card is a household figure, so PERSONA
    /// is cleared and the Mastro shows what the card counts.
    static func flow(_ card: FlowCard, month: MonthKey) -> SummaryCardTarget {
        let incomeOnly = card.monthIncome != 0 && card.monthExpense == 0
        return .ledger(month: month, direction: incomeOnly ? .income : .expenses, flow: card.id, clearPerson: true)
    }

    /// "Income · month": the KPI cards follow PERSONA, as the Mastro does.
    static func income(month: MonthKey) -> SummaryCardTarget {
        .ledger(month: month, direction: .income, flow: nil, clearPerson: false)
    }

    /// "Expenses · month".
    static func expenses(month: MonthKey) -> SummaryCardTarget {
        .ledger(month: month, direction: .expenses, flow: nil, clearPerson: false)
    }

    /// "Fixed costs": its rows are templates, which the Ricorrenze tab lists.
    static let fixedCosts = SummaryCardTarget.recurring

    @MainActor
    func open(in store: AppStore) {
        switch self {
        case let .ledger(month, direction, flow, clearPerson):
            store.openLedger(month: month, direction: direction, flow: flow, clearPerson: clearPerson)
        case .recurring:
            store.tab = .recurring
        }
    }
}
