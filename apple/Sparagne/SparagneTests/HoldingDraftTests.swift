import Foundation
import SparagneCore
import Testing

@testable import Sparagne

struct HoldingDraftTests {
    @Test("What is missing is guidance, what does not read is a mistake, in the sheet's order")
    func problems() {
        var draft = HoldingDraft(owner: "matteo")
        #expect(draft.problem()?.isMistake == false)
        draft.name = "World"
        #expect(draft.problem()?.isMistake == false)
        draft.quantity = "dieci"
        #expect(draft.problem() == DraftNote(HoldingDraftError.quantity, isGuidance: false))
        draft.quantity = "10"
        #expect(draft.problem() == nil)
        draft.isin = "IE00"
        #expect(draft.problem()?.text == HoldingDraftError.isin.message)
        draft.isin = "IE00B4L5Y983"
        draft.price = "x"
        #expect(draft.problem()?.text == HoldingDraftError.price.message)
        draft.price = "98,42"
        draft.invested = "-3"
        #expect(draft.problem()?.text == HoldingDraftError.invested.message)
        draft.invested = "900"
        draft.owners.rows[0].percent = "50"
        #expect(draft.problem()?.text == OwnersDraftError.sum.message)
        #expect(draft.value == 98_420)
    }

    @Test("Another symbol is another coin, and another kind keeps no coin and no ISIN")
    func coins() {
        var draft = HoldingDraft(owner: "matteo")
        draft.isin = "IE00B4L5Y983"
        draft.kind = .crypto
        #expect(draft.isin.isEmpty)
        draft.pick(CoinPrices.Coin(id: "bitcoin", name: "Bitcoin", symbol: "btc", market_cap_rank: 1))
        #expect((draft.name, draft.symbol, draft.coinId ?? "") == ("Bitcoin", "BTC", "bitcoin"))
        draft.symbol = "btc "
        #expect(draft.coinId == "bitcoin")
        draft.symbol = "ETH"
        #expect(draft.coinId == nil)
        #expect(draft.searchWords == "ETH")
    }

    private static func holding(_ name: String, price: HoldingPrice?, archived: Bool = false, coin: String? = nil) -> HoldingView {
        HoldingView(
            id: name,
            details: HoldingDetails(
                holdingKind: .etf, name: name, coinId: coin, quantity: "1", invested: 8_001
            ),
            owners: [OwnerShare(person: "elisa", shareBp: 5_000), OwnerShare(person: "matteo", shareBp: 5_000)],
            price: price,
            value: price.flatMap { ExactNumber.cents("1", at: $0.price) },
            archived: archived,
            createdBy: "matteo"
        )
    }

    @Test("The rows put the archived last, split by owner, and mark a price nobody brought for a while")
    func rows() {
        let price = HoldingPrice(date: "2026-11-01", price: "100.01", source: .manual)
        let holdings = [
            Self.holding("a", price: price, archived: true), Self.holding("b", price: price), Self.holding("c", price: nil),
        ]
        let whole = HoldingRow.rows(holdings, person: nil, parts: [], today: "2026-12-20")
        #expect(whole.map(\.id) == ["b", "c", "a"])
        #expect(whole.map(\.gain) == [2_000, nil, 2_000])
        #expect(whole.map(\.isStale) == [true, false, false])
        #expect(HoldingRow.gain(whole[0].gain, of: whole[0].invested) == "+20,00 (+25,0%)")
        #expect(HoldingRow.gain(-2_000, of: 8_000) == "-20,00 (-25,0%)")
        #expect(HoldingRow.gain(nil, of: 8_000) == TransactionRow.placeholder)

        let part = PersonHoldingPart(holdingId: "b", shareBp: 5_000, valuePart: 5_001, investedPart: 4_001)
        let hers = HoldingRow.rows(holdings, person: "elisa", parts: [part], today: "2026-12-20")
        #expect(hers.map(\.value) == [5_001, nil, 5_001])
        #expect(hers.map(\.share) == [5_000, 5_000, 5_000])
        #expect(HoldingRow.rows(holdings, person: "giulia", parts: [], today: "2026-12-20").isEmpty)

        #expect(!HoldingRow.isStale(Self.holding("d", price: price), today: "2026-12-01"))
        #expect(HoldingRow.isStale(Self.holding("d", price: price), today: "2026-12-02"))
        #expect(HoldingRow.isStale(Self.holding("e", price: price, coin: "b"), today: "2026-11-04"))
        #expect(!HoldingRow.isStale(Self.holding("e", price: price, coin: "b"), today: "2026-11-03"))
    }

    @Test("An old price says what to do about it, by who brings it; VoiceOver reads the row whole")
    func words() {
        let price = HoldingPrice(date: "2026-11-01", price: "100.01", source: .manual)
        func row(_ holding: HoldingView, on today: NaiveDate) -> HoldingRow {
            HoldingRow.rows([holding], person: nil, parts: [], today: today)[0]
        }
        #expect(row(Self.holding("a", price: nil), on: "2026-12-20").priceNote == nil)
        #expect(row(Self.holding("a", price: price), on: "2026-11-02").priceNote == String(localized: "Typed by hand"))
        let old = row(Self.holding("a", price: price), on: "2026-12-20")
        #expect(old.priceNote != row(Self.holding("a", price: price, coin: "b"), on: "2026-12-20").priceNote)
        #expect(old.spoken.contains("20,00"))
        #expect(old.spoken.contains(old.priceNote ?? "?"))
        #expect(!HoldingRow.hasCoins([Self.holding("a", price: nil), Self.holding("b", price: nil, archived: true, coin: "b")]))
        #expect(HoldingRow.hasCoins([Self.holding("b", price: nil, coin: "b")]))
        #expect(HoldingRow.identity(Self.holding("a", price: nil)) == "a \u{00B7} elisa 50% \u{00B7} matteo 50%")
    }

    @Test("A search lists the coins to choose from, and says so when it finds none or gets no answer")
    func search() async {
        let search = CoinSearch()
        #expect(search.title(of: "bitcoin") == "bitcoin")
        await search.search("btc", on: CoinPrices(transport: FakePriceTransport(FakePriceTransport.json(
            #"{"coins":[{"id":"bitcoin","name":"Bitcoin","symbol":"btc","market_cap_rank":1}]}"#
        ))))
        #expect(search.title(of: "bitcoin") == "Bitcoin \u{00B7} BTC")
        #expect(search.title(of: nil) == String(localized: "Choose\u{2026}"))
        let found = search.note
        await search.search("zzz", on: CoinPrices(transport: FakePriceTransport(FakePriceTransport.json(#"{"coins":[]}"#))))
        #expect(search.coins.isEmpty)
        let none = search.note
        await search.search("btc", on: CoinPrices(transport: FakePriceTransport(SyncResponse(status: 429))))
        #expect(Set([found, none, search.note]).count == 3)
        #expect(!search.isSearching)
    }
}
