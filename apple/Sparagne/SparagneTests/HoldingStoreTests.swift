import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The investments on the store (`AppStore+Holdings.swift`), against the
/// in-memory core: the sheet's writes, a Scalable file, the coins' prices and
/// the undo of each.
struct HoldingStoreTests {
    private static func world() -> HoldingDraft {
        var draft = HoldingDraft(owner: "matteo")
        draft.name = " MSCI World "
        draft.isin = "ie00b4l5y983"
        draft.quantity = "12,5"
        draft.price = "98,42"
        draft.invested = "1.005,00"
        return draft
    }

    private static func bitcoin() -> HoldingDraft {
        var draft = HoldingDraft(owner: "matteo")
        draft.kind = .crypto
        draft.quantity = "0,5"
        draft.pick(CoinPrices.Coin(id: "bitcoin", name: "Bitcoin", symbol: "btc", market_cap_rank: 1))
        return draft
    }

    private static func undo(_ store: AppStore, _ manager: UndoManager) async {
        manager.undo()
        await store.settle()
    }

    private static func redo(_ store: AppStore, _ manager: UndoManager) async {
        manager.redo()
        await store.settle()
    }

    // MARK: - The sheet

    @Test("A new investment counts in the net worth at once; undo takes it away and redo brings the same one back")
    func createAndUndo() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createHolding(Self.world()))
        let holding = try #require(store.holdings.first)
        #expect(holding.details.name == "MSCI World")
        #expect(holding.details.isin == "IE00B4L5Y983")
        #expect(holding.value == 123_025)
        #expect(holding.price == HoldingPrice(date: TestDay.today, price: "98.42", source: .manual))
        let totals = try #require(store.wealthSummary).household
        #expect(totals.netWorth == 100_000 + 123_025)
        #expect(totals.investmentGain == 22_525)

        await Self.undo(store, manager)
        #expect(store.holdings.isEmpty)
        #expect(store.wealthSummary?.household.netWorth == 100_000)
        await Self.redo(store, manager)
        #expect(store.holdings == [holding])
        #expect(store.presentedError == nil)
    }

    @Test("An edit sends only what changed, clears what was emptied, and undo puts both back")
    func editAndUndo() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createHolding(Self.world()))
        let before = try #require(store.holdings.first)
        let sent = try await TestStore.outbox(store)
        #expect(await store.updateHolding(before, draft: HoldingDraft(holding: before)))
        #expect(try await TestStore.outbox(store) == sent)

        var edit = HoldingDraft(holding: before)
        edit.quantity = "13"
        edit.price = "100"
        edit.invested = ""
        #expect(await store.updateHolding(before, draft: edit))
        let after = try #require(store.holdings.first)
        #expect(after.value == 130_000)
        #expect(after.details.invested == nil)
        #expect(after.details.isin == before.details.isin)

        await Self.undo(store, manager)
        #expect(store.holdings == [before])
        await Self.redo(store, manager)
        #expect(store.holdings == [after])
        #expect(store.presentedError == nil)
    }

    @Test("Archiving and deleting take it out of the figures, each a step to undo")
    func archiveAndDelete() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createHolding(Self.world()))
        let holding = try #require(store.holdings.first)
        #expect(await store.setHoldingArchived(holding, true))
        #expect(store.holdings.first?.archived == true)
        #expect(store.wealthSummary?.household.investments == 0)
        await Self.undo(store, manager)
        #expect(store.holdings == [holding])
        #expect(await store.deleteHolding(holding))
        #expect(store.holdings.isEmpty)
        await Self.undo(store, manager)
        #expect(store.holdings == [holding])
        #expect(store.presentedError == nil)
    }

    // MARK: - The coins' prices

    @Test("A coin's price comes once a day by itself, and leaves the undo of other steps alone")
    func automaticPrice() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let transport = FakePriceTransport(
            FakePriceTransport.json(#"{"bitcoin":{"eur":80000}}"#),
            FakePriceTransport.json(#"{"bitcoin":{"eur":81000}}"#)
        )
        store.holdingPrices.service = CoinPrices(transport: transport)
        #expect(await store.createHolding(Self.bitcoin()))
        #expect(store.holdings.first?.value == nil)

        await store.updateHoldingPrices(isAsked: false)
        #expect(store.holdings.first?.price == HoldingPrice(date: TestDay.today, price: "80000", source: .priceService))
        #expect(store.holdings.first?.value == 4_000_000)
        let sent = try await TestStore.outbox(store)
        await store.updateHoldingPrices(isAsked: false)
        #expect(await transport.paths.count == 1)
        #expect(try await TestStore.outbox(store) == sent)

        // The button asks again, and corrects today's.
        await store.updateHoldingPrices(isAsked: true)
        #expect(store.holdings.first?.value == 4_050_000)
        await store.updateHoldingPrices(isAsked: true)
        #expect(try await TestStore.outbox(store) == sent + 1)

        // The creation is still the step to undo.
        await Self.undo(store, manager)
        #expect(store.presentedError == nil)
        #expect(store.holdings.isEmpty)
    }

    @Test("No answer leaves the price, raises no alert and is asked again the next time")
    func noAnswer() async throws {
        let store = try await TestStore.make()
        let transport = FakePriceTransport(SyncResponse(status: 429), FakePriceTransport.json(#"{"bitcoin":{"eur":80000}}"#))
        store.holdingPrices.service = CoinPrices(transport: transport)
        #expect(await store.createHolding(Self.bitcoin()))
        await store.updateHoldingPrices(isAsked: false)
        #expect(store.presentedError == nil)
        #expect(store.holdingPrices.failed)
        #expect(store.holdings.first?.price == nil)
        await store.updateHoldingPrices(isAsked: false)
        #expect(!store.holdingPrices.failed)
        #expect(store.holdings.first?.value == 4_000_000)
    }

    @Test("A price is written when the value moved, or before the one held goes stale, never over a later one")
    func whatIsWritten() async throws {
        func held(_ price: ExactDecimal, on date: NaiveDate) -> HoldingView {
            HoldingView(
                id: "h",
                details: HoldingDetails(holdingKind: .crypto, name: "B", coinId: "b", quantity: "2", source: .manual),
                owners: [],
                price: HoldingPrice(date: date, price: price, source: .priceService),
                value: ExactNumber.cents("2", at: price),
                archived: false,
                createdBy: "matteo"
            )
        }
        func write(_ price: ExactDecimal, over holding: HoldingView, isAsked: Bool = false) -> ExactDecimal? {
            HoldingPriceUpdater.write(price, for: holding, today: "2026-12-20", isAsked: isAsked)?.price
        }
        #expect(write("11", over: held("10", on: "2026-12-19")) == "11")
        #expect(write("10.001", over: held("10", on: "2026-12-19")) == nil)
        #expect(write("10", over: held("10", on: "2026-12-18")) == "10")
        #expect(write("11", over: held("10", on: "2026-12-20")) == nil)
        #expect(write("11", over: held("10", on: "2026-12-20"), isAsked: true) == "11")
        #expect(write("10", over: held("10", on: "2026-12-20"), isAsked: true) == nil)
        #expect(write("11", over: held("10", on: "2026-12-21"), isAsked: true) == nil)

        let updater = HoldingPriceUpdater()
        let now = Date()
        let old = held("10", on: "2026-12-19")
        let service = CoinPrices(transport: FakePriceTransport(FakePriceTransport.json("{}")))
        updater.service = service
        #expect(updater.due([old, old], today: "2026-12-20", now: now, isAsked: false) == ["b"])
        _ = await updater.fetch(["b"], now: now)
        #expect(updater.due([old], today: "2026-12-20", now: now.addingTimeInterval(3_600), isAsked: false).isEmpty)
        #expect(updater.due([old], today: "2026-12-20", now: now.addingTimeInterval(3_600), isAsked: true) == ["b"])
        #expect(updater.due([old], today: "2026-12-20", now: now.addingTimeInterval(15_000), isAsked: false) == ["b"])
    }

    // MARK: - Scalable

    @Test("A Scalable file adds, updates and archives in one step, and one undo takes all of it back")
    func importOnce() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        var typed = Self.world()
        typed.quantity = "10"
        #expect(await store.createHolding(typed))
        let first = try ScalableFixture.read(
            items: [ScalableFixture.etf, ScalableFixture.etf(["isin": "\"US0378331005\"", "name": "\"Apple\""])],
            coins: [ScalableFixture.bitcoin]
        )
        let plan = ScalableImport(first, onto: store.holdings)
        #expect(plan.rows.count == 3)
        let before = store.holdings
        #expect(await store.importScalable(plan))
        #expect(store.presentedError == nil)
        #expect(store.holdings.map(\.details.name) == ["Apple", "Bitcoin", "MSCI World"])
        #expect(store.holdings.allSatisfy { $0.details.source == .scalable })
        #expect(store.holdings.map(\.details.coinId) == [nil, "bitcoin", nil])
        #expect(store.holdings.last?.details.quantity == "12.5")
        #expect(store.holdings.allSatisfy { $0.owners == [OwnerShare(person: "matteo", shareBp: 10_000)] })

        // The same file again has nothing to say.
        let again = ScalableImport(first, onto: store.holdings)
        #expect(again.rows.isEmpty)
        #expect(again.unchanged == 3)

        let imported = store.holdings
        await Self.undo(store, manager)
        #expect(store.presentedError == nil)
        #expect(store.holdings == before)
        await Self.redo(store, manager)
        #expect(store.presentedError == nil)
        #expect(store.holdings == imported)

        // Apple is gone from the next file, then back in the one after.
        let second = try ScalableFixture.read(items: [ScalableFixture.etf], coins: [ScalableFixture.bitcoin])
        let sale = ScalableImport(second, onto: store.holdings)
        #expect(sale.rows.map(\.change) == [.sold(imported[0])])
        #expect(await store.importScalable(sale))
        #expect(store.holdings.first?.archived == true)
        #expect(ScalableImport(second, onto: store.holdings).rows.isEmpty)
        #expect(await store.importScalable(ScalableImport(first, onto: store.holdings)))
        #expect(store.holdings == imported)
    }

    @Test("A coin typed by hand is another wallet's until the user says so; a row not ticked is not written")
    func twinsAndTicks() async throws {
        let store = try await TestStore.make()
        #expect(await store.createHolding(Self.bitcoin()))
        var plan = ScalableImport(try ScalableFixture.read(coins: [ScalableFixture.bitcoin]), onto: store.holdings)
        #expect(plan.rows.map(\.twin) == ["Bitcoin"])
        let sent = try await TestStore.outbox(store)
        plan.rows[0].isIncluded = false
        #expect(await store.importScalable(plan))
        #expect(try await TestStore.outbox(store) == sent)
        plan.rows[0].isIncluded = true
        #expect(await store.importScalable(plan))
        #expect(store.holdings.map(\.details.quantity).sorted() == ["0.25", "0.5"])
    }

    @Test("A row Scalable could not read is not one sold, an empty file sells nothing unasked, an older price is no news")
    func caution() throws {
        func held(_ date: NaiveDate) -> HoldingView {
            HoldingView(
                id: "h",
                details: HoldingDetails(
                    holdingKind: .etf, name: "World", isin: "IE00B4L5Y983", quantity: "12.5", invested: 100_500, source: .scalable
                ),
                owners: [],
                price: HoldingPrice(date: date, price: "99", source: .manual),
                value: 123_750,
                archived: false,
                createdBy: "matteo"
            )
        }
        let unread = try ScalableFixture.read(items: [ScalableFixture.etf(["quantity": "null"])])
        #expect(ScalableImport(unread, onto: [held("2026-12-14")]).rows.isEmpty)
        let empty = ScalableImport(try ScalableFixture.read(), onto: [held("2026-12-14")])
        #expect(empty.rows.map(\.isIncluded) == [false])
        let file = try ScalableFixture.read(items: [ScalableFixture.etf])
        #expect(ScalableImport(file, onto: [held("2026-12-15")]).rows.isEmpty)
        #expect(ScalableImport(file, onto: [held("2026-12-14")]).rows.count == 1)
    }
}
