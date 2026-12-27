import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Deleted rows coming back once their delete was written: the grid's Restore
/// and Edit ▸ Undo after the toast (`AppStore+Restore.swift`), against the
/// in-memory core.
struct RestoreTests {
    /// Vault `Casa`, wallet `Conto` at 1.000,00, the deleted rows shown, and
    /// an undo manager attached to an empty history.
    private static func ledger() async throws -> (store: AppStore, manager: UndoManager) {
        let store = try await TestStore.make(undoWindow: .seconds(60))
        store.showVoided = true
        store.showTransfers = true
        await store.settle()
        return (store, try LedgerHistoryTests.attachManager(to: store))
    }

    private static func live(_ note: String, in store: AppStore) -> [TransactionView] {
        store.transactions.filter { $0.note == note && !$0.voided }
    }

    private static func delete(_ ids: [Uuid], in store: AppStore) async {
        await store.void(transactionIds: ids)
        await store.flushPendingUndo()
    }

    // MARK: - ⌘Z after the toast

    @Test("⌘Z after the toast brings back the very same row, redo deletes it, undo brings it back once more")
    func undoAfterTheToast() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "coop", amount: 5_000)
        let old = try #require(Self.live("Coop", in: store).first)

        await Self.delete([old.id], in: store)
        #expect(Self.live("Coop", in: store).isEmpty)
        #expect(store.wallets.first?.balance == 100_000)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        let back = try #require(Self.live("Coop", in: store).first)
        #expect(back == old)
        #expect(store.transactions.count { $0.note == "Coop" } == 1)
        #expect(store.wallets.first?.balance == 95_000)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        // At once, with no toast to wait out.
        #expect(store.pendingUndo == nil)
        #expect(Self.live("Coop", in: store).isEmpty)

        manager.undo()
        await store.settle()
        #expect(Self.live("Coop", in: store).count == 1)
        #expect(store.wallets.first?.balance == 95_000)
    }

    @Test("Several rows deleted together come back together, in one step")
    func bulkDelete() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "pane", amount: 100)
        await store.addRow(day: Date(), flowId: nil, category: nil, note: "latte", amount: 200)
        await Self.delete(store.rows.map(\.id), in: store)
        #expect(manager.undoActionName == String(localized: "Delete Transactions"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Pane", in: store).count == 1)
        let milk = try #require(Self.live("Latte", in: store).first)
        #expect(milk.categoryIsSystem)
        // The steps under the delete hold again.
        #expect(manager.undoActionName == String(localized: "Add Row"))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Latte", in: store).isEmpty)
    }

    @Test("⌘Z on a delete brings back only the rows still deleted")
    func bulkDeleteWithOneRestored() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "pane", amount: 100)
        await store.addRow(day: Date(), flowId: nil, category: nil, note: "latte", amount: 200)
        let bread = try #require(Self.live("Pane", in: store).first).id
        await Self.delete(store.rows.map(\.id), in: store)
        let vault = try #require(store.currentVault)
        #expect(await store.restore([bread], in: vault.id))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Pane", in: store).map(\.id) == [bread])
        #expect(Self.live("Latte", in: store).count == 1)
        #expect(store.wallets.first?.balance == 99_700)
    }

    @Test("A row added while the toast is up stays the first to be undone, the delete under it")
    func keepsItsPlace() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "pane", amount: 100)
        await store.void(transactionId: try #require(store.rows.first).id)
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "latte", amount: 200)
        await store.flushPendingUndo()
        #expect(manager.undoActionName == String(localized: "Add Row"))

        manager.undo()
        await store.settle()
        #expect(Self.live("Latte", in: store).isEmpty)
        #expect(manager.undoActionName == String(localized: "Delete Transactions"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Pane", in: store).count == 1)
    }

    @Test("A delete whose rows can no longer come back leaves no step behind once its undo is refused")
    func refusedUndo() async throws {
        let (store, manager) = try await Self.ledger()
        let vault = try #require(store.currentVault)
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let cash = try TestStore.wallet("Contanti", in: store)
        let entry = Entry(amount: 300, walletId: cash.id, flowId: nil, category: "Spesa", note: "Mercato", occurredAt: CoreDate.offset(Date()))
        #expect(await store.apply([.income(entry)], in: vault.id))
        store.direction = .income
        await store.settle()
        await Self.delete([try #require(Self.live("Mercato", in: store).first).id], in: store)
        #expect(await store.apply([.archiveWallet(walletId: cash.id)], in: vault.id))

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        #expect(Self.live("Mercato", in: store).isEmpty)
        #expect(!manager.canRedo)
    }

    // MARK: - Restore

    @Test("Restore brings the deleted row back; ⌘Z deletes it again, and once more undoes the old delete")
    func restoreAnEntry() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "coop", amount: 5_000)
        let old = try #require(store.rows.first { $0.note == "Coop" })
        #expect(!store.canRestore(old))
        await Self.delete([old.id], in: store)

        let voided = try #require(store.rows.first { $0.id == old.id })
        #expect(voided.voided)
        #expect(store.canRestore(voided))
        #expect(await store.restoreRow(old.id))
        #expect(store.presentedError == nil)
        #expect(Self.live("Coop", in: store).map(\.id) == [old.id])
        #expect(store.wallets.first?.balance == 95_000)
        #expect(manager.undoActionName == String(localized: "Restore Row"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Coop", in: store).isEmpty)
        #expect(manager.undoActionName == String(localized: "Delete Transactions"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Coop", in: store).map(\.id) == [old.id])
    }

    @Test("A deleted transfer comes back with its two ends")
    func restoreATransfer() async throws {
        let (store, _) = try await Self.ledger()
        let vault = try #require(store.currentVault)
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let conto = try TestStore.wallet("Conto", in: store).id
        let cash = try TestStore.wallet("Contanti", in: store).id
        let command = Command.transferWallet(amount: 2_500, fromWalletId: conto, toWalletId: cash, note: "Prelievo", occurredAt: CoreDate.offset(Date()))
        #expect(await store.apply([command], in: vault.id))
        let old = try #require(Self.live("Prelievo", in: store).first)
        await Self.delete([old.id], in: store)
        #expect(try TestStore.wallet("Contanti", in: store).balance == 0)

        #expect(await store.restoreRow(old.id))
        #expect(store.presentedError == nil)
        let back = try #require(Self.live("Prelievo", in: store).first)
        #expect(back.fromId == conto)
        #expect(back.toId == cash)
        #expect(try TestStore.wallet("Contanti", in: store).balance == 2_500)
    }

    @Test("Neither a live row nor one in a read-only vault can be restored")
    func notRestorable() async throws {
        let (store, _) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "coop", amount: 5_000)
        let id = try #require(store.rows.first { $0.note == "Coop" }).id
        #expect(await !store.restoreRow(id))
        await Self.delete([id], in: store)

        store.setReadOnlyVaults([try #require(store.currentVault).id])
        #expect(!store.canRestore(try #require(store.rows.first { $0.id == id })))
        #expect(await !store.restoreRow(id))
        #expect(store.presentedError?.code == "forbidden")
        #expect(Self.live("Coop", in: store).isEmpty)
    }

    @Test("A deleted opening balance comes back")
    func openingBalance() async throws {
        let (store, _) = try await Self.ledger()
        store.direction = .income
        await store.settle()
        let opening = try #require(store.transactions.first)
        #expect(TransactionRow.isOpening(opening.category, isSystem: opening.categoryIsSystem))
        await Self.delete([opening.id], in: store)
        #expect(store.wallets.first?.balance == 0)

        #expect(await store.restoreRow(opening.id))
        #expect(store.presentedError == nil)
        #expect(store.wallets.first?.balance == 100_000)
    }

    @Test("A restored installment is counted by its loan again")
    func installment() async throws {
        let (store, _) = try await Self.ledger()
        let start = try TestDay.fromToday(0)
        let day = try #require(NaiveDay.components(start)).day
        let template = try #require(await store.createRecurring(
            kind: .expense, amount: 20_000, walletId: nil, flowId: nil, category: "Prestito", note: "Cucina",
            schedule: Schedule(frequency: .monthly(day: UInt8(day)), interval: 1, startDate: start, endDate: nil),
            owner: "matteo"
        ))
        let terms = LoanTerms(
            principal: 1_000_000, annualRatePpm: 75_000, months: 60, firstDue: start,
            installment: .computed, upfrontFees: 0, installmentFee: 0
        )
        #expect(await store.createLoan(
            name: "Cucina", note: nil, terms: terms,
            payment: .link([LoanPayer(recurringId: template, part: .rest)])
        ))
        await store.executeRecurring(template, periodDate: start)
        await store.settle()
        let counted = { store.loanOverview.first?.payers.first?.registeredCount }
        #expect(counted() == 1)

        let row = try #require(Self.live("Cucina", in: store).first)
        await Self.delete([row.id], in: store)
        #expect(counted() == 0)
        #expect(await store.restoreRow(row.id))
        #expect(counted() == 1)
    }
}
