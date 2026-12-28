import Foundation
import SparagneCore

/// Whether purchases and sales can have gone as written.
enum HoldingBalance {
    /// The first day more would have been sold than was held, after `opening`
    /// and `operations` in the core's order: by date, a day's purchases before
    /// its sales. `nil` when every sale was of something held.
    static func shortDay(opening: ExactDecimal, _ operations: [HoldingOperation]) -> NaiveDate? {
        var held = ExactNumber.value(opening)
        let ordered = operations.sorted {
            ($0.date, $0.operationKind == .sell ? 1 : 0) < ($1.date, $1.operationKind == .sell ? 1 : 0)
        }
        for operation in ordered {
            let quantity = ExactNumber.value(operation.quantity)
            held += operation.operationKind == .buy ? quantity : -quantity
            if held < 0 { return operation.date }
        }
        return nil
    }
}

/// Why a purchase or a sale cannot be saved.
enum HoldingOperationDraftError: DraftError, Equatable, Sendable {
    enum Field: Equatable, Sendable { case date, quantity, money, fee }

    case future
    case quantity
    case amount
    case price
    case fee
    /// More sold than was held on that day.
    case short(NaiveDate)

    var faultyField: Field? {
        switch self {
        case .future: .date
        case .quantity, .short: .quantity
        case .amount, .price: .money
        case .fee: .fee
        }
    }

    var message: String {
        switch self {
        case .future: String(localized: "Write it once it has been made: the day cannot be after today")
        case .quantity: String(localized: "Type how many, like 12 or 0,0345")
        case .amount: String(localized: "Type the total, like 250,00")
        case .price: String(localized: "Type the price of one, like 98,42")
        case .fee: String(localized: "The fee must be an amount, like 0,99")
        case .short(let day):
            String(localized: "On \(RecurringDayText.full(day)) more would have been sold than there was")
        }
    }
}

/// «Acquisto o vendita» as typed: how many, and the total or the price of one,
/// whichever the user knows. The other follows.
struct HoldingOperationDraft: Equatable, Sendable {
    /// What of the money is typed.
    enum Basis: Hashable, Sendable, CaseIterable { case total, unit }

    var kind: OperationKind = .buy
    var date: Date
    var quantity = ""
    /// The other figure takes the place of the one typed, when it can be
    /// worked out.
    var basis: Basis = .total {
        didSet {
            guard basis != oldValue else { return }
            let old = figures(on: oldValue)
            switch basis {
            case .total: money = old.amount.map(LedgerMoney.editableWithComma) ?? ""
            case .unit: money = old.price.map { ExactNumber.editable($0) } ?? ""
            }
        }
    }
    /// The total or the price of one, by `basis`.
    var money = ""
    var fee = ""
    var note = ""
    /// The broker's name for it, kept as it is.
    private var externalRef: String?

    init(date: Date = Date()) {
        self.date = date
    }

    init(_ operation: HoldingOperation) {
        kind = operation.operationKind
        date = CoreDate.localDay(operation.date) ?? Date()
        quantity = ExactNumber.editable(operation.quantity)
        switch operation.money {
        case .total(let amount):
            basis = .total
            money = LedgerMoney.editableWithComma(amount)
        case .unit(let price):
            basis = .unit
            money = ExactNumber.editable(price)
        }
        fee = operation.fee == 0 ? "" : LedgerMoney.editableWithComma(operation.fee)
        note = operation.note ?? ""
        externalRef = operation.externalRef
    }

    /// The total and the price of one, one typed and the other worked out as
    /// the core does; `nil` while something is missing.
    var figures: (amount: Int64?, price: ExactDecimal?) { figures(on: basis) }

    private func figures(on basis: Basis) -> (amount: Int64?, price: ExactDecimal?) {
        let quantity = ExactNumber.parse(quantity)
        switch basis {
        case .total:
            let amount = MoneyInput.amount(money, currency: .eur)
            return (amount, amount.flatMap { amount in quantity.flatMap { ExactNumber.each(amount, of: $0) } })
        case .unit:
            let price = ExactNumber.parse(money, isPrice: true)
            return (price.flatMap { price in quantity.flatMap { ExactNumber.cents($0, at: price) } }, price)
        }
    }

    /// What it takes out of the pocket, the fee included, or brings in, the
    /// fee off.
    var settled: Int64? {
        guard let amount = figures.amount else { return nil }
        let fee = fee.isBlank ? 0 : MoneyInput.amount(fee, currency: .eur) ?? 0
        return kind == .buy ? amount + fee : amount - fee
    }

    /// The operation, or the first field in error in the sheet's order. It is
    /// held against the others of `holding`, without the one it takes the
    /// place of.
    func operation(
        of holding: HoldingView,
        replacing old: HoldingOperationView? = nil,
        today: NaiveDate = CoreDate.day(Date())
    ) -> Result<HoldingOperation, HoldingOperationDraftError> {
        Result { () throws(HoldingOperationDraftError) in
            let day = CoreDate.day(date)
            guard day <= max(today, old?.operation.date ?? today) else { throw .future }
            guard let quantity = ExactNumber.parse(quantity), ExactNumber.value(quantity) > 0 else { throw .quantity }
            let money: OperationMoney
            switch basis {
            case .total:
                guard let amount = MoneyInput.amount(self.money, currency: .eur), amount >= 0 else { throw .amount }
                money = .total(amount: amount)
            case .unit:
                guard let price = ExactNumber.parse(self.money, isPrice: true) else { throw .price }
                money = .unit(price: price)
            }
            let fee = self.fee.isBlank ? 0 : MoneyInput.amount(self.fee, currency: .eur)
            guard let fee, fee >= 0 else { throw .fee }
            let operation = HoldingOperation(
                operationKind: kind,
                date: day,
                quantity: quantity,
                money: money,
                fee: fee,
                note: note.isBlank ? nil : note.trimmed,
                externalRef: externalRef
            )
            let others = holding.operations.filter { $0.id != old?.id }.map(\.operation)
            if let short = HoldingBalance.shortDay(opening: holding.details.quantity, others + [operation]) {
                throw .short(short)
            }
            return operation
        }
    }
}

extension HoldingOperationDraft: TypedDraft {
    typealias Failure = HoldingOperationDraftError

    func typed(_ field: HoldingOperationDraftError.Field) -> String? {
        switch field {
        case .quantity: quantity
        case .money: money
        case .fee: fee
        case .date: nil
        }
    }

    func problem(
        of holding: HoldingView, replacing old: HoldingOperationView? = nil, today: NaiveDate = CoreDate.day(Date())
    ) -> DraftNote? {
        guard case .failure(let error) = operation(of: holding, replacing: old, today: today) else { return nil }
        return note(on: error)
    }
}

/// What was held before the first operation, as typed: a quantity and what was
/// paid for it, the one thing an investment had before its purchases were
/// written one by one.
struct HoldingOpeningDraft: Equatable, Sendable {
    var quantity: String
    var invested: String

    init(_ details: HoldingDetails) {
        quantity = ExactNumber.editable(details.quantity)
        invested = details.invested.map(LedgerMoney.editableWithComma) ?? ""
    }

    /// The change to `holding`, or the first field in error.
    func patch(of holding: HoldingView) -> Result<HoldingPatch, HoldingDraftError> {
        Result { () throws(HoldingDraftError) in
            let quantity = self.quantity.isBlank ? "0" : ExactNumber.parse(self.quantity)
            guard let quantity else { throw .quantity }
            let invested = MoneyInput.amount(self.invested, currency: .eur)
            guard self.invested.isBlank || (invested ?? -1) >= 0 else { throw .invested }
            if let day = HoldingBalance.shortDay(opening: quantity, holding.operations.map(\.operation)) { throw .short(day) }
            var patch = HoldingPatch()
            if quantity != holding.details.quantity { patch.quantity = quantity }
            let paid = self.invested.isBlank ? nil : invested
            if paid != holding.details.invested { patch.invested = .some(paid) }
            return patch
        }
    }
}
