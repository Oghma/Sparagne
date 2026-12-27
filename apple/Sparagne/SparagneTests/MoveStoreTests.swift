import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// "Move between flows" and between wallets on the store
/// (`AppStore+Move.swift`), against the in-memory core: the lines go as
/// transfers in one batch, and a draft the check stops sends nothing. Every assertion reads the core's own
/// answer after the command.
struct MoveStoreTests {
    /// Vault `Casa`, wallet `Conto` opened with 1.000,00 in Unallocated,
    /// envelopes `Affitto` with no cap and `Vacanze` capped at 500,00 on its
    /// balance. Transfers shown, so the month's list has them.
    private static func vault() async throws -> AppStore {
        let store = try await TestStore.make()
        await store.createEnvelope(name: "Affitto", mode: .unlimited, allowNegative: false, openingAllocation: 0)
        await store.createEnvelope(name: "Vacanze", mode: .netCapped(cap: 50_000), allowNegative: false, openingAllocation: 0)
        store.showTransfers = true
        await store.reload()
        #expect(store.presentedError == nil)
        return store
    }

    private static func draft(_ store: AppStore, _ lines: [(String, String)]) throws -> MoveDraft {
        var draft = MoveDraft(sourceId: try TestStore.unallocated(in: store).id, day: CoreDate.day(Date()))
        for (name, amount) in lines {
            let id = try TestStore.flow(name, in: store).id
            draft.add(id)
            draft.setAmount(amount, for: id)
        }
        return draft
    }

    private static func transfers(_ store: AppStore) -> [TransactionView] {
        store.transactions.filter { $0.kind == .transferFlow && !$0.voided }
    }

    @Test("Two lines go as two transfers out of Unallocated, with the note, on the day chosen")
    func moves() async throws {
        let store = try await Self.vault()
        var draft = try Self.draft(store, [("Affitto", "300"), ("Vacanze", "200,50")])
        draft.note = "riparto straordinario"
        let rent = try TestStore.flow("Affitto", in: store).id
        let holiday = try TestStore.flow("Vacanze", in: store).id
        let source = try TestStore.unallocated(in: store).id

        #expect(await store.move(draft))
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Affitto", in: store).balance == 30_000)
        #expect(try TestStore.flow("Vacanze", in: store).balance == 20_050)
        #expect(try TestStore.unallocated(in: store).balance == 100_000 - 50_050)

        let transfers = Self.transfers(store)
        #expect(transfers.count == 2)
        #expect(Set(transfers.compactMap(\.toId)) == [rent, holiday])
        #expect(transfers.allSatisfy { $0.fromId == source })
        #expect(transfers.allSatisfy { $0.note == "Riparto straordinario" })
        #expect(transfers.allSatisfy { $0.occurredAt.hasPrefix(draft.day) })
        #expect(store.savedAt != nil)
    }

    @Test("A line over its cap sends nothing, not even the lines that fit")
    func overCapSendsNothing() async throws {
        let store = try await Self.vault()
        let draft = try Self.draft(store, [("Affitto", "300"), ("Vacanze", "600")])

        #expect(!(await store.move(draft)))
        // Stopped by the check: the core never saw it, so no alert.
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Affitto", in: store).balance == 0)
        #expect(try TestStore.flow("Vacanze", in: store).balance == 0)
        #expect(try TestStore.unallocated(in: store).balance == 100_000)
        #expect(Self.transfers(store).isEmpty)
    }

    @Test("Checked again on the envelopes as they are now: room taken since the draft was made stops it")
    func checkedAgain() async throws {
        let store = try await Self.vault()
        let draft = try Self.draft(store, [("Vacanze", "400")])
        #expect(draft.check(targets: store.moveTargets(.flow), currency: store.currency).canMove)

        // Elsewhere, Vacanze gets 200,00 meanwhile: 400,00 more no longer fits.
        var first = try Self.draft(store, [("Vacanze", "200")])
        first.note = "prima"
        #expect(await store.move(first))

        #expect(!(await store.move(draft)))
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Vacanze", in: store).balance == 20_000)
        #expect(Self.transfers(store).count == 1)
    }

    @Test("A cap on the income counts what came in: the room the sheet shows is the core's")
    func incomeCap() async throws {
        let store = try await Self.vault()
        await store.createEnvelope(name: "Auto", mode: .incomeCapped(cap: 30_000), allowNegative: false, openingAllocation: 0)
        #expect(await store.move(try Self.draft(store, [("Auto", "200")])))

        let auto = try TestStore.flow("Auto", in: store)
        #expect(auto.incomeTotal == 20_000)
        #expect(MoveCheck.headroom(MoveTarget(auto)) == 10_000)

        // What fits by the sheet's count goes through; one cent more does not
        // even leave it.
        let over = try Self.draft(store, [("Auto", "100,01")])
        #expect(over.check(targets: store.moveTargets(.flow), currency: store.currency).rows[0].issue == .overCap(excess: 1))
        #expect(!(await store.move(over)))
        #expect(await store.move(try Self.draft(store, [("Auto", "100")])))
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Auto", in: store).incomeTotal == 30_000)
    }

    @Test("A past day reads what the envelopes held then: money that came in later is not there to move")
    func pastDay() async throws {
        let store = try await Self.vault()
        #expect(await store.move(try Self.draft(store, [("Affitto", "300")])))
        let rent = try TestStore.flow("Affitto", in: store).id
        let unallocated = try TestStore.unallocated(in: store).id
        let today = CoreDate.day(Date())
        let tenDaysAgo = CoreDate.day(Date().addingTimeInterval(-10 * 86_400))

        let then = try #require(await store.moveBalances(.flow, on: tenDaysAgo))
        // The opening balance and the 300,00 came today: then, nothing.
        #expect(then[unallocated]?.balance == 0)
        #expect(then[unallocated]?.low == 0)
        #expect(then[unallocated]?.lowOn == nil)
        #expect(then[rent]?.balance == 0)
        let now = try #require(await store.moveBalances(.flow, on: today))
        #expect(now[unallocated]?.balance == 70_000)
        #expect(now[rent]?.balance == 30_000)

        // Affitto may not go below zero, and ten days ago it held nothing.
        var back = MoveDraft(sourceId: rent, day: tenDaysAgo)
        back.add(unallocated)
        back.setAmount("100", for: unallocated)
        #expect(back.check(targets: store.moveTargets(.flow), currency: store.currency, balances: then).blocker == .sourceShort(shortfall: 10_000))
        #expect(!(await store.move(back)))
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Affitto", in: store).balance == 30_000)

        // Unallocated may: dated ten days ago it is only pointed out, and goes.
        var early = MoveDraft(sourceId: unallocated, day: tenDaysAgo)
        early.add(rent)
        early.setAmount("50", for: rent)
        #expect(early.check(targets: store.moveTargets(.flow), currency: store.currency, balances: then).sourceState == .belowZero(shortfall: 5_000))
        #expect(await store.move(early))
        #expect(try TestStore.flow("Affitto", in: store).balance == 35_000)
    }

    @Test("Money moves back into Unallocated from another envelope too")
    func fromAnEnvelope() async throws {
        let store = try await Self.vault()
        #expect(await store.move(try Self.draft(store, [("Affitto", "300")])))

        var back = MoveDraft(sourceId: try TestStore.flow("Affitto", in: store).id, day: CoreDate.day(Date()))
        let unallocated = try TestStore.unallocated(in: store).id
        back.add(unallocated)
        back.setAmount("100", for: unallocated)
        #expect(await store.move(back))
        #expect(try TestStore.flow("Affitto", in: store).balance == 20_000)
        #expect(try TestStore.unallocated(in: store).balance == 80_000)
    }

    @Test("Between wallets the lines go as wallet transfers and the flows stay as they are")
    func betweenWallets() async throws {
        let store = try await Self.vault()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let conto = try TestStore.wallet("Conto", in: store).id
        let cash = try TestStore.wallet("Contanti", in: store).id
        let today = CoreDate.day(Date())
        var draft = MoveDraft(side: .wallet, sourceId: conto, day: today)
        draft.add(cash)
        draft.setAmount("250", for: cash)

        let balances = try #require(await store.moveBalances(.wallet, on: today))
        #expect(balances[conto]?.balance == 100_000)
        #expect(balances[cash]?.balance == 0)
        #expect(await store.move(draft))
        #expect(store.presentedError == nil)
        #expect(store.wallets.first { $0.id == conto }?.balance == 75_000)
        #expect(store.wallets.first { $0.id == cash }?.balance == 25_000)
        #expect(try TestStore.unallocated(in: store).balance == 100_000)
        #expect(Self.transfers(store).isEmpty)
        #expect(store.transactions.filter { $0.kind == .transferWallet && !$0.voided }.map(\.toId) == [cash])
    }

    // MARK: - Undo

    @Test("A move is one step: ⌘Z deletes every transfer, redo brings the same ones back, and undo deletes them once more")
    func undoRedoAMove() async throws {
        let store = try await Self.vault()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.move(try Self.draft(store, [("Affitto", "300"), ("Vacanze", "200,50")])))
        #expect(manager.undoActionName == String(localized: "Move Money"))
        let first = Set(Self.transfers(store).map(\.id))
        #expect(store.moveUndo?.ids == first)
        #expect(store.moveUndo?.total == 50_050)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.transfers(store).isEmpty)
        #expect(try TestStore.unallocated(in: store).balance == 100_000)
        // The toast has nothing left to take back.
        #expect(store.moveUndo == nil)
        #expect(!manager.canUndo)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.transfers(store).count == 2)
        #expect(first == Set(Self.transfers(store).map(\.id)))
        #expect(try TestStore.flow("Affitto", in: store).balance == 30_000)
        #expect(try TestStore.flow("Vacanze", in: store).balance == 20_050)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.transfers(store).isEmpty)
        #expect(try TestStore.unallocated(in: store).balance == 100_000)
    }

    @Test("The toast's Undo deletes the whole move and leaves ⌘Z nothing to do twice")
    func toastUndo() async throws {
        let store = try await Self.vault()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.move(try Self.draft(store, [("Affitto", "300"), ("Vacanze", "200")])))

        await store.undoMove()
        #expect(store.presentedError == nil)
        #expect(store.moveUndo == nil)
        #expect(Self.transfers(store).isEmpty)
        #expect(try TestStore.unallocated(in: store).balance == 100_000)
        #expect(!manager.canUndo)
    }

    @Test("A transfer of the move deleted on its own takes the toast with it, and undoes in turn")
    func oneTransferDeleted() async throws {
        let store = try await Self.vault()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.move(try Self.draft(store, [("Affitto", "300"), ("Vacanze", "200")])))
        let rent = try TestStore.flow("Affitto", in: store).id
        let transfer = try #require(Self.transfers(store).first { $0.toId == rent })

        await store.void(transactionId: transfer.id)
        await store.flushPendingUndo()
        #expect(store.moveUndo == nil)
        #expect(manager.undoActionName == String(localized: "Delete Transactions"))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try TestStore.flow("Affitto", in: store).balance == 30_000)

        // The move under it is whole again.
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.transfers(store).isEmpty)
    }

    @Test("An undo refused, a transfer deleted elsewhere meanwhile, changes nothing and leaves no redo")
    func undoRefused() async throws {
        let store = try await Self.vault()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let vault = try #require(store.currentVault)
        #expect(await store.move(try Self.draft(store, [("Affitto", "300"), ("Vacanze", "200")])))
        let rent = try TestStore.flow("Affitto", in: store).id
        let transfer = try #require(Self.transfers(store).first { $0.toId == rent })
        try await store.core.execute(vaultId: vault.id, .voidTransaction(transactionId: transfer.id))

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        await store.reload()
        #expect(try TestStore.flow("Vacanze", in: store).balance == 20_000)
        #expect(!manager.canRedo)
    }
}
