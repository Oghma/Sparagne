import Foundation
import SparagneCore

/// Small pure pieces of text the RIEPILOGO shares between its parts.
enum SummaryText {
    /// `"ottobre"`, `"October"`: the locale's own casing. The ledger's
    /// `LedgerDate.fullMonth` shouts for the grid's headings; running text
    /// ("fino a ottobre", "a settembre") reads wrong shouted.
    static func monthName(_ month: Int, locale: Locale = .autoupdatingCurrent) -> String {
        LedgerDate.monthName(month, style: .standalone, locale: locale)
    }

    /// The same with a capital, for a title: `"Agosto 2026"`.
    static func monthTitle(_ month: Int, year: Int, locale: Locale = .autoupdatingCurrent) -> String {
        "\(capitalized(monthName(month, locale: locale))) \(year)"
    }

    /// Only the first letter, unlike `capitalized`, which would also lower
    /// the rest of a name.
    static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// `"+9.140,06"`: a growth always carries its sign; `bare` already
    /// prints the minus.
    static func signed(_ text: String, positive: Bool) -> String {
        positive ? "+\(text)" : text
    }

    /// `"▼ 180,14 vs settembre"`: how savings moved since `month`, the arrow
    /// saying which way and the figure how much; `=` when they did not move.
    static func savingsChange(_ change: Int64, since month: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let arrow = change > 0 ? "\u{25B2}" : change < 0 ? "\u{25BC}" : "="
        return String(localized: "\(arrow) \(LedgerMoney.bare(abs(change))) vs \(monthName(month, locale: locale))")
    }

    // MARK: - Shares

    /// `"38%"`: a fraction of one written as the cards write a share, the
    /// ledger's comma and no decimals unless asked (`LedgerMoney.percent`,
    /// which takes two amounts where the model hands a ratio).
    static func percent(_ fraction: Double, decimals: Int = 0) -> String {
        decimal(fraction * 100, decimals: decimals) + "%"
    }

    /// `"18,9"`: the months of autonomy, one decimal and the ledger's comma.
    static func months(_ value: Double) -> String {
        decimal(value, decimals: 1)
    }

    private static func decimal(_ value: Double, decimals: Int) -> String {
        LedgerMoney.number(NSNumber(value: value), decimals: decimals)
    }

    // MARK: - Help

    /// The rate card's second line, on hover: why twelve months.
    static var trailingRateHelp: String {
        String(localized: "The line under it reads the month on screen and the eleven before, so a yearly expense counts once")
    }

    /// The year captions' hover: the months the average is read from, and
    /// the ones it is spread over. The finished months are the first
    /// `finishedMonths` of the year, so the live one follows them.
    static func projectionHelp(finishedMonths: Int, liveMonth: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let from = monthName(1, locale: locale)
        let to = monthName(finishedMonths, locale: locale)
        let live = monthName(liveMonth, locale: locale)
        return String(localized: "Average of the finished months (\(from)\u{2013}\(to)) for the months to come, \(live) included")
    }

    /// What the autonomy card divides, on hover.
    static var autonomyHelp: String {
        String(localized: "Total over the average month of expenses of the last twelve finished months: how long the money lasts with nothing coming in")
    }

    // MARK: - Categories

    /// The core names its two system categories in English; the RIEPILOGO
    /// and the Mastro's panel say them in the user's language, as the grid
    /// does (`TransactionRow`). The line that folds the lighter categories
    /// is "Other".
    nonisolated static func categoryName(_ name: String, isSystem: Bool, isOther: Bool = false) -> String {
        if isOther { return String(localized: "Other") }
        return TransactionRow.categoryLabel(name, isSystem: isSystem)
    }

    /// The "Spese fisse" card's tooltip: where it leads and what it counts.
    /// A refund template takes off what it gives back, a transfer between
    /// wallets is not counted, and a mortgage paid by two people is one
    /// installment, each person's part under PERSONA.
    static func fixedCostsHelp(person: String?) -> String {
        person == nil
            ? String(localized: "Show in Recurring. Net of refunds, transfers left out, a shared loan counted once")
            : String(localized: "Show in Recurring. Only this person's templates, net of refunds, transfers left out")
    }

    // MARK: - Things to do

    /// A chip of the strip under the heading: `"2 ricorrenze da decidere"`,
    /// `"Riparto in attesa · dom 27 set · 2 precedenti"`, `"14 movimenti senza
    /// categoria"`. The period is written as the Riparto's due card writes
    /// it (`RecurringDayText.weekday`).
    ///
    /// `bundle` is the catalog to read the plural keys from, as `CountText`
    /// takes it.
    static func todo(
        _ kind: SummaryTodoItem.Kind, bundle: Bundle = .main, locale: Locale = .autoupdatingCurrent
    ) -> String {
        switch kind {
        case .dueRecurring(let count):
            return String(localized: "\(count) recurring to confirm", bundle: bundle, locale: locale)
        case .pendingAllocation(let period, let missed):
            let day = RecurringDayText.weekday(period, locale: locale)
            let due = String(localized: "Allocation due \u{00B7} \(day)", bundle: bundle, locale: locale)
            guard missed > 0 else { return due }
            return "\(due) \u{00B7} \(String(localized: "\(missed) earlier", bundle: bundle, locale: locale))"
        case .dueInstallments(let count):
            return String(localized: "\(count) savings plan installments to confirm", bundle: bundle, locale: locale)
        case .uncategorized(let count):
            return String(localized: "\(count) rows without a category", bundle: bundle, locale: locale)
        }
    }
}
