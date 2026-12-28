import Foundation
import Observation
import SparagneCore

/// The installments of a savings plan that wait, on their way to be recorded:
/// each with the quantity its amount bought at the price of its day, for the
/// user to put right by what the broker did.
@Observable
final class InstallmentReview {
    struct Line: Equatable, Identifiable {
        /// The plan's day, and the installment's.
        let date: NaiveDate
        var isPicked = true
        var amount: String { didSet { estimate() } }
        var quantity = ""
        /// The price the quantity was worked out at, of the first day with one
        /// from `date` on; `nil` when none is known.
        private(set) var price: DatedPrice?
        private let decimals: Int
        /// The quantity as last worked out: one typed since stays.
        private var estimated = ""

        var id: NaiveDate { date }
        /// The market was closed on the day: the price is a later one's.
        var isLater: Bool { price.map { $0.date > date } ?? false }

        init(date: NaiveDate, amount: Int64, kind: HoldingKind) {
            self.date = date
            self.amount = LedgerMoney.editableWithComma(amount)
            decimals = kind == .crypto ? 8 : 6
        }

        mutating func take(_ price: DatedPrice?) {
            self.price = price
            estimate()
        }

        private mutating func estimate() {
            guard quantity == estimated else { return }
            let bought = price.flatMap { price in
                MoneyInput.amount(amount, currency: .eur).flatMap {
                    ExactNumber.bought(with: $0, at: price.price, decimals: decimals)
                }
            }
            estimated = bought.map { ExactNumber.editable($0) } ?? ""
            quantity = estimated
        }

        /// The purchase as it reads now.
        func operation() -> Result<HoldingOperation, HoldingOperationDraftError> {
            Result { () throws(HoldingOperationDraftError) in
                guard let paid = MoneyInput.amount(amount, currency: .eur), paid > 0 else { throw .amount }
                guard let bought = ExactNumber.parse(quantity), ExactNumber.value(bought) > 0 else { throw .quantity }
                return HoldingOperation(operationKind: .buy, date: date, quantity: bought, money: .total(amount: paid))
            }
        }

        /// Beside the quantity: where it comes from.
        var priceNote: String? {
            guard let price else { return nil }
            let each = "\u{20AC}\(ExactNumber.shownPrice(price.price))"
            return isLater
                ? String(localized: "at \(each) of \(RecurringDayText.weekday(price.date)), the first day with a price")
                : String(localized: "at \(each), the price of that day")
        }
    }

    /// What became of the prices; `off` when nothing may leave this Mac until
    /// the user asks.
    enum Lookup: Equatable { case none, off, asking, answered, failed }

    let holding: HoldingView
    var lines: [Line]
    private(set) var lookup: Lookup = .none

    /// How many days after the plan's the market may take to open again:
    /// longer than any holiday, shorter than a month.
    private static let wait = 7

    init(_ holding: HoldingView, _ installments: HoldingInstallments) {
        self.holding = holding
        lines = installments.due.map {
            Line(date: $0, amount: installments.plan.amount, kind: holding.details.holdingKind)
        }
    }

    /// Asks once what a unit was worth on the days of the plan, where the
    /// investment has a coin or a listing: by its id and the dates alone. With
    /// «Prezzi automatici» off (`isAutomatic`) nothing is sent, unless
    /// `isAsked`: the click is the consent, for this review alone.
    func look(
        on sources: [PriceService: any PriceSource],
        isAutomatic: Bool,
        isAsked: Bool = false,
        today: NaiveDate = CoreDate.day(Date())
    ) async {
        guard lookup == .none || lookup == .off, let key = holding.details.priceKey, let source = sources[key.service],
              let first = lines.first?.date, let last = lines.last?.date
        else { return }
        guard isAutomatic || isAsked else {
            lookup = .off
            return
        }
        lookup = .asking
        let through = min(NaiveDay.adding(Self.wait, to: last) ?? last, today)
        do {
            let closes = try await source.closes(of: key.id, from: first, through: through, today: today)
            for index in lines.indices { lines[index].take(Self.price(on: lines[index].date, in: closes)) }
            lookup = .answered
        } catch {
            CoreLog.failed("the past prices of \(key.service.name)", error, in: .app)
            lookup = .failed
        }
    }

    /// The first of `closes`, oldest first, from `day` on, if it came soon
    /// enough to be the price a broker bought at.
    static func price(on day: NaiveDate, in closes: [DatedPrice]) -> DatedPrice? {
        guard let last = NaiveDay.adding(wait, to: day) else { return nil }
        return closes.first { $0.date >= day && $0.date <= last }
    }

    // MARK: - What is picked

    var picked: [Line] { lines.filter(\.isPicked) }

    /// The purchases picked with their installments, or what keeps the first
    /// from being recorded.
    func operations() -> Result<[(date: NaiveDate, operation: HoldingOperation)], HoldingOperationDraftError> {
        Result { () throws(HoldingOperationDraftError) in
            var operations: [(date: NaiveDate, operation: HoldingOperation)] = []
            for line in picked { operations.append((line.date, try line.operation().get())) }
            return operations
        }
    }

    /// The footer's line.
    var problem: DraftNote? {
        guard !picked.isEmpty else { return DraftNote(String(localized: "Pick the installments the broker made")) }
        for line in picked {
            guard case .failure(let error) = line.operation() else { continue }
            let isBlank = error == .quantity ? line.quantity.isBlank : line.amount.isBlank
            return DraftNote(error, isGuidance: isBlank)
        }
        return nil
    }

    /// What «Chiedi il prezzo» sends and to whom; `nil` when there is nothing
    /// to ask for that did not go by itself.
    var askHint: String? {
        guard lookup == .off, let service = holding.details.priceKey?.service else { return nil }
        return switch service {
        case .coinGecko:
            String(localized: "Sends the coin's id and the days above to CoinGecko (api.coingecko.com), this once: never how many or how much")
        case .yahoo:
            String(localized: "Sends the listing's symbol and the days above to Yahoo Finance (query1.finance.yahoo.com), this once: never how many or how much")
        }
    }

    /// Under the list: how far the quantities can be trusted.
    var note: String {
        guard let service = holding.details.priceKey?.service else {
            return String(localized: "Its price is typed by hand, so the quantity is too: copy it from the broker.")
        }
        switch lookup {
        case .off:
            return String(localized: "Automatic prices are off in Settings, so nothing was asked: copy the quantity from the broker, or ask for the price this once.")
        case .none, .asking:
            return String(localized: "Asking \(service.name) for the prices of those days\u{2026}")
        case .failed:
            return String(localized: "\(service.name) does not answer now: copy the quantity from the broker, or open this again later.")
        case .answered:
            return lines.allSatisfy { $0.price == nil }
                ? String(localized: "\(service.name) has no price for those days yet: copy the quantity from the broker.")
                : String(localized: "The quantity is an estimate: the amount at the day's price. Correct it to what the broker made.")
        }
    }
}
