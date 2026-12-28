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
        // None yet: its purchases will say how many. Paid for, there are some.
        #expect(draft.problem() == nil)
        draft.invested = "900"
        #expect(draft.problem() == DraftNote(HoldingDraftError.quantity, isGuidance: true))
        draft.invested = ""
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
        draft.pick(PriceCandidate(id: "bitcoin", name: "Bitcoin", symbol: "BTC"))
        #expect((draft.name, draft.symbol, draft.coinId ?? "") == ("Bitcoin", "BTC", "bitcoin"))
        draft.symbol = "btc "
        #expect(draft.coinId == "bitcoin")
        draft.symbol = "ETH"
        #expect(draft.coinId == nil)
        #expect(draft.searchWords == ["ETH"])
    }

    private static let xetra = PriceCandidate(
        id: "VWCE.DE", name: "Vanguard FTSE All-World", symbol: "VWCE.DE", exchange: "XETRA", currency: "EUR"
    )

    @Test("A listing gives the ETF its price until the ISIN is another one, or it is unlinked")
    func listings() {
        var draft = HoldingDraft(owner: "matteo")
        draft.name = "World"
        #expect(draft.searchWords == ["World"])
        #expect(!draft.offersListing)
        draft.isin = "ie00bk5bqt80"
        #expect(draft.searchWords == ["IE00BK5BQT80"])
        #expect(draft.offersListing)
        let manualNote = draft.priceNote
        draft.pick(Self.xetra)
        #expect((draft.name, draft.symbol, draft.coinId ?? "") == ("World", "VWCE", "VWCE.DE"))
        #expect(draft.searchWords == ["IE00BK5BQT80", "VWCE"])
        #expect(!draft.offersListing)
        #expect(draft.priceNote != manualNote)

        // A label, and another kind the same service prices.
        draft.symbol = "ALLWORLD"
        draft.isin = "IE00BK5BQT80 "
        draft.kind = .security
        #expect(draft.coinId == "VWCE.DE")
        draft.isin = "IE00BK5BQT8"
        #expect(draft.coinId == nil)

        draft.pick(Self.xetra)
        draft.unlinkPrice()
        #expect(draft.coinId == nil)
        draft.pick(Self.xetra)
        draft.kind = .crypto
        #expect(draft.coinId == nil)
        #expect(draft.isin.isEmpty)
    }

    @Test("An ISIN found by its listing's name, typed afterwards, keeps the listing")
    func isinTypedLater() {
        var draft = HoldingDraft(owner: "matteo")
        draft.pick(Self.xetra)
        for typed in ["I", "IE00", "IE00BK5BQT80"] { draft.isin = typed }
        #expect(draft.coinId == "VWCE.DE")
    }

    @Test("Only a listing in euros is taken; another, or one of unknown currency, says why not")
    func onlyEuros() {
        let search = PriceSearch()
        var draft = HoldingDraft(owner: "matteo")
        var other = Self.xetra
        var notes: Set<String?> = []
        for currency in ["USD", "GBp", nil] {
            other.currency = currency
            draft.pick(other)
            search.choose(other, into: &draft)
            #expect(draft.coinId == nil)
            #expect(draft.name.isEmpty)
            notes.insert(PriceSearch.refusal(of: other))
        }
        #expect(notes.count == 3 && !notes.contains(nil))
        search.choose(Self.xetra, into: &draft)
        #expect(draft.coinId == "VWCE.DE")
        #expect(PriceSearch.refusal(of: Self.xetra) == nil)
    }

    @Test("A position with an ISIN and no listing is offered one; a coin, an archived one or a linked one is not")
    func offered() {
        func lacks(_ isin: String?, kind: HoldingKind = .etf, id: String? = nil, archived: Bool = false) -> Bool {
            var holding = Self.holding("a", price: nil, archived: archived, coin: id, kind: kind)
            holding.details.isin = isin
            return HoldingRow.rows([holding], person: nil, parts: [], today: "2026-12-20")[0].lacksListing
        }
        #expect(lacks("IE00BK5BQT80"))
        #expect(lacks("IE00BK5BQT80", kind: .security))
        #expect(!lacks(nil))
        #expect(!lacks("IE00BK5BQT80", id: "VWCE.DE"))
        #expect(!lacks("IE00BK5BQT80", archived: true))
        #expect(!lacks("IE00BK5BQT80", kind: .crypto))
        #expect(HoldingRow.source(.priceService, kind: .etf) != HoldingRow.source(.priceService, kind: .crypto))
    }

    private static func holding(
        _ name: String, price: HoldingPrice?, archived: Bool = false, coin: String? = nil, kind: HoldingKind = .crypto
    ) -> HoldingView {
        HoldingView.fixture(
            id: name,
            details: HoldingDetails(
                holdingKind: kind, name: name, coinId: coin, quantity: "1", invested: 8_001
            ),
            owners: [OwnerShare(person: "elisa", shareBp: 5_000), OwnerShare(person: "matteo", shareBp: 5_000)],
            price: price,
            value: price.flatMap { ExactNumber.cents("1", at: $0.price) },
            archived: archived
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
        // A market is closed for days at a time.
        #expect(!HoldingRow.isStale(Self.holding("f", price: price, coin: "F.DE", kind: .etf), today: "2026-11-07"))
        #expect(HoldingRow.isStale(Self.holding("f", price: price, coin: "F.DE", kind: .etf), today: "2026-11-08"))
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
        #expect(HoldingRow.services([Self.holding("a", price: nil), Self.holding("b", price: nil, archived: true, coin: "b")]).isEmpty)
        #expect(HoldingRow.services([
            Self.holding("b", price: nil, coin: "b"), Self.holding("c", price: nil, coin: "C.DE", kind: .etf),
        ]) == [.coinGecko, .yahoo])
        #expect(HoldingRow.identity(Self.holding("a", price: nil)) == "a \u{00B7} elisa 50% \u{00B7} matteo 50%")
    }

    @Test("A search lists the coins to choose from, and says so when it finds none or gets no answer")
    func search() async {
        let search = PriceSearch()
        #expect(search.title(of: "bitcoin", at: .coinGecko) == "bitcoin")
        await search.search(["btc"], at: .coinGecko, on: CoinPrices(transport: FakePriceTransport(FakePriceTransport.json(
            #"{"coins":[{"id":"bitcoin","name":"Bitcoin","symbol":"btc","market_cap_rank":1}]}"#
        ))))
        #expect(search.title(of: "bitcoin", at: .coinGecko) == "Bitcoin \u{00B7} BTC")
        #expect(search.title(of: nil, at: .coinGecko) == String(localized: "Choose\u{2026}"))
        let found = search.note(at: .coinGecko)
        await search.search(["zzz"], at: .coinGecko, on: CoinPrices(transport: FakePriceTransport(FakePriceTransport.json(#"{"coins":[]}"#))))
        #expect(search.candidates(at: .coinGecko).isEmpty)
        let none = search.note(at: .coinGecko)
        await search.search(["btc"], at: .coinGecko, on: CoinPrices(transport: FakePriceTransport(SyncResponse(status: 429))))
        #expect(Set([found, none, search.note(at: .coinGecko)]).count == 3)
        #expect(!search.isSearching)
    }
}
