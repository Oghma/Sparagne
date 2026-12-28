import Foundation
import SparagneCore

/// A row of «Investimenti»: the whole position, or one person's part of it.
struct HoldingRow: Equatable, Sendable, Identifiable {
    let holding: HoldingView
    let value: Int64?
    let invested: Int64?
    /// The person's share in basis points; `nil` for the household.
    let share: UInt32?
    let isStale: Bool
    /// The installments of its savings plan that wait.
    var due = 0

    var id: Uuid { holding.id }

    /// `nil` until both what was paid and what it is worth are known.
    var gain: Int64? {
        guard let value, let invested else { return nil }
        return value - invested
    }

    /// Whether something buys it every month.
    var hasPlan: Bool { holding.plan != nil && !holding.archived }

    /// The ones counted first, then the archived; with `person`, the ones
    /// they own a share of. `parts` is the core's split for them: an archived
    /// one is not in it, and is split here by the same rule.
    static func rows(
        _ holdings: [HoldingView],
        person: String?,
        parts: [PersonHoldingPart],
        installments: [HoldingInstallments] = [],
        today: NaiveDate
    ) -> [HoldingRow] {
        let rows = holdings.compactMap { holding -> HoldingRow? in
            let due = installments.first { $0.holdingId == holding.id }?.due.count ?? 0
            let stale = !holding.archived && isStale(holding, today: today)
            guard let person else {
                return HoldingRow(
                    holding: holding, value: holding.value, invested: holding.invested, share: nil, isStale: stale, due: due
                )
            }
            guard let share = OwnersText.share(of: person, in: holding.owners) else { return nil }
            let part: (Int64?) -> Int64? = { amount in
                amount.flatMap { OwnersText.part(of: $0, owners: holding.owners, person: person) }
            }
            let counted = parts.first { $0.holdingId == holding.id }
            return HoldingRow(
                holding: holding,
                // Without a price there is no part to show, only a zero.
                value: holding.value == nil ? nil : counted?.valuePart ?? part(holding.value),
                invested: counted?.investedPart ?? part(holding.invested),
                share: share,
                isStale: stale,
                due: due
            )
        }
        return rows.filter { !$0.holding.archived } + rows.filter(\.holding.archived)
    }

    /// Days after which a price is marked old: a coin's comes by itself every
    /// day, a listing's on the days its market is open (four closed in a row
    /// at Easter, and one more when the price did not move), the others when
    /// somebody brings them.
    static func isStale(_ holding: HoldingView, today: NaiveDate) -> Bool {
        guard let date = holding.price?.date else { return false }
        let limit = switch holding.details.priceKey?.service {
        case .coinGecko: 2
        case .yahoo: 6
        case nil: 30
        }
        guard let last = NaiveDay.adding(limit, to: date) else { return false }
        return last < today
    }

    // MARK: - Words

    static func kind(_ kind: HoldingKind) -> String {
        switch kind {
        case .etf: String(localized: "ETF")
        case .crypto: String(localized: "Crypto")
        case .security: String(localized: "holding.kind.other", defaultValue: "Other")
        }
    }

    /// The services with a price to give for one of them.
    static func services(_ holdings: [HoldingView]) -> Set<PriceService> {
        Set(holdings.compactMap { $0.archived ? nil : $0.details.priceKey?.service })
    }

    /// Whether to offer a price that comes by itself: an ISIN is there to look
    /// it up by, and no listing was chosen yet.
    var lacksListing: Bool {
        let details = holding.details
        return !holding.archived && details.holdingKind != .crypto && details.isin != nil && details.priceKey == nil
    }

    /// The name with the codes the row has no column for, then the owners.
    static func identity(_ holding: HoldingView) -> String {
        [holding.details.name, holding.details.symbol, holding.details.isin, OwnersText.list(holding.owners)]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }

    /// Under the date: where the price comes from, and that it is old.
    var priceNote: String? {
        guard let price = holding.price else { return nil }
        let source = Self.source(price.source, kind: holding.details.holdingKind)
        guard isStale else { return source }
        return holding.details.coinId == nil
            ? String(localized: "\(source). It is over a month old: type the new one.")
            : String(localized: "\(source). It has not come for a few days.")
    }

    /// The row for VoiceOver, after its name.
    var spoken: String {
        var parts = [Self.kind(holding.details.holdingKind)]
        if holding.archived { parts.append(String(localized: "home.archived", defaultValue: "archived")) }
        parts.append("\(String(localized: "Quantity")) \(ExactNumber.shown(holding.quantity))")
        if let price = holding.price {
            parts.append(AccessibilityText.figure(String(localized: "Price"), amount: "\u{20AC}\(ExactNumber.shownPrice(price.price))"))
        }
        if let value { parts.append(AccessibilityText.figure(String(localized: "Value"), amount: LedgerMoney.amount(value))) }
        if let gain {
            parts.append(AccessibilityText.figure(String(localized: "Gain or loss"), amount: LedgerMoney.amount(gain)))
        }
        if let price = holding.price { parts.append(RecurringDayText.full(price.date)) }
        if let priceNote { parts.append(priceNote) }
        if hasPlan { parts.append(String(localized: "savings plan")) }
        if due > 0 { parts.append(SummaryText.todo(.dueInstallments(count: due))) }
        if lacksListing { parts.append(WealthHint.linkPrice) }
        return parts.joined(separator: ", ")
    }

    /// `"+1.234,00 (+12,3%)"`, or a dash while a side of it is unknown.
    static func gain(_ gain: Int64?, of invested: Int64?) -> String {
        guard let gain, let invested else { return TransactionRow.placeholder }
        let sign = gain > 0 ? "+" : ""
        let amount = sign + LedgerMoney.bare(gain)
        return LedgerMoney.percent(gain, of: invested).map { "\(amount) (\(sign)\($0))" } ?? amount
    }

    /// Where the price comes from, for the date's tooltip.
    static func source(_ source: HoldingSource, kind: HoldingKind) -> String {
        switch source {
        case .manual: String(localized: "Typed by hand")
        case .priceService: String(localized: "From \(PriceService(kind).name)")
        }
    }

    /// The card's caption: `"invested 10.000,00 · +1.234,00 (+12,3%)"`; without
    /// anything paid known, what is missing.
    static func summary(_ totals: WealthTotals) -> String {
        guard totals.invested > 0 else { return String(localized: "what you paid is not known") }
        return String(localized: "invested \(LedgerMoney.bare(totals.invested))")
            + " \u{00B7} " + gain(totals.investmentGain, of: totals.invested)
    }
}
