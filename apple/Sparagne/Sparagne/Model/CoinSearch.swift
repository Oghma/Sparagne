import Foundation
import Observation
import SparagneCore

/// The coins the investment's sheet found for a symbol, for the user to say
/// which one it is.
@Observable
final class CoinSearch {
    private(set) var coins: [CoinPrices.Coin] = []
    private(set) var isSearching = false
    /// What came of the last search, under the coin's menu.
    private(set) var note: String?

    func search(_ words: String, on service: CoinPrices) async {
        guard !words.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            coins = try await service.search(words)
            note = coins.isEmpty
                ? String(localized: "CoinGecko knows no coin by that name. You can still type its price by hand.")
                : String(localized: "Choose the coin: more than one can have the same symbol.")
        } catch {
            CoreLog.failed("the search of a coin", error, in: .app)
            coins = []
            note = String(localized: "CoinGecko does not answer now. Try again in a minute, or type the price by hand.")
        }
    }

    /// `"Bitcoin · BTC"`.
    static func title(_ coin: CoinPrices.Coin) -> String {
        "\(coin.name) \u{00B7} \(coin.symbol.uppercased())"
    }

    /// The menu's value: the coin with `id`, by its id alone when no search
    /// was made since.
    func title(of id: String?) -> String {
        guard let id else { return String(localized: "Choose\u{2026}") }
        return coins.first { $0.id == id }.map(Self.title) ?? id
    }
}
