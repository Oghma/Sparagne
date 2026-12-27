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
        let prices = try await CoinPrices(transport: transport).prices(of: ["bitcoin", "shiba-inu", "gone", "zero", "none"])
        #expect(prices == ["bitcoin": "67187.3358936566", "shiba-inu": "0.00000834"])
        #expect(await transport.paths == ["/simple/price?ids=bitcoin,shiba-inu,gone,zero,none&vs_currencies=eur"])
        #expect(try await CoinPrices(transport: transport).prices(of: []).isEmpty)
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
        #expect(coins.map(\.market_cap_rank) == [1, nil])
        #expect(await transport.paths == ["/search?query=b%26t%2Bc"])
    }

    @Test("Too many requests, and an answer that is not the documented one, are errors")
    func errors() async {
        let refused = CoinPrices(transport: FakePriceTransport(SyncResponse(status: 429)))
        await #expect(throws: ServerError.self) { try await refused.prices(of: ["bitcoin"]) }
        let odd = CoinPrices(transport: FakePriceTransport(FakePriceTransport.json("[]")))
        await #expect(throws: DecodingError.self) { try await odd.prices(of: ["bitcoin"]) }
    }

    @Test("The service is reached over https, at its public address")
    func address() throws {
        let transport = try #require(CoinPrices.live.transport as? URLSessionTransport)
        #expect(transport.baseURL.absoluteString == "https://api.coingecko.com/api/v3")
    }
}
