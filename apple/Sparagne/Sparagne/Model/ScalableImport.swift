import Foundation
import SparagneCore

/// What a Scalable file would change in the vault, row by row, for the user
/// to look at and tick before any of it is written.
///
/// A security is matched by its ISIN, a coin by its ticker, first among the
/// positions that came from Scalable. A security typed by hand is taken over;
/// a coin typed by hand is not, since it may be another wallet's.
nonisolated struct ScalableImport: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case new(ScalableHoldings.Position)
        /// What differs of one on the Mac: brought back first when it is
        /// archived.
        case update(HoldingView, patch: HoldingPatch, price: HoldingPrice?)
        /// From Scalable, and no longer in the file.
        case sold(HoldingView)
    }

    struct Row: Equatable, Sendable, Identifiable {
        let id: String
        let change: Change
        /// A coin typed by hand with the ticker of a new one: maybe the same.
        var twin: String?
        var isIncluded = true
    }

    var rows: [Row] = []
    /// Positions already as the file has them.
    private(set) var unchanged = 0
    let refused: [ScalableHoldings.Refused]

    init(_ file: ScalableHoldings, onto holdings: [HoldingView]) {
        refused = file.refused
        var matched: Set<Uuid> = []
        for position in file.positions {
            let key = position.isin ?? position.symbol ?? ""
            let same = holdings.filter { !matched.contains($0.id) && Self.isSame($0, position) }
            let found = same.first { $0.details.source == .scalable && !$0.archived }
                ?? same.first { $0.details.source == .scalable }
                ?? (position.kind == .crypto ? nil : same.first { !$0.archived })
            guard let found else {
                rows.append(Row(id: key, change: .new(position), twin: same.first { !$0.archived }?.details.name))
                continue
            }
            matched.insert(found.id)
            let patch = Self.patch(found.details, to: position)
            let price = position.price.flatMap { Self.isNews($0, over: found.price) ? $0 : nil }
            if patch == HoldingPatch(), price == nil, !found.archived {
                unchanged += 1
            } else {
                rows.append(Row(id: key, change: .update(found, patch: patch, price: price)))
            }
        }
        let refusedCodes = Set(refused.compactMap(\.code))
        for holding in holdings
        where holding.details.source == .scalable && !holding.archived && !matched.contains(holding.id) {
            // Listed, only not readable this time.
            if let code = holding.details.isin ?? holding.details.symbol, refusedCodes.contains(code) { continue }
            // An empty file is more likely the wrong account than everything
            // sold.
            rows.append(Row(id: holding.id, change: .sold(holding), isIncluded: !file.positions.isEmpty))
        }
    }

    var included: [Row] { rows.filter(\.isIncluded) }

    private static func isSame(_ holding: HoldingView, _ position: ScalableHoldings.Position) -> Bool {
        if position.kind == .crypto {
            return holding.details.holdingKind == .crypto && holding.details.symbol == position.symbol
        }
        return holding.details.isin == position.isin
    }

    /// The name and the kind stay as the user has them.
    private static func patch(_ held: HoldingDetails, to position: ScalableHoldings.Position) -> HoldingPatch {
        var patch = HoldingPatch()
        if held.quantity != position.quantity { patch.quantity = position.quantity }
        if let invested = position.invested, invested != held.invested { patch.invested = .some(invested) }
        if held.source != .scalable { patch.source = .scalable }
        if held.coinId == nil, let coinId = CoinCatalog.id(of: position) { patch.coinId = coinId }
        return patch
    }

    /// A price of a day before the one held says nothing new.
    private static func isNews(_ price: HoldingPrice, over held: HoldingPrice?) -> Bool {
        guard let held else { return true }
        return price.date >= held.date && (price.date != held.date || price.price != held.price)
    }
}

nonisolated extension ScalableHoldings.Position {
    /// What `CreateHolding` takes.
    var details: HoldingDetails {
        HoldingDetails(
            holdingKind: kind,
            name: name,
            isin: isin,
            symbol: symbol,
            coinId: CoinCatalog.id(of: self),
            quantity: quantity,
            invested: invested,
            source: .scalable
        )
    }
}

/// The price service's ids of the coins a broker sells, so that a position
/// from Scalable needs no search. Tickers are not unique among all coins; for
/// these there is no doubt which is meant.
nonisolated enum CoinCatalog {
    private static let ids = [
        "AAVE": "aave", "ADA": "cardano", "ALGO": "algorand", "ATOM": "cosmos", "AVAX": "avalanche-2",
        "BCH": "bitcoin-cash", "BNB": "binancecoin", "BTC": "bitcoin", "DOGE": "dogecoin", "DOT": "polkadot",
        "ETC": "ethereum-classic", "ETH": "ethereum", "LINK": "chainlink", "LTC": "litecoin", "NEAR": "near",
        "SHIB": "shiba-inu", "SOL": "solana", "TRX": "tron", "UNI": "uniswap", "XLM": "stellar",
        "XRP": "ripple", "XTZ": "tezos",
    ]

    static func id(ofTicker ticker: String) -> String? {
        ids[ticker.uppercased()]
    }

    static func id(of position: ScalableHoldings.Position) -> String? {
        position.kind == .crypto ? position.symbol.flatMap(id(ofTicker:)) : nil
    }
}
