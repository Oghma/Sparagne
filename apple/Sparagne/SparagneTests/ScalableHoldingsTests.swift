import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Files in the shape `sc broker holdings --json` writes (`sc` 1.5.1).
enum ScalableFixture {
    static let today = "2026-12-20"
    private static let utc = TimeZone(identifier: "UTC") ?? .gmt

    static let etf = """
        {"kind":"security","isin":"IE00B4L5Y983","name":"iShares Core MSCI World","security_type":"ETF",\
        "quantity":12.5,"pending_quantity":0,"blocked_quantity":0,"fifo_price":80.4,"valuation":1230.25,\
        "valuation_currency":"EUR","quote_venue":"MUNC","quote_mid_price":98.42,"quote_currency":"EUR",\
        "quote_timestamp_utc":"2026-12-14T12:00:00Z","quote_is_outdated":false}
        """
    /// A coin with the products it is held through, neither of them listed.
    static let bitcoin = """
        {"kind":"crypto","ticker":"BTC","name":"Bitcoin","position":{"filled":0.25,"sellable":0.2,"pending":0.05},\
        "etp_positions":[{"isin":"CH0454664001","name":"21Shares Bitcoin","position":{"blocked":0,"filled":1.5,"pending":0}},\
        {"isin":"DE000A3GPMN9","name":"Other","position":null}]}
        """

    static func json(items: [String] = [], coins: [String] = []) -> Data {
        Data("""
            {"ok":true,"command":"broker holdings","data":{"account_id":"a","portfolio_id":"p","resolution":{},\
            "result":{"requested_quote_source":"X","count":\(items.count),"security_count":\(items.count),\
            "crypto_count":\(coins.count),"items":[\(items.joined(separator: ","))],\
            "crypto_items":[\(coins.joined(separator: ","))]}}}

            """.utf8)
    }

    static func read(items: [String] = [], coins: [String] = []) throws -> ScalableHoldings {
        try ScalableHoldings(json(items: items, coins: coins), today: today, timeZone: utc)
    }

    /// `etf` with some of its keys set to others.
    static func etf(_ changes: [String: String]) -> String {
        changes.reduce(etf) { row, change in
            row.replacing(try! Regex("\"\(change.key)\":(\"[^\"]*\"|[^,}]*)"), with: "\"\(change.key)\":\(change.value)")
        }
    }
}

struct ScalableHoldingsTests {
    @Test("A security comes with its quantity, its quote's price and day, and what was paid")
    func security() throws {
        let file = try ScalableFixture.read(items: [ScalableFixture.etf])
        #expect(file.refused.isEmpty)
        #expect(file.positions == [
            ScalableHoldings.Position(
                kind: .etf, name: "iShares Core MSCI World", isin: "IE00B4L5Y983", quantity: "12.5",
                price: HoldingPrice(date: "2026-12-14", price: "98.42", source: .scalable), invested: 100_500
            ),
        ])
        #expect(file.positions[0].value == 123_025)
    }

    @Test("A coin comes with its quantity and no price, which Scalable does not give; pending ones do not count")
    func coin() throws {
        let file = try ScalableFixture.read(coins: [ScalableFixture.bitcoin])
        #expect(file.positions == [
            ScalableHoldings.Position(kind: .crypto, name: "Bitcoin", symbol: "BTC", quantity: "0.25"),
        ])
    }

    @Test("A product a coin is held through is the coin's value, not a second position")
    func backingProduct() throws {
        let product = ScalableFixture.etf([
            "isin": "\"CH0454664001\"", "quantity": "1.5", "fifo_price": "10000", "valuation": "20000",
            "quote_mid_price": "13333.33",
        ])
        let file = try ScalableFixture.read(items: [product, ScalableFixture.etf], coins: [ScalableFixture.bitcoin])
        #expect(file.positions.map(\.name) == ["iShares Core MSCI World", "Bitcoin"])
        let coin = try #require(file.positions.last)
        #expect(coin.price == HoldingPrice(date: "2026-12-14", price: "80000", source: .scalable))
        #expect(coin.value == 2_000_000)
        #expect(coin.invested == 1_500_000)
    }

    @Test("Numbers written as text are read too, digit by digit")
    func numbersAsText() throws {
        let row = ScalableFixture.etf([
            "quantity": "\"0.123456789012\"", "valuation": "\"12.15\"", "quote_mid_price": "\"98.42\"", "fifo_price": "null",
        ])
        let position = try #require(try ScalableFixture.read(items: [row]).positions.first)
        #expect(position.quantity == "0.123456789012")
        #expect(position.price?.price == "98.42")
        #expect(position.invested == nil)
    }

    @Test("When the quote does not give the position's value, the value is what counts, to the cent")
    func valuationWins() throws {
        let row = ScalableFixture.etf(["quantity": "3", "valuation": "100", "quote_mid_price": "33"])
        let position = try #require(try ScalableFixture.read(items: [row]).positions.first)
        #expect(position.price?.price == "33.333333333333")
        #expect(position.value == 10_000)
    }

    @Test("Null is not zero: without a value the price is left out, without a quantity the row is, and says so")
    func nulls() throws {
        let unpriced = ScalableFixture.etf([
            "valuation": "null", "valuation_currency": "null", "quote_mid_price": "null", "quote_currency": "null",
            "quote_timestamp_utc": "null", "security_type": "\"STOCK\"",
        ])
        let file = try ScalableFixture.read(items: [unpriced, ScalableFixture.etf(["quantity": "null", "name": "null"])])
        #expect(file.positions.map(\.price) == [nil])
        #expect(file.positions.map(\.kind) == [.security])
        #expect(file.refused == [
            ScalableHoldings.Refused(name: "IE00B4L5Y983", code: "IE00B4L5Y983", reason: .noQuantity),
        ])
        #expect(file.refused[0].message.contains("IE00B4L5Y983"))
        // A price without its time is of the day it was read.
        let undated = try ScalableFixture.read(items: [ScalableFixture.etf(["quote_timestamp_utc": "null"])])
        #expect(undated.positions[0].price?.date == ScalableFixture.today)
        let fraction = try ScalableFixture.read(items: [
            ScalableFixture.etf(["quote_timestamp_utc": "\"2026-12-13T09:00:00.123Z\""]),
        ])
        #expect(fraction.positions[0].price?.date == "2026-12-13")
    }

    @Test("Only euros are counted: another currency is left out by name, unless the value is in euros")
    func currencies() throws {
        let dollars = ScalableFixture.etf(["valuation_currency": "\"USD\"", "quote_currency": "\"USD\""])
        let file = try ScalableFixture.read(items: [dollars])
        #expect(file.positions.isEmpty)
        #expect(file.refused.map(\.reason) == [.currency("USD")])
        #expect(file.refused[0].message.contains("USD"))
        let quoted = try ScalableFixture.read(items: [ScalableFixture.etf(["quote_currency": "\"USD\""])])
        #expect(quoted.positions[0].value == 123_025)
    }

    @Test("A position at zero is one closed, and keys nobody knows are ignored")
    func zeroAndUnknown() throws {
        let file = try ScalableFixture.read(items: [
            ScalableFixture.etf(["quantity": "0"]),
            ScalableFixture.etf(["isin": "\"US0378331005\"", "quote_venue": "{\"new\":[1]}"]),
        ])
        #expect(file.positions.map(\.isin) == ["US0378331005"])
        #expect(file.refused.isEmpty)
    }

    @Test("Anything else is no holdings file, and a failure of the command says what it was", arguments: [
        "", "ciao", "[]", "{}", "{\"ok\":true,\"data\":{\"result\":{\"orders\":[]}}}", "{\"items\":[]}",
    ])
    func notHoldings(text: String) {
        #expect(throws: ScalableFileError.notHoldings) {
            try ScalableHoldings(Data(text.utf8), today: ScalableFixture.today)
        }
    }

    @Test("The command's own error is passed on")
    func failure() {
        let text = #"{"ok":false,"command":"broker holdings","error":{"code":"auth","message":"not logged in"},"hints":[]}"#
        #expect(throws: ScalableFileError.refused(message: "not logged in")) {
            try ScalableHoldings(Data(text.utf8), today: ScalableFixture.today)
        }
        #expect(ScalableFileError.refused(message: "not logged in").message.contains("not logged in"))
    }
}
