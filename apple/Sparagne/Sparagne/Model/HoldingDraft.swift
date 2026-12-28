import Foundation
import SparagneCore

/// Why an investment cannot be saved.
enum HoldingDraftError: DraftError, Equatable, Sendable {
    enum Field: Equatable, Sendable { case name, isin, quantity, price, invested, owners }

    case name
    case isin
    case quantity
    case price
    case invested
    /// Fewer held at the start than were sold by that day.
    case short(NaiveDate)
    case owners(OwnersDraftError)

    var faultyField: Field? {
        switch self {
        case .name: .name
        case .isin: .isin
        case .quantity, .short: .quantity
        case .price: .price
        case .invested: .invested
        case .owners: .owners
        }
    }

    var message: String {
        switch self {
        case .name: String(localized: "Name the investment")
        case .isin: String(localized: "An ISIN is two letters and ten characters, like IE00B4L5Y983")
        case .quantity: String(localized: "Type how many you hold, like 12 or 0,0345")
        case .price: String(localized: "The price must be an amount, like 98,42")
        case .invested: String(localized: "What you invested must be an amount")
        case .short(let day): HoldingOperationDraftError.short(day).message
        case .owners(let error): error.message
        }
    }
}

/// «Nuovo investimento» and «Modifica investimento» as typed.
struct HoldingDraft: Equatable, Sendable {
    /// Another kind drops what only the first one had.
    var kind: HoldingKind = .etf {
        didSet {
            guard PriceService(kind) != PriceService(oldValue) else { return }
            if kind == .crypto { isin = "" }
            coinId = nil
        }
    }
    var name = ""
    /// In place of a whole one, another is another fund.
    var isin = "" {
        didSet {
            let old = oldValue.trimmed.uppercased()
            if Self.isIsin(old), isin.trimmed.uppercased() != old { coinId = nil }
        }
    }
    /// The ticker. Another one is another coin; of a fund it is only a label.
    var symbol = "" {
        didSet {
            if kind == .crypto, symbol.trimmed.uppercased() != oldValue.trimmed.uppercased() { coinId = nil }
        }
    }
    /// The coin or the listing picked from a search, by its id at the price
    /// service; without one the price is typed by hand.
    private(set) var coinId: String?
    /// How many there are. Left empty there is none yet: the purchases are
    /// written one by one.
    var quantity = ""
    /// Each one's price, in euros.
    var price = ""
    /// What was paid for all of them.
    var invested = ""
    var note = ""
    var owners: OwnersDraft
    /// What the details keep once there are purchases and sales: the
    /// quantity and the cost shown follow from those, and are not typed.
    private var opening: (quantity: ExactDecimal, invested: Int64?)? {
        openingQuantity.map { ($0, openingInvested) }
    }
    private var openingQuantity: ExactDecimal?
    private var openingInvested: Int64?
    var isDerived: Bool { openingQuantity != nil }

    init(owner: String = "") {
        owners = OwnersDraft(person: owner)
    }

    init(holding: HoldingView) {
        let details = holding.details
        owners = OwnersDraft(owners: holding.owners)
        kind = details.holdingKind
        name = details.name
        isin = details.isin ?? ""
        symbol = details.symbol ?? ""
        coinId = details.coinId
        quantity = ExactNumber.editable(holding.quantity)
        price = holding.price.map { ExactNumber.editable($0.price) } ?? ""
        invested = holding.invested.map(LedgerMoney.editableWithComma) ?? ""
        note = details.note ?? ""
        if !holding.operations.isEmpty {
            openingQuantity = details.quantity
            openingInvested = details.invested
        }
    }

    /// The coin or the listing the user picked among the ones a search found;
    /// one that is not in euros is not taken.
    mutating func pick(_ found: PriceCandidate) {
        guard found.isEuro else { return }
        if kind == .crypto {
            symbol = found.symbol
        } else if symbol.isBlank {
            symbol = found.symbol.split(separator: ".").first.map(String.init) ?? found.symbol
        }
        coinId = found.id
        if name.isBlank { name = found.name }
    }

    /// Back to a price typed by hand.
    mutating func unlinkPrice() {
        coinId = nil
    }

    /// Who gives the prices of this kind.
    var priceService: PriceService { PriceService(kind) }

    /// Whether an ISIN is there to look a listing up by, and none is chosen.
    var offersListing: Bool {
        kind != .crypto && coinId == nil && Self.isIsin(isin.trimmed.uppercased())
    }

    /// What the search looks for: the ISIN and the ticker, or without either
    /// the name.
    var searchWords: [String] {
        let codes = [kind == .crypto ? "" : isin.trimmed.uppercased(), symbol.trimmed].filter { !$0.isEmpty }
        return codes.isEmpty && !name.isBlank ? [name.trimmed] : codes
    }

    private static func isIsin(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Z]{2}[A-Z0-9]{9}[0-9]/) != nil
    }

    /// The details, the price typed and the owners, or the first in error in
    /// the sheet's order.
    func fields(
        currency: Currency = .eur
    ) -> Result<(details: HoldingDetails, price: ExactDecimal?, owners: [OwnerShare]), HoldingDraftError> {
        Result { () throws(HoldingDraftError) in
            guard !name.isBlank else { throw .name }
            let isin = isin.trimmed.uppercased()
            guard isin.isEmpty || Self.isIsin(isin) else { throw .isin }
            // Something paid for nothing is a quantity forgotten.
            let isNone = self.quantity.isBlank && self.invested.isBlank
            guard let quantity = isNone ? "0" : ExactNumber.parse(self.quantity) else { throw .quantity }
            let price = price.isBlank ? nil : ExactNumber.parse(price, isPrice: true)
            guard price != nil || self.price.isBlank else { throw .price }
            let invested = MoneyInput.amount(invested, currency: currency)
            guard self.invested.isBlank || (invested ?? -1) >= 0 else { throw .invested }
            let owners = try owners.shares().mapError(HoldingDraftError.owners).get()
            return (
                HoldingDetails(
                    holdingKind: kind,
                    name: name.trimmed,
                    isin: isin.isEmpty ? nil : isin,
                    symbol: symbol.isBlank ? nil : symbol.trimmed.uppercased(),
                    coinId: coinId,
                    quantity: opening?.quantity ?? quantity,
                    invested: opening.map { $0.invested } ?? (self.invested.isBlank ? nil : invested),
                    note: note.isBlank ? nil : note.trimmed
                ),
                price,
                owners
            )
        }
    }

    /// What `UpdateHolding` sends for `holding`: only the fields that differ.
    func patch(of holding: HoldingView, currency: Currency = .eur) -> Result<HoldingPatch, HoldingDraftError> {
        let old = holding.details
        return fields(currency: currency).map { new, _, owners in
            var patch = HoldingPatch()
            if new.holdingKind != old.holdingKind { patch.holdingKind = new.holdingKind }
            if new.name != old.name { patch.name = new.name }
            if new.isin != old.isin { patch.isin = new.isin ?? "" }
            if new.symbol != old.symbol { patch.symbol = new.symbol ?? "" }
            if new.coinId != old.coinId { patch.coinId = new.coinId ?? "" }
            if new.quantity != old.quantity { patch.quantity = new.quantity }
            if new.invested != old.invested { patch.invested = .some(new.invested) }
            if new.note != old.note { patch.note = new.note ?? "" }
            if owners != holding.owners { patch.owners = owners }
            return patch
        }
    }

    /// The price to record beside the change, dated `today`: none when it is
    /// still the one the investment has, or was left empty.
    func newPrice(of holding: HoldingView?, today: NaiveDate) -> HoldingPrice? {
        guard let typed = ExactNumber.parse(price, isPrice: true), typed != holding?.price?.price else { return nil }
        // A Mac in a time zone ahead may have dated the last one tomorrow.
        return HoldingPrice(date: max(today, holding?.price?.date ?? today), price: typed, source: .manual)
    }

    /// Under the price: who brings the next one.
    var priceNote: String {
        coinId == nil
            ? String(localized: "In euros, as of today. You bring it up to date by typing it again.")
            : String(localized: "In euros. \(priceService.name) brings it up to date; type one only to correct it.")
    }

    /// What they are worth at the price typed.
    var value: Int64? {
        guard let quantity = ExactNumber.parse(quantity), let price = ExactNumber.parse(price, isPrice: true) else { return nil }
        return ExactNumber.cents(quantity, at: price)
    }
}

extension HoldingDraft: TypedDraft {
    typealias Failure = HoldingDraftError

    func typed(_ field: HoldingDraftError.Field) -> String? {
        switch field {
        case .name: name
        case .isin: isin
        case .quantity: quantity
        case .price: price
        case .invested: invested
        case .owners: nil
        }
    }

    func problem(currency: Currency = .eur) -> DraftNote? {
        guard case .failure(let error) = fields(currency: currency) else { return nil }
        return note(on: error)
    }
}
