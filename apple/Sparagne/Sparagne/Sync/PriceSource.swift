import Foundation
import SparagneCore

/// Who gives the price of an investment by itself: which one follows from its
/// kind, and `coinId` is the investment's name there.
nonisolated enum PriceService: Hashable, Sendable, CaseIterable {
    /// The coins.
    case coinGecko
    /// The listings of funds and shares.
    case yahoo

    init(_ kind: HoldingKind) {
        self = kind == .crypto ? .coinGecko : .yahoo
    }

    var name: String {
        switch self {
        case .coinGecko: "CoinGecko"
        case .yahoo: "Yahoo Finance"
        }
    }

    /// The names of `services`, in one order: `"CoinGecko, Yahoo Finance"`.
    static func names(_ services: Set<PriceService>) -> String {
        allCases.filter(services.contains).map(\.name).joined(separator: ", ")
    }
}

/// One price to ask for: an id at its service.
nonisolated struct PriceKey: Hashable, Sendable {
    let service: PriceService
    let id: String
}

extension HoldingDetails {
    /// What to ask for its price; `nil` for one typed by hand alone.
    nonisolated var priceKey: PriceKey? {
        coinId.map { PriceKey(service: PriceService(holdingKind), id: $0) }
    }
}

/// A price in euros, and the day it was made on: not always today, since a
/// market is closed at the weekend.
nonisolated struct DatedPrice: Equatable, Sendable {
    let price: ExactDecimal
    let date: NaiveDate
}

/// What a source said of the ids it was asked. One it knows no price for in
/// euros is in neither.
nonisolated struct PriceAnswer: Sendable {
    var prices: [String: DatedPrice] = [:]
    /// The ids that got no answer: worth asking again.
    var failures: [String: any Error] = [:]
}

/// Something a search found, for the user to say which one is theirs.
nonisolated struct PriceCandidate: Equatable, Hashable, Sendable, Identifiable {
    /// What the investment keeps, to ask its price by.
    let id: String
    let name: String
    let symbol: String
    /// The market a listing is on; a coin has none.
    var exchange: String?
    /// `nil` when the source did not say.
    var currency: String? = "EUR"

    /// The vault counts in euros and nothing here converts. Exact: London's
    /// `GBp` is pence, no currency but its own.
    var isEuro: Bool { currency == "EUR" }

    /// `"Bitcoin · BTC"`, `"Vanguard FTSE All-World · Milan · EUR · VWCE.MI"`.
    var title: String {
        ([name] + market + [symbol]).joined(separator: " \u{00B7} ")
    }

    /// Once chosen, where there is less room: `"VWCE.MI · Milan · EUR"`.
    var chosenTitle: String {
        market.isEmpty ? title : ([symbol] + market).joined(separator: " \u{00B7} ")
    }

    private var market: [String] {
        exchange == nil && isEuro ? [] : [exchange, currency ?? "?"].compactMap { $0 }
    }

    /// The ones in euros first, Milan and Xetra on top; else as they came.
    static func sorted(_ candidates: [PriceCandidate]) -> [PriceCandidate] {
        candidates.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
    }

    private var rank: Int {
        guard isEuro else { return currency == nil ? 3 : 4 }
        return id.hasSuffix(".MI") ? 0 : id.hasSuffix(".DE") ? 1 : 2
    }
}

/// A public price service, asked by id. Only ids leave the Mac, and the words
/// typed to look one up; never a quantity.
nonisolated protocol PriceSource: Sendable {
    /// What goes by `words`, in the service's order.
    func search(_ words: String) async throws -> [PriceCandidate]
    /// The last price in euros of each of `ids`; a price without a day of its
    /// own is `today`'s. Throws when nothing was answered at all.
    func prices(of ids: [String], today: NaiveDate) async throws -> PriceAnswer
}

nonisolated extension SyncTransport {
    /// `GET path?query`, `path` already escaped, whatever the status.
    func get(_ path: String, _ query: [URLQueryItem]) async throws -> SyncResponse {
        var components = URLComponents()
        components.percentEncodedPath = path
        components.queryItems = query
        // `+` is a space to many servers, and URLComponents leaves it.
        let encoded = (components.string ?? path).replacingOccurrences(of: "+", with: "%2B")
        return try await send(SyncRequest(path: encoded))
    }
}

nonisolated extension ServerError {
    /// A price service that did not do as asked.
    static func priceService(status: Int, _ message: String? = nil) -> ServerError {
        ServerError(status: status, code: "price_service", message: message ?? "status \(status)")
    }
}
