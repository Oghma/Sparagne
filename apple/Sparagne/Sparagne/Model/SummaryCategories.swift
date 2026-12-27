import Foundation
import SparagneCore

/// One line of the year's categories: a category's net expense and share, or the folded rest.
nonisolated struct CategoryShare: Identifiable, Hashable, Sendable {
    /// The category, `nil` on the "other" line.
    let categoryId: Uuid?
    /// The core's name; a system category is localized by the view, as the
    /// Mastro's panel does.
    let name: String
    let isSystem: Bool
    /// The line that folds the categories past `SummaryCategories.limit`.
    let isOther: Bool
    /// Net expense, minor units.
    let amount: Int64
    /// Rows behind the figure.
    let count: Int
    /// 0...1 of what the categories spent between them.
    let share: Double

    var id: String { categoryId ?? "other" }
}

/// The year's expenses by category, January to the month on screen.
nonisolated enum SummaryCategories {
    /// How many categories get a line of their own before "other".
    static let limit = 8

    /// The heaviest `limit` categories with a net expense, then, when
    /// `foldingRest`, one "other" line for the rest when there is any. The
    /// share is on the total the categories spent between them, not the net
    /// expense: a refund filed where nothing was spent (a reimbursement of
    /// last month's bill) lowers no category's figure, and the shares would
    /// add up to more than 100%.
    ///
    /// `totals` come from the core heaviest first, and keep that order: the
    /// core breaks the ties, so the list and the Mastro's panel agree on them.
    static func rows(
        _ totals: [CategoryTotals],
        limit: Int = SummaryCategories.limit,
        foldingRest: Bool = true
    ) -> [CategoryShare] {
        let spent = totals.reduce(Int64(0)) { $0 + max($1.netExpense, 0) }
        let spending = totals.filter { $0.netExpense > 0 }
        guard spent > 0, !spending.isEmpty else { return [] }
        let base = Double(spent)

        var lines = spending.prefix(limit).map { category in
            CategoryShare(
                categoryId: category.categoryId,
                name: category.name,
                isSystem: category.isSystem,
                isOther: false,
                amount: category.netExpense,
                count: Int(category.count),
                share: Double(category.netExpense) / base
            )
        }
        let rest = spending.dropFirst(limit)
        if foldingRest, !rest.isEmpty {
            let amount = rest.reduce(Int64(0)) { $0 + $1.netExpense }
            lines.append(
                CategoryShare(
                    categoryId: nil,
                    // The view names it, in the window's language.
                    name: "",
                    isSystem: false,
                    isOther: true,
                    amount: amount,
                    count: rest.reduce(0) { $0 + Int($1.count) },
                    share: Double(amount) / base
                )
            )
        }
        return lines
    }
}
