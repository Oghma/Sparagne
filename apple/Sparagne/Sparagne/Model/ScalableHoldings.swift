import Foundation
import SparagneCore

/// Why a file, or what was pasted, holds no positions to read.
nonisolated enum ScalableFileError: Error, Equatable, Sendable {
    /// Not JSON, or JSON of something else.
    case notHoldings
    /// The command failed and wrote why instead of the positions.
    case refused(message: String)

    var message: String {
        switch self {
        case .notHoldings:
            String(localized: "This is not the output of sc broker holdings --json. Run the second command again and choose the file it writes.")
        case .refused(let message):
            String(localized: "Scalable did not give the positions: \(message). Log in again with the first command, then run the second.")
        }
    }
}

/// What `sc broker holdings --json` wrote: the positions of a Scalable
/// account, as the app keeps them.
///
/// Read after `sc` 1.5.1: one object with `ok`, and under `data.result` the
/// securities in `items` and the coins in `crypto_items`. A key this does not
/// know is ignored, and one missing, `null` or of another type is a value
/// Scalable did not have: never a zero.
nonisolated struct ScalableHoldings: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        var kind: HoldingKind
        var name: String
        var isin: String?
        var symbol: String?
        var quantity: ExactDecimal
        /// `nil` when Scalable gives no value: it never does for a coin of
        /// its own.
        var price: HoldingPrice?
        /// The average purchase price times the quantity; `nil` when the
        /// file has no price paid.
        var invested: Int64?

        var value: Int64? {
            price.flatMap { ExactNumber.cents(quantity, at: $0.price) }
        }
    }

    /// A row of the file left out, and why.
    struct Refused: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case currency(String)
            case noQuantity
            case noCode
        }

        let name: String
        /// The ISIN or the ticker: a position still held is not one sold.
        let code: String?
        let reason: Reason

        var message: String {
            switch reason {
            case .currency(let code):
                String(localized: "\(name): valued in \(code), and Sparagne counts only euros")
            case .noQuantity:
                String(localized: "\(name): Scalable gave no quantity this time")
            case .noCode:
                String(localized: "\(name): no ISIN or ticker to recognise it by")
            }
        }
    }

    private(set) var positions: [Position] = []
    private(set) var refused: [Refused] = []

    /// Reads `data`, a file or a pasted text. A price without a time of its
    /// own is dated `today`.
    init(_ data: Data, today: NaiveDate, timeZone: TimeZone = .current) throws(ScalableFileError) {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw .notHoldings }
        if file.ok == false {
            throw .refused(message: file.error?.message?.text ?? file.error?.code?.text ?? "?")
        }
        guard let result = file.data?.result, let items = result.items else { throw .notHoldings }

        // Scalable holds a coin through exchange-traded products. Should one
        // of them be listed among the securities too, it is the coin's value,
        // not a second position.
        let coins = result.crypto_items ?? []
        let backing = Set(coins.flatMap { $0.etp_positions ?? [] }.compactMap { $0.isin?.text })
        for item in items where !backing.contains(item.isin?.text ?? "") {
            add(item, today: today, timeZone: timeZone)
        }
        for coin in coins {
            let isins = Set((coin.etp_positions ?? []).compactMap { $0.isin?.text })
            let products = items.filter { isins.contains($0.isin?.text ?? "") }
            add(coin, products: products, today: today, timeZone: timeZone)
        }
    }

    private mutating func add(_ item: Item, today: NaiveDate, timeZone: TimeZone) {
        let isin = item.isin?.text?.uppercased()
        let name = item.name?.text ?? isin ?? "?"
        func refuse(_ reason: Refused.Reason) { refused.append(Refused(name: name, code: isin, reason: reason)) }

        guard let isin else { return refuse(.noCode) }
        guard let held = item.quantity?.value, let quantity = ExactNumber.text(held) else { return refuse(.noQuantity) }
        // A row at zero is a position closed, as one no longer listed.
        guard held > 0 else { return }
        let foreign = [item.valuation == nil ? nil : item.valuation_currency?.text, item.quote_currency?.text]
            .compactMap { $0 }
            .first
        let each = item.eachInEuros
        if each == nil, let foreign, foreign != "EUR" { return refuse(.currency(foreign)) }
        positions.append(Position(
            kind: item.security_type?.text == "ETF" ? .etf : .security,
            name: name,
            isin: isin,
            quantity: quantity,
            price: each.flatMap(ExactNumber.text).map {
                HoldingPrice(date: item.day(timeZone) ?? today, price: $0, source: .scalable)
            },
            invested: item.fifo_price?.value.flatMap { ExactNumber.cents($0 * held) }
        ))
    }

    private mutating func add(_ coin: Coin, products: [Item], today: NaiveDate, timeZone: TimeZone) {
        let symbol = coin.ticker?.text?.uppercased()
        let name = coin.name?.text ?? symbol ?? "?"
        func refuse(_ reason: Refused.Reason) { refused.append(Refused(name: name, code: symbol, reason: reason)) }

        guard let symbol else { return refuse(.noCode) }
        guard let held = coin.position?.filled?.value, let quantity = ExactNumber.text(held) else {
            return refuse(.noQuantity)
        }
        guard held > 0 else { return }
        // Only when every product has a value: part of them would be less
        // than the coin.
        let values = products.map(\.valuationInEuros)
        let costs = products.map(\.cost)
        let known = !products.isEmpty && !values.contains(nil)
        let each = known ? values.compactMap { $0 }.reduce(0, +) / held : nil
        positions.append(Position(
            kind: .crypto,
            name: name,
            symbol: symbol,
            quantity: quantity,
            price: each.flatMap(ExactNumber.text).map {
                HoldingPrice(date: products.compactMap { $0.day(timeZone) }.min() ?? today, price: $0, source: .scalable)
            },
            invested: products.isEmpty || costs.contains(nil)
                ? nil : ExactNumber.cents(costs.compactMap { $0 }.reduce(0, +))
        ))
    }
}

// MARK: - The JSON

// Named as the keys are, so no table maps one to the other.
nonisolated private struct File: Decodable {
    struct Failure: Decodable {
        let code: Lenient?
        let message: Lenient?
    }

    struct Body: Decodable {
        let result: Listing?
    }

    struct Listing: Decodable {
        let items: [Item]?
        let crypto_items: [Coin]?
    }

    let ok: Bool?
    let error: Failure?
    let data: Body?
}

nonisolated private struct Item: Decodable {
    let isin: Lenient?
    let name: Lenient?
    let security_type: Lenient?
    let quantity: Lenient?
    let fifo_price: Lenient?
    let valuation: Lenient?
    let valuation_currency: Lenient?
    let quote_mid_price: Lenient?
    let quote_currency: Lenient?
    let quote_timestamp_utc: Lenient?

    /// The value of the whole position, when Scalable gives it in euros.
    var valuationInEuros: Decimal? {
        valuation_currency?.text == "EUR" ? valuation?.value : nil
    }

    var cost: Decimal? {
        guard let price = fifo_price?.value, let quantity = quantity?.value else { return nil }
        return price * quantity
    }

    /// What one costs: the quote when the position's value agrees with it to
    /// the cent, or else the value divided by the quantity, which gives that
    /// very value back.
    var eachInEuros: Decimal? {
        let quote = quote_currency?.text == "EUR" ? quote_mid_price?.value : nil
        guard let total = valuationInEuros, let quantity = quantity?.value, quantity > 0 else { return quote }
        if let quote, ExactNumber.cents(quote * quantity) == ExactNumber.cents(total) { return quote }
        return total / quantity
    }

    func day(_ timeZone: TimeZone) -> NaiveDate? {
        guard let text = quote_timestamp_utc?.text else { return nil }
        // Without the fraction of a second, which the parser refuses.
        let whole = text.replacing(/\.\d+/, with: "")
        return CoreDate.date(whole).map { CoreDate.day($0, timeZone: timeZone) }
    }
}

nonisolated private struct Coin: Decodable {
    struct Position: Decodable {
        let filled: Lenient?
    }

    struct Product: Decodable {
        let isin: Lenient?
    }

    let ticker: Lenient?
    let name: Lenient?
    let position: Position?
    let etp_positions: [Product]?
}

/// A text or a number, whichever the file has: both CLI and app keep the
/// digits as they are written.
nonisolated private struct Lenient: Decodable {
    /// `nil` for a blank text and for anything that is neither.
    let text: String?
    let value: Decimal?

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let written = try? container.decode(String.self) {
            text = written.trimmed.isEmpty ? nil : written.trimmed
            let isNumber = written.trimmed.wholeMatch(of: /-?\d+(\.\d+)?([eE][+-]?\d+)?/) != nil
            value = isNumber ? Decimal(string: written.trimmed, locale: Locale(identifier: "en_US_POSIX")) : nil
        } else {
            text = nil
            value = try? container.decode(Decimal.self)
        }
    }
}
