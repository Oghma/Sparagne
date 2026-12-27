import Foundation
import SparagneCore

/// What the running templates cost and bring in a month, daily and weekly ones on average ("≈").
nonisolated enum RecurringMonthly {
    struct Totals: Equatable {
        /// Minor units a month, refunds netted off: a refund template is a
        /// negative expense.
        var expenses: Int64
        var income: Int64
    }

    private static let daysPerMonth = Decimal(36_525) / 100 / 12
    private static let weeksPerMonth = Decimal(521_775) / 10_000 / 12

    /// How many times a month the schedule comes round, on average.
    static func perMonth(_ schedule: Schedule) -> Decimal {
        // The core refuses an interval of zero; this only keeps the
        // division defined if one ever arrives.
        let interval = Decimal(max(schedule.interval, 1))
        switch schedule.frequency {
        case .daily: return daysPerMonth / interval
        case .weekly: return weeksPerMonth / interval
        case .monthly: return 1 / interval
        case .yearly: return 1 / (12 * interval)
        }
    }

    /// The templates that are enabled and not archived, each at its monthly
    /// equivalent, expenses (net of refunds) and income apart, transfers
    /// nowhere.
    static func totals(_ templates: [RecurringView]) -> Totals {
        var expenses = Decimal(0)
        var income = Decimal(0)
        for template in templates where template.enabled && !template.archived {
            let monthly = Decimal(template.amount) * perMonth(template.schedule)
            switch template.kind {
            case .expense: expenses += monthly
            case .refund: expenses -= monthly
            case .income: income += monthly
            // A transfer moves money between wallets: it is neither.
            case .transferWallet, .transferFlow: break
            }
        }
        return Totals(expenses: cents(expenses), income: cents(income))
    }

    /// Minor units, half away from zero.
    static func cents(_ value: Decimal) -> Int64 {
        var input = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &input, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
