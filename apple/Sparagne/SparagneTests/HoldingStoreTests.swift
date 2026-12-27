import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The investments on the store (`AppStore+Holdings.swift`), against the
/// in-memory core: the sheet's writes, the coins' prices and the undo of each.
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
                details: HoldingDetails(holdingKind: .crypto, name: "B", coinId: "b", quantity: "2"),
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
}
