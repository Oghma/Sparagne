import Foundation
import SparagneCore

/// The prices of ETFs, funds and shares: Yahoo Finance's public endpoints.
/// Only a listing's symbol leaves the Mac, or the ISIN, the ticker or the name
/// looked up.
///
/// They need no key, are not documented and may change or close any day:
/// every field is read as if it could be missing or something else, and an
/// answer that makes no sense is no answer. No cookie and no token is ever
/// asked for or kept.
nonisolated struct YahooPrices: PriceSource {
    let transport: any SyncTransport

    /// With a browser's plain name: the service is known to turn away the
    /// names of programs, with a `429` on the first call.
    static let live = YahooPrices(transport: URLSessionTransport(
        baseURL: URL(string: "https://query1.finance.yahoo.com") ?? URL(filePath: "/"),
        timeout: 10,
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        keepsCookies: false
    ))

    /// The calls under way together: one symbol takes one.
    private static let atOnce = 3
    /// The listings of one search whose currency is asked for.
    private static let mostFound = 10
    /// What the search also finds, and is nobody's investment here.
    private static let otherKinds: Set<String> = ["CRYPTOCURRENCY", "CURRENCY", "FUTURE", "INDEX", "OPTION"]

    /// The last price of each listing in euros, on its market's day. One the
    /// service does not know, or quotes in anything else, is left out.
    func prices(of ids: [String], today: NaiveDate) async throws -> PriceAnswer {
        var answer = PriceAnswer()
        for (id, result) in await charts(of: ids) {
            switch result {
            case .success(let chart): answer.prices[id] = chart.flatMap { $0.currency == "EUR" ? $0.price : nil }
            case .failure(let error): answer.failures[id] = error
            }
        }
        return answer
    }

    /// The listings of an ISIN, a ticker or a name, each with its currency,
    /// which only its chart tells: `nil` when that did not come.
    func search(_ words: String) async throws -> [PriceCandidate] {
        struct Quote: Decodable {
            let symbol: Lossy<String>?
            let exchange: Lossy<String>?
            let exchDisp: Lossy<String>?
            let quoteType: Lossy<String>?
            let shortname: Lossy<String>?
            let longname: Lossy<String>?
        }
        struct Found: Decodable { let quotes: [Lossy<Quote>] }

        let response = try await transport.get("/v1/finance/search", [URLQueryItem(name: "q", value: words)])
        guard response.status == 200 else { throw ServerError.priceService(status: response.status) }
        var candidates: [PriceCandidate] = []
        for quote in try JSONDecoder().decode(Found.self, from: response.body).quotes.compactMap(\.value) {
            guard let symbol = quote.symbol?.value, !symbol.isBlank,
                  !Self.otherKinds.contains(quote.quoteType?.value?.uppercased() ?? ""),
                  !candidates.contains(where: { $0.id == symbol })
            else { continue }
            candidates.append(PriceCandidate(
                id: symbol,
                name: quote.longname?.value ?? quote.shortname?.value ?? symbol,
                symbol: symbol,
                exchange: quote.exchDisp?.value ?? quote.exchange?.value,
                currency: nil
            ))
        }
        candidates = Array(candidates.prefix(Self.mostFound))
        let charts = await charts(of: candidates.map(\.id))
        return candidates.map { candidate in
            var candidate = candidate
            if case .success(let chart?) = charts[candidate.id] {
                candidate.currency = chart.currency
                candidate.exchange = candidate.exchange ?? chart.exchange
            }
            return candidate
        }
    }

    /// The closes of a listing in euros, on its market's days; today's is the
    /// price so far. The service has them already divided by any later split.
    func closes(of id: String, from first: NaiveDate, through last: NaiveDate, today: NaiveDate) async throws -> [DatedPrice] {
        // A day more on each side: the market's midnight is not Greenwich's.
        guard let from = CoreDate.seconds(first, adding: -1), let to = CoreDate.seconds(last, adding: 2) else { return [] }
        let chart = try await chart(
            of: id, [URLQueryItem(name: "period1", value: "\(from)"), URLQueryItem(name: "period2", value: "\(to)")]
        ).get()
        guard let chart, chart.currency == "EUR" else { return [] }
        return chart.closes.days(from: first, through: last)
    }

    // MARK: - A listing's chart

    struct Chart: Equatable, Sendable {
        var currency: String?
        var exchange: String?
        var price: DatedPrice?
        /// Of the days asked for, oldest first.
        var closes: [DatedPrice] = []
    }

    /// The chart of each symbol, a few at a time: `nil` for one the service
    /// does not know.
    private func charts(of symbols: [String]) async -> [String: Result<Chart?, any Error>] {
        await withTaskGroup(of: (String, Result<Chart?, any Error>).self) { group in
            var waiting = Set(symbols).sorted()[...]
            for symbol in waiting.prefix(Self.atOnce) {
                group.addTask { (symbol, await chart(of: symbol)) }
            }
            waiting = waiting.dropFirst(Self.atOnce)
            var charts: [String: Result<Chart?, any Error>] = [:]
            for await (symbol, chart) in group {
                charts[symbol] = chart
                if let next = waiting.popFirst() {
                    group.addTask { (next, await self.chart(of: next)) }
                }
            }
            return charts
        }
    }

    /// The days of `range` one by one; the last few unless it says others.
    private func chart(
        of symbol: String, _ range: [URLQueryItem] = [URLQueryItem(name: "range", value: "5d")]
    ) async -> Result<Chart?, any Error> {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        do {
            let response = try await transport.get(
                "/v8/finance/chart/" + (symbol.addingPercentEncoding(withAllowedCharacters: unreserved) ?? symbol),
                range + [URLQueryItem(name: "interval", value: "1d")]
            )
            return .success(try Self.chart(response))
        } catch {
            return .failure(error)
        }
    }

    /// `nil` when the answer is that there is no such symbol.
    static func chart(_ response: SyncResponse) throws -> Chart? {
        struct Meta: Decodable {
            let currency: Lossy<String>?
            let exchangeName: Lossy<String>?
            let regularMarketPrice: Lossy<Decimal>?
            let regularMarketTime: Lossy<Double>?
            /// Seconds from UTC to the market's clock.
            let gmtoffset: Lossy<Int>?
        }
        struct Closes: Decodable { let close: Lossy<[Decimal?]>? }
        struct Indicators: Decodable { let quote: Lossy<[Closes]>? }
        struct Listing: Decodable {
            let meta: Lossy<Meta>?
            let timestamp: Lossy<[Double?]>?
            let indicators: Lossy<Indicators>?
        }
        struct Refusal: Decodable {
            let code: Lossy<String>?
            let description: Lossy<String>?
        }
        struct Body: Decodable {
            let result: [Lossy<Listing>]?
            let error: Lossy<Refusal>?
        }
        struct Answer: Decodable { let chart: Body }

        guard response.status != 404 else { return nil }
        guard response.status == 200 else { throw ServerError.priceService(status: response.status) }
        let body = try JSONDecoder().decode(Answer.self, from: response.body).chart
        if let refusal = body.error {
            let code = refusal.value?.code?.value ?? ""
            if code.lowercased() == "not found" { return nil }
            throw ServerError.priceService(status: 200, refusal.value?.description?.value ?? code)
        }
        guard let listing = body.result?.first?.value, let meta = listing.meta?.value else {
            throw ServerError.priceService(status: 200, "no chart")
        }

        let zone = meta.gmtoffset?.value.flatMap { TimeZone(secondsFromGMT: $0) } ?? CoreDate.utc
        func dated(_ price: Decimal?, _ time: Double?) -> DatedPrice? {
            guard let price, let time, time > 0, let text = ExactNumber.quoted(price) else { return nil }
            return DatedPrice(price: text, date: CoreDate.day(Date(timeIntervalSince1970: time), timeZone: zone))
        }
        // The last day with a close, where the price of now does not say
        // which day it is of, or is not there.
        let closes = zip(listing.timestamp?.value ?? [], listing.indicators?.value?.quote?.value?.first?.close?.value ?? [])
            .compactMap { dated($1, $0) }
        return Chart(
            currency: meta.currency?.value,
            exchange: meta.exchangeName?.value,
            price: dated(meta.regularMarketPrice?.value, meta.regularMarketTime?.value)
                ?? closes.last,
            closes: closes
        )
    }
}

/// A value that may not be what it was expected to be: `nil` then, and the
/// rest of the answer is still read.
nonisolated private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        // Not `Value(from:)`: only its containers read a number as a Decimal.
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}
