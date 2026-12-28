import Foundation
import SparagneCore

/// The coins' prices: CoinGecko's keyless API. Only a coin's id leaves the
/// Mac, or the words typed to look one up.
///
/// Written to its documentation (docs.coingecko.com, "Keyless Public API"):
/// a few calls a minute for each address, `429` beyond that.
nonisolated struct CoinPrices: PriceSource {
    let transport: any SyncTransport

    /// `nil` never happens for a constant address; without it nothing is
    /// asked and the prices stay as they are.
    static let live = CoinPrices(
        transport: URLSessionTransport(baseURL: URL(string: "https://api.coingecko.com/api/v3") ?? URL(filePath: "/"))
    )

    /// The coins' prices now, all in one call. A coin the service does not
    /// know, or has no price for, is left out.
    func prices(of ids: [String], today: NaiveDate) async throws -> PriceAnswer {
        guard !ids.isEmpty else { return PriceAnswer() }
        struct Quote: Decodable { let eur: Decimal? }
        let answer: [String: Quote] = try await get(
            "/simple/price",
            [URLQueryItem(name: "ids", value: ids.joined(separator: ",")), URLQueryItem(name: "vs_currencies", value: "eur")]
        )
        return PriceAnswer(prices: answer.compactMapValues { quote in
            quote.eur.flatMap { $0 > 0 ? ExactNumber.text($0) : nil }.map { DatedPrice(price: $0, date: today) }
        })
    }

    /// The coins called `words`, or with that symbol, in the service's order:
    /// the largest first. Symbols are not unique, so the user picks.
    func search(_ words: String) async throws -> [PriceCandidate] {
        struct Coin: Decodable {
            let id: String
            let name: String
            let symbol: String
        }
        struct Found: Decodable { let coins: [Coin] }
        let found: Found = try await get("/search", [URLQueryItem(name: "query", value: words)])
        return found.coins.prefix(8).map { PriceCandidate(id: $0.id, name: $0.name, symbol: $0.symbol.uppercased()) }
    }

    /// How far back the service goes without a key, in days; a call that asks
    /// for more is refused whole.
    private static let oldest = 364

    /// The coin's first price of each day, midnight UTC or just after: the
    /// service gives one an hour or one a day, by how long the range is.
    func closes(of id: String, from first: NaiveDate, through last: NaiveDate, today: NaiveDate) async throws -> [DatedPrice] {
        guard let oldest = CoreDate.seconds(today, adding: -Self.oldest), let from = CoreDate.seconds(first),
              let to = CoreDate.seconds(last, adding: 1), oldest < to
        else { return [] }
        struct Chart: Decodable { let prices: [[Decimal?]] }
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let chart: Chart = try await get(
            "/coins/\(id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id)/market_chart/range",
            [
                URLQueryItem(name: "vs_currency", value: "eur"),
                URLQueryItem(name: "from", value: "\(max(from, oldest))"),
                URLQueryItem(name: "to", value: "\(to)"),
            ]
        )
        var closes: [DatedPrice] = []
        for sample in chart.prices {
            guard sample.count >= 2, let time = sample[0], let price = sample[1].flatMap(ExactNumber.quoted) else { continue }
            let milliseconds = NSDecimalNumber(decimal: time).doubleValue
            let day = CoreDate.day(Date(timeIntervalSince1970: milliseconds / 1000), timeZone: CoreDate.utc)
            if closes.last?.date != day { closes.append(DatedPrice(price: price, date: day)) }
        }
        return closes.days(from: first, through: last)
    }

    private func get<Answer: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> Answer {
        let response = try await transport.get(path, query)
        guard response.status == 200 else { throw ServerError.priceService(status: response.status) }
        return try JSONDecoder().decode(Answer.self, from: response.body)
    }
}
