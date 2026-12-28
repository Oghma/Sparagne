import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The price service as documented, answering what it is told to and keeping
/// what it was asked.
actor FakePriceTransport: SyncTransport {
    private(set) var paths: [String] = []
    private var responses: [SyncResponse]

    /// The last response answers every request after it.
    init(_ responses: SyncResponse...) {
        self.responses = responses
    }

    static func json(_ text: String) -> SyncResponse {
        SyncResponse(status: 200, body: Data(text.utf8))
    }

    func send(_ request: SyncRequest) async throws -> SyncResponse {
        paths.append(request.path)
        #expect(request.bearer == nil && request.body == nil && request.method == "GET")
        return responses.count > 1 ? responses.removeFirst() : responses[0]
    }
}

struct CoinPricesTests {
    @Test("Prices are asked by id alone and read digit by digit; a coin without one is left out")
    func prices() async throws {
        let transport = FakePriceTransport(FakePriceTransport.json(
            #"{"bitcoin":{"eur":67187.3358936566},"shiba-inu":{"eur":8.34e-06},"gone":{},"zero":{"eur":0},"none":{"eur":null}}"#
        ))
        let prices = try await CoinPrices(transport: transport).prices(
            of: ["bitcoin", "shiba-inu", "gone", "zero", "none"], today: "2026-12-20"
        )
        #expect(prices.prices == [
            "bitcoin": DatedPrice(price: "67187.3358936566", date: "2026-12-20"),
            "shiba-inu": DatedPrice(price: "0.00000834", date: "2026-12-20"),
        ])
        #expect(prices.failures.isEmpty)
        #expect(await transport.paths == ["/simple/price?ids=bitcoin,shiba-inu,gone,zero,none&vs_currencies=eur"])
        #expect(try await CoinPrices(transport: transport).prices(of: [], today: "2026-12-20").prices.isEmpty)
        #expect(await transport.paths.count == 1)
    }

    @Test("A search gives the coins in the service's order, with what is typed escaped")
    func search() async throws {
        let transport = FakePriceTransport(FakePriceTransport.json(
            """
            {"coins":[{"id":"bitcoin","name":"Bitcoin","api_symbol":"bitcoin","symbol":"BTC","market_cap_rank":1,"thumb":"x"},
            {"id":"other","name":"Other","symbol":"BTC","market_cap_rank":null}],"exchanges":[]}
            """
        ))
        let coins = try await CoinPrices(transport: transport).search("b&t+c")
        #expect(coins.map(\.id) == ["bitcoin", "other"])
        #expect(coins.map(\.title) == ["Bitcoin \u{00B7} BTC", "Other \u{00B7} BTC"])
        #expect(coins.map(\.isEuro) == [true, true])
        #expect(await transport.paths == ["/search?query=b%26t%2Bc"])
    }

    @Test("A coin's past prices are the first of each day, no further back than the service goes")
    func closes() async throws {
        // 17 December 2026 at 00:00, 00:59 and 23:59 UTC, then the 18th.
        let transport = FakePriceTransport(FakePriceTransport.json(
            #"{"prices":[[1797465600000,80000.123456],[1797469140000,1],[1797551940000,2],[1797552060000,81000],[null,3],[]],"market_caps":[]}"#
        ))
        let coins = CoinPrices(transport: transport)
        #expect(try await coins.closes(of: "bitcoin", from: "2026-12-17", through: "2026-12-18", today: "2026-12-28") == [
            DatedPrice(price: "80000.1235", date: "2026-12-17"), DatedPrice(price: "81000", date: "2026-12-18"),
        ])
        #expect(try await coins.closes(of: "bitcoin", from: "2026-12-18", through: "2026-12-18", today: "2026-12-28").count == 1)
        _ = try await coins.closes(of: "bitcoin", from: "2024-01-01", through: "2026-12-18", today: "2026-12-18")
        #expect(try await coins.closes(of: "bitcoin", from: "2024-01-01", through: "2024-01-08", today: "2026-12-18").isEmpty)
        let paths = await transport.paths
        #expect(paths.count == 3)
        #expect(paths[0] == "/coins/bitcoin/market_chart/range?vs_currency=eur&from=1797465600&to=1797638400")
        #expect(paths[2].contains("&from=1766102400&"))
    }

    @Test("Too many requests, and an answer that is not the documented one, are errors")
    func errors() async {
        let refused = CoinPrices(transport: FakePriceTransport(SyncResponse(status: 429)))
        await #expect(throws: ServerError.self) { try await refused.prices(of: ["bitcoin"], today: "2026-12-20") }
        let odd = CoinPrices(transport: FakePriceTransport(FakePriceTransport.json("[]")))
        await #expect(throws: DecodingError.self) { try await odd.prices(of: ["bitcoin"], today: "2026-12-20") }
    }

    @Test("The service is reached over https, at its public address")
    func address() throws {
        let transport = try #require(CoinPrices.live.transport as? URLSessionTransport)
        #expect(transport.baseURL.absoluteString == "https://api.coingecko.com/api/v3")
    }
}
