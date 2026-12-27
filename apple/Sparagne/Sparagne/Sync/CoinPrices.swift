import Foundation
import SparagneCore

/// The public price service for coins: CoinGecko's keyless API. Only a coin's
/// id leaves the Mac, or the words typed to look one up; never a quantity or a
/// name of the vault's.
///
/// Written to its documentation (docs.coingecko.com, "Keyless Public API"):
/// a few calls a minute for each address, `429` beyond that.
nonisolated struct CoinPrices: Sendable {
    /// One coin a search found.
    struct Coin: Decodable, Equatable, Hashable, Sendable, Identifiable {
        let id: String
        let name: String
        let symbol: String
        /// Its place by market value; `nil` for one too small to have it.
        let market_cap_rank: Int?
    }

    let transport: any SyncTransport

    /// `nil` never happens for a constant address; without it nothing is
    /// asked and the prices stay as they are.
    static let live = CoinPrices(
        transport: URLSessionTransport(baseURL: URL(string: "https://api.coingecko.com/api/v3") ?? URL(filePath: "/"))
    )

    /// The price of one coin in euros, by id. A coin the service does not
    /// know, or has no price for, is left out.
    func prices(of ids: [String]) async throws -> [String: ExactDecimal] {
        guard !ids.isEmpty else { return [:] }
        struct Quote: Decodable { let eur: Decimal? }
        let answer: [String: Quote] = try await get(
            "/simple/price",
            [URLQueryItem(name: "ids", value: ids.joined(separator: ",")), URLQueryItem(name: "vs_currencies", value: "eur")]
        )
        return answer.compactMapValues { quote in
            quote.eur.flatMap { $0 > 0 ? ExactNumber.text($0) : nil }
        }
    }

    /// The coins called `words`, or with that symbol, in the service's order:
    /// the largest first. Symbols are not unique, so the user picks.
    func search(_ words: String) async throws -> [Coin] {
        struct Found: Decodable { let coins: [Coin] }
        let found: Found = try await get("/search", [URLQueryItem(name: "query", value: words)])
        return Array(found.coins.prefix(8))
    }

    private func get<Answer: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> Answer {
        var components = URLComponents()
        components.path = path
        components.queryItems = query
        // `+` is a space to many servers, and URLComponents leaves it.
        let encoded = (components.string ?? path).replacingOccurrences(of: "+", with: "%2B")
        let response = try await transport.send(SyncRequest(path: encoded))
        guard response.status == 200 else {
            throw ServerError(status: response.status, code: "price_service", message: "status \(response.status)")
        }
        return try JSONDecoder().decode(Answer.self, from: response.body)
    }
}
