import Foundation
import SparagneCore

/// An investment's purchases, sales and savings plan in words.
enum HoldingText {
    static func kind(_ kind: OperationKind) -> String {
        switch kind {
        case .buy: String(localized: "Purchase")
        case .sell: String(localized: "Sale")
        }
    }

    /// Under an operation's day: `"Acquisto · 1,05 a €94,29 · commissione 0,99"`.
    static func detail(_ view: HoldingOperationView) -> String {
        let operation = view.operation
        var parts = [
            view.planDate == nil ? kind(operation.operationKind) : String(localized: "Installment"),
            String(localized: "\(ExactNumber.shown(operation.quantity)) at \(price(view.unitPrice))"),
        ]
        if operation.fee > 0 { parts.append(String(localized: "fee \(LedgerMoney.bare(operation.fee))")) }
        if let realised = view.realised {
            parts.append(String(localized: "result \(HoldingRow.gain(realised, of: view.amount - operation.fee - realised))"))
        }
        if let note = operation.note { parts.append(note) }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// `"€94,29"`: a price worked out from a total has up to twelve decimals,
    /// and four say enough of it.
    static func price(_ price: ExactDecimal) -> String {
        "\u{20AC}" + ExactNumber.shownPrice(ExactNumber.quoted(ExactNumber.value(price)) ?? price)
    }

    /// What was held before the first operation: `"10 · pagati 900,00"`.
    static func opening(_ details: HoldingDetails) -> String {
        let quantity = ExactNumber.shown(details.quantity)
        guard let invested = details.invested else { return quantity }
        return String(localized: "\(quantity) \u{00B7} paid \(LedgerMoney.bare(invested))")
    }

    /// Under the name in the inspector: `"12,5 · investiti 1.005,00"`.
    static func position(_ holding: HoldingView) -> String {
        let quantity = String(localized: "\(ExactNumber.shown(holding.quantity)) held")
        guard let invested = holding.invested else { return quantity }
        return quantity + " \u{00B7} " + String(localized: "invested \(LedgerMoney.bare(invested))")
    }

    /// Under what the plan buys: when next, or why no more.
    static func planState(_ installments: HoldingInstallments) -> String {
        let plan = installments.plan
        if let paused = plan.pausedFrom { return String(localized: "Paused since \(RecurringDayText.full(paused))") }
        if let next = installments.next { return String(localized: "Next on \(RecurringDayText.weekdayWithYear(next))") }
        return String(localized: "Over: no installment is left")
    }

    /// The day of an installment as the review and the inspector write it.
    static func day(_ date: NaiveDate, today: NaiveDate) -> String {
        date.prefix(4) == today.prefix(4) ? RecurringDayText.weekday(date) : RecurringDayText.weekdayWithYear(date)
    }

    /// Under the start of a plan, when saving it would make some wait at once.
    static func backlog(_ count: Int) -> String {
        String(localized: "\(count) past installments will wait to be confirmed or skipped")
    }
}
