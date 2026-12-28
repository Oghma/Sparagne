import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Purchases, sales and savings plans on the store
/// (`AppStore+HoldingOperations.swift`), against the in-memory core: what each
/// writes, what follows from it and its undo.
struct HoldingOperationStoreTests {
    /// Ten held for 900.00, at 100.00 each now.
    static func fund() -> HoldingDraft {
        var draft = HoldingDraft(owner: "matteo")
        draft.name = "World"
        draft.quantity = "10"
        draft.invested = "900"
        draft.price = "100"
        return draft
    }

    private final class Desk {
        let store: AppStore
        let manager: UndoManager

        init() async throws {
            store = try await TestStore.make()
            manager = try LedgerHistoryTests.attachManager(to: store)
            #expect(await store.createHolding(HoldingOperationStoreTests.fund()))
        }

        func holding() throws -> HoldingView { try #require(store.holdings.first) }
        var due: [NaiveDate] { store.holdingInstallments.first?.due ?? [] }

        /// Undo gives `before` back, redo what there is now.
        func checkUndo(to before: HoldingView, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let after = try holding()
            #expect(after != before, sourceLocation: sourceLocation)
            manager.undo()
            await store.settle()
            #expect(store.holdings == [before], sourceLocation: sourceLocation)
            manager.redo()
            await store.settle()
            #expect(store.holdings == [after], sourceLocation: sourceLocation)
            #expect(store.presentedError == nil, sourceLocation: sourceLocation)
        }
    }

    private static func buy(_ quantity: ExactDecimal, _ amount: Int64, on date: NaiveDate) -> HoldingOperation {
        HoldingOperationDraftTests.operation(.buy, quantity, on: date, amount: amount)
    }

    @Test("Purchases and sales move the quantity and the average cost, leave the Mastro alone, and each undoes")
    func operations() async throws {
        let desk = try await Desk()
        let (store, today) = (desk.store, TestDay.today)
        let opened = try desk.holding()
        #expect(await store.addHoldingOperation(Self.buy("5", 60_000, on: today), to: opened))
        let bought = try desk.holding()
        #expect((bought.quantity, bought.invested) == ("15", 150_000))
        #expect(bought.value == 150_000)
        #expect(store.wealthSummary?.household.investmentGain == 0)
        try await desk.checkUndo(to: opened)

        // Edited, then sold from; the cost goes with the part sold.
        let first = try #require(bought.operations.first)
        #expect(await store.updateHoldingOperation(first, to: Self.buy("5", 90_000, on: today), of: bought))
        try await desk.checkUndo(to: bought)
        let edited = try desk.holding()
        #expect(edited.invested == 180_000)
        let sale = HoldingOperationDraftTests.operation(.sell, "3", on: today, amount: 40_000)
        #expect(await store.addHoldingOperation(sale, to: edited))
        let sold = try desk.holding()
        #expect((sold.quantity, sold.invested, sold.realised) == ("12", 144_000, 4_000))
        try await desk.checkUndo(to: edited)

        // What was held before can be changed too, or taken away.
        #expect(await store.updateHoldingOpening(HoldingPatch(quantity: "0", invested: .some(nil)), of: sold))
        let own = try desk.holding()
        #expect((own.quantity, own.invested) == ("2", 36_000))
        try await desk.checkUndo(to: sold)

        // The purchase was sold from: it stays, and an alert says why.
        #expect(!(await store.removeHoldingOperation(first, of: own)))
        #expect(store.presentedError?.message == HoldingOperationDraftError.short(today).message)
        store.presentedError = nil
        let last = try #require(own.operations.last)
        #expect(await store.removeHoldingOperation(last, of: own))
        try await desk.checkUndo(to: own)

        #expect(store.wallets.first?.balance == 100_000)
        // Unchanged writes nothing.
        let (sent, left) = (try await TestStore.outbox(store), try desk.holding())
        #expect(await store.updateHoldingOperation(left.operations[0], to: left.operations[0].operation, of: left))
        #expect(await store.updateHoldingOpening(HoldingPatch(), of: left))
        #expect(try await TestStore.outbox(store) == sent)
    }

    /// A plan on the first of the month since three months ago: three or four
    /// installments wait, by today's day.
    private static func plan(_ desk: Desk) async throws -> HoldingPlan {
        let day = try #require(NaiveDay.components(TestDay.today)?.day)
        let start = try TestDay.fromToday(-day - 80)
        let plan = HoldingPlan(amount: 10_000, day: 1, startDate: start)
        #expect(await desk.store.setHoldingPlan(plan, of: try desk.holding()))
        return plan
    }

    @Test("A plan buys nothing by itself: its installments wait, are recorded or skipped in one go, and each undoes")
    func installments() async throws {
        let desk = try await Desk()
        let store = desk.store
        let bare = try desk.holding()
        _ = try await Self.plan(desk)
        try await desk.checkUndo(to: bare)
        let planned = try desk.holding()
        #expect(planned.quantity == "10")
        let waiting = desk.due
        #expect(waiting.count >= 3)
        #expect(store.actionableInstallmentCount == waiting.count)
        #expect(store.summaryTodo.map(\.kind) == [.dueInstallments(count: waiting.count)])

        #expect(await store.confirmInstallments(waiting.dropLast().map { ($0, Self.buy("1", 10_000, on: $0)) }, of: planned))
        #expect(desk.due == [waiting.last])
        let saved = try desk.holding()
        #expect(saved.invested == 90_000 + Int64(waiting.count - 1) * 10_000)
        #expect(saved.operations.map(\.planDate) == waiting.dropLast().map { $0 })
        try await desk.checkUndo(to: planned)

        #expect(await store.skipInstallments([try #require(waiting.last)], of: saved))
        #expect(desk.due.isEmpty && store.actionableInstallmentCount == 0)
        try await desk.checkUndo(to: saved)
        let skipped = try desk.holding()
        #expect(await store.reopenInstallment(try #require(waiting.last), of: skipped))
        #expect(desk.due == [waiting.last])
        try await desk.checkUndo(to: skipped)

        // Without the plan what it bought stays.
        let reopened = try desk.holding()
        #expect(await store.setHoldingPlan(nil, of: reopened))
        #expect(store.holdingInstallments.isEmpty)
        #expect(try desk.holding().quantity == reopened.quantity)
        try await desk.checkUndo(to: reopened)
    }

    @Test("Paused, nothing new falls due; resumed, the months meanwhile are skipped")
    func pause() async throws {
        let desk = try await Desk()
        let store = desk.store
        var plan = try await Self.plan(desk)
        let waiting = desk.due
        let planned = try desk.holding()

        #expect(await store.setHoldingPlanPaused(true, of: planned))
        #expect(desk.due == waiting.filter { $0 < TestDay.today })
        try await desk.checkUndo(to: planned)

        // Paused since before the last one but one.
        plan.pausedFrom = waiting[waiting.count - 2]
        #expect(await store.setHoldingPlan(plan, of: try desk.holding()))
        let paused = try desk.holding()
        #expect(desk.due == Array(waiting.dropLast(2)))
        #expect(await store.setHoldingPlanPaused(false, of: paused))
        let resumed = try desk.holding()
        #expect(resumed.plan?.pausedFrom == nil)
        #expect(resumed.skipped == waiting.suffix(2).filter { $0 < TestDay.today })
        #expect(desk.due == waiting.dropLast(2) + waiting.suffix(2).filter { $0 == TestDay.today })
        try await desk.checkUndo(to: paused)
    }

    @Test("A vault only read has nothing to confirm")
    func readOnly() async throws {
        let desk = try await Desk()
        _ = try await Self.plan(desk)
        desk.store.setReadOnlyVaults([try #require(desk.store.currentVault).id])
        #expect(desk.store.actionableInstallmentCount == 0)
        #expect(!(await desk.store.skipInstallments(desk.due, of: try desk.holding())))
    }
}
