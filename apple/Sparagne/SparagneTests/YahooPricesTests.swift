import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Yahoo Finance as its answers are known to look, by path: written by hand,
/// never recorded from the service.
actor FakeYahoo: SyncTransport {
    private(set) var paths: [String] = []
    private var search: SyncResponse
    private var charts: [String: SyncResponse]

    init(search: SyncResponse = FakePriceTransport.json(#"{"quotes":[]}"#), charts: [String: SyncResponse] = [:]) {
        self.search = search
        self.charts = charts
    }

    static let notFound = SyncResponse(status: 404, body: Data(
        #"{"chart":{"result":null,"error":{"code":"Not Found","description":"No data found, symbol may be delisted"}}}"#.utf8
    ))

    /// A chart whose price was made at noon, UTC, of `day`.
    static func chart(_ price: String, on day: String = "2026-12-18", currency: String = "EUR") -> SyncResponse {
        let time = Int(CoreDate.date("\(day)T12:00:00Z")?.timeIntervalSince1970 ?? 0)
        return FakePriceTransport.json(
            """
            {"chart":{"result":[{"meta":{"currency":"\(currency)","symbol":"X","exchangeName":"GER",
            "regularMarketPrice":\(price),"regularMarketTime":\(time),"gmtoffset":3600},
            "timestamp":[\(time)],"indicators":{"quote":[{"close":[1]}]}}],"error":null}}
            """
        )
    }

    func set(_ symbol: String, _ response: SyncResponse) {
        charts[symbol] = response
    }

    func send(_ request: SyncRequest) async throws -> SyncResponse {
        paths.append(request.path)
        #expect(request.bearer == nil && request.body == nil && request.method == "GET")
        if request.path.hasPrefix("/v1/finance/search?") { return search }
        let chart = request.path.replacingOccurrences(of: "/v8/finance/chart/", with: "")
        #expect(chart.hasSuffix("?range=5d&interval=1d") || chart.contains("?period1=") && chart.hasSuffix("&interval=1d"))
        return charts[chart.split(separator: "?").first.map(String.init) ?? ""] ?? Self.notFound
    }
}

struct YahooPricesTests {
    private static let vwce = FakePriceTransport.json(
        """
        {"explains":[],"count":6,"quotes":[
        {"exchange":"LSE","shortname":"VANG FTSE AW USDA","quoteType":"ETF","symbol":"VWRA.L","longname":"Vanguard FTSE All-World UCITS ETF","exchDisp":"London","isYahooFinance":true},
        {"exchange":"AMS","shortname":"VANGUARD FTSE AW","quoteType":"ETF","symbol":"VWCE.AS","exchDisp":"Amsterdam"},
        {"exchange":"GER","quoteType":"ETF","symbol":"VWCE.DE","longname":"Vanguard FTSE All-World UCITS ETF","exchDisp":"XETRA"},
        {"exchange":"MIL","quoteType":"ETF","symbol":"VWCE.MI","longname":"Vanguard FTSE All-World UCITS ETF","exchDisp":"Milan"},
        {"exchange":"CCC","quoteType":"CRYPTOCURRENCY","symbol":"VWCE-EUR"},
        {"exchange":7,"symbol":"VWCE.XX","quoteType":null},
        {"name":"a private company","isYahooFinance":false}, "odd"
        ],"news":[]}
        """
    )

    @Test("An ISIN gives its listings with their currency, the ones in euros first, Milan and Xetra on top")
    func search() async throws {
        let transport = FakeYahoo(search: Self.vwce, charts: [
            "VWRA.L": FakeYahoo.chart("160.1", currency: "USD"),
            "VWCE.AS": FakeYahoo.chart("142.4"),
            "VWCE.DE": FakeYahoo.chart("142.38"),
            "VWCE.MI": FakeYahoo.chart("142.36"),
        ])
        let search = PriceSearch()
        await search.search(["IE00BK5BQT80", "VWCE"], at: .yahoo, on: YahooPrices(transport: transport))
        let found = search.candidates(at: .yahoo)
        #expect(found.map(\.id) == ["VWCE.MI", "VWCE.DE", "VWCE.AS", "VWCE.XX", "VWRA.L"])
        #expect(found.map(\.currency) == ["EUR", "EUR", "EUR", nil, "USD"])
        #expect(found[0].title == "Vanguard FTSE All-World UCITS ETF \u{00B7} Milan \u{00B7} EUR \u{00B7} VWCE.MI")
        #expect(found[2].name == "VANGUARD FTSE AW")
        #expect(found[3].title == "VWCE.XX \u{00B7} ? \u{00B7} VWCE.XX")
        #expect(search.title(of: "VWCE.DE", at: .yahoo) == "VWCE.DE \u{00B7} XETRA \u{00B7} EUR")
        // Another kind of investment does not see them.
        #expect(search.candidates(at: .coinGecko).isEmpty && search.note(at: .coinGecko) == nil)
        let paths = await transport.paths
        #expect(paths.filter { $0.contains("search") } == ["/v1/finance/search?q=IE00BK5BQT80", "/v1/finance/search?q=VWCE"])
        // Each listing's chart once for each word that found it.
        #expect(paths.count == 12)
    }

    @Test("What a search came to is said: none, none in euros, no currency, no answer")
    func searchNotes() async {
        let listing = FakePriceTransport.json(#"{"quotes":[{"symbol":"VUSA.L"}]}"#)
        var notes: [String?] = []
        for transport in [
            FakeYahoo(),
            FakeYahoo(search: listing, charts: ["VUSA.L": FakeYahoo.chart("9012.5", currency: "GBp")]),
            FakeYahoo(search: listing, charts: ["VUSA.L": SyncResponse(status: 429)]),
            FakeYahoo(search: listing, charts: ["VUSA.L": FakeYahoo.chart("90")]),
            FakeYahoo(search: SyncResponse(status: 401)),
        ] {
            let search = PriceSearch()
            await search.search(["VUSA"], at: .yahoo, on: YahooPrices(transport: transport))
            notes.append(search.note(at: .yahoo))
            #expect(!search.isSearching)
        }
        #expect(Set(notes).count == 5 && !notes.contains(nil))
    }

    @Test("A search answered with anything but listings is an error")
    func searchErrors() async {
        for response in [
            SyncResponse(status: 429, body: Data("Too Many Requests".utf8)),
            FakePriceTransport.json(#"{"finance":{"result":null,"error":{"code":"Unauthorized"}}}"#),
            FakePriceTransport.json("<html>"),
        ] {
            let yahoo = YahooPrices(transport: FakeYahoo(search: response))
            await #expect(throws: (any Error).self) { try await yahoo.search("VWCE") }
        }
    }

    @Test("Prices come one call a symbol, in euros alone; one unknown is left out, one without an answer is told apart")
    func prices() async throws {
        let transport = FakeYahoo(charts: [
            "VWCE.DE": FakeYahoo.chart("142.3800048828125"),
            "VUSA.L": FakeYahoo.chart("9012.5", currency: "GBp"),
            "%5EIDX": FakeYahoo.chart("0.012345"),
            "DOWN.MI": SyncResponse(status: 503),
        ])
        let answer = try await YahooPrices(transport: transport).prices(
            of: ["VWCE.DE", "VUSA.L", "^IDX", "DOWN.MI", "GONE.DE"], today: "2026-12-20"
        )
        #expect(answer.prices == [
            "VWCE.DE": DatedPrice(price: "142.38", date: "2026-12-18"),
            "^IDX": DatedPrice(price: "0.012345", date: "2026-12-18"),
        ])
        #expect(Set(answer.failures.keys) == ["DOWN.MI"])
        #expect(await transport.paths.count == 5)
        #expect(try await YahooPrices(transport: transport).prices(of: [], today: "2026-12-20").prices.isEmpty)
    }

    private static func chart(_ json: String) throws -> YahooPrices.Chart? {
        try YahooPrices.chart(FakePriceTransport.json(json))
    }

    @Test("The day is the market's, not the Mac's nor Greenwich's")
    func marketDay() throws {
        // 23:30 UTC of the 17th, past midnight in Milan.
        let chart = try Self.chart(
            #"{"chart":{"result":[{"meta":{"currency":"EUR","regularMarketPrice":10,"regularMarketTime":1797550200,"gmtoffset":3600}}]}}"#
        )
        #expect(chart?.price == DatedPrice(price: "10", date: "2026-12-18"))
    }

    @Test("Without the price of now the last close is taken; without a day there is no price")
    func missingFields() throws {
        let closes = try Self.chart(
            """
            {"chart":{"result":[{"meta":{"currency":"EUR","regularMarketPrice":"n/a"},
            "timestamp":[1797408000,1797494400,1797580800],
            "indicators":{"quote":[{"close":[141.5,142.25,null]}]}}],"error":null}}
            """
        )
        #expect(closes?.price == DatedPrice(price: "142.25", date: "2026-12-17"))
        let undated = try Self.chart(#"{"chart":{"result":[{"meta":{"regularMarketPrice":10}}]}}"#)
        #expect(undated == YahooPrices.Chart())
        let zero = try Self.chart(
            #"{"chart":{"result":[{"meta":{"currency":"EUR","regularMarketPrice":0,"regularMarketTime":1797550200}}]}}"#
        )
        #expect(zero?.price == nil)
    }

    @Test("The closes of past days are asked by their dates alone, on the market's days, and only in euros")
    func closes() async throws {
        // 09:00 in Milan of Thu 17, Fri 18, Mon 21 and Tue 22 December.
        func week(_ currency: String) -> SyncResponse {
            FakePriceTransport.json(
                """
                {"chart":{"result":[{"meta":{"currency":"\(currency)","gmtoffset":3600},
                "timestamp":[1797494400,1797580800,1797840000,1797926400],
                "indicators":{"quote":[{"close":[141.5,null,142.3800048828125,143]}]}}],"error":null}}
                """
            )
        }
        let transport = FakeYahoo(charts: ["VWCE.MI": week("EUR"), "VUSA.L": week("GBp"), "DOWN.MI": SyncResponse(status: 503)])
        let yahoo = YahooPrices(transport: transport)
        func closes(_ id: String) async throws -> [DatedPrice] {
            try await yahoo.closes(of: id, from: "2026-12-18", through: "2026-12-21", today: "2026-12-28")
        }
        #expect(try await closes("VWCE.MI") == [DatedPrice(price: "142.38", date: "2026-12-21")])
        #expect(await transport.paths == ["/v8/finance/chart/VWCE.MI?period1=1797465600&period2=1797984000&interval=1d"])
        #expect(try await closes("VUSA.L").isEmpty)
        #expect(try await closes("GONE.MI").isEmpty)
        await #expect(throws: ServerError.self) { try await closes("DOWN.MI") }
    }

    @Test("A symbol nobody knows has no chart; any other refusal, or an empty answer, is an error")
    func chartErrors() throws {
        #expect(try YahooPrices.chart(FakeYahoo.notFound) == nil)
        #expect(try YahooPrices.chart(SyncResponse(status: 200, body: FakeYahoo.notFound.body)) == nil)
        #expect(throws: ServerError.priceService(status: 200, "Invalid Crumb")) {
            try Self.chart(#"{"chart":{"result":null,"error":{"code":"Unauthorized","description":"Invalid Crumb"}}}"#)
        }
        #expect(throws: ServerError.self) { try Self.chart(#"{"chart":{"result":[],"error":null}}"#) }
        #expect(throws: DecodingError.self) { try Self.chart("{}") }
        #expect(throws: ServerError.self) { try YahooPrices.chart(SyncResponse(status: 401)) }
    }

    @Test("The service is reached over https, without cookies and without waiting long")
    func address() throws {
        let transport = try #require(YahooPrices.live.transport as? URLSessionTransport)
        #expect(transport.baseURL.absoluteString == "https://query1.finance.yahoo.com")
        #expect(!transport.keepsCookies && transport.timeout <= 10)
    }
}
