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

    @Test("⌘Z after the toast writes the row again with the same fields, redo deletes it, undo brings it back once more")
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
        #expect(back.id != old.id)
        #expect(back.amount == old.amount)
        #expect(back.occurredAt == old.occurredAt)
        #expect(back.categoryId == old.categoryId)
        #expect(back.walletId == old.walletId)
        #expect(back.flowId == old.flowId)
        #expect(back.person == old.person)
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
        #expect(!manager.canUndo)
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

    @Test("A delete whose rows can no longer be written leaves no step behind once its undo is refused")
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

    @Test("Restore writes a deleted entry again; ⌘Z takes it back, and the old delete's step is gone")
    func restoreAnEntry() async throws {
        let (store, manager) = try await Self.ledger()
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "coop", amount: 5_000)
        let old = try #require(store.rows.first { $0.note == "Coop" })
        #expect(!store.canRestore(old))
        await Self.delete([old.id], in: store)

        let voided = try #require(store.rows.first { $0.id == old.id })
        #expect(voided.voided)
        #expect(store.canRestore(voided))
        let created = try #require(await store.restoreRow(old.id))
        #expect(store.presentedError == nil)
        #expect(Self.live("Coop", in: store).map(\.id) == [created])
        #expect(store.wallets.first?.balance == 95_000)
        #expect(manager.undoActionName == String(localized: "Restore Row"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.live("Coop", in: store).isEmpty)
        // Undoing the delete too would have brought the row back twice.
        #expect(!manager.canUndo)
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

        #expect(await store.restoreRow(old.id) != nil)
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
        #expect(await store.restoreRow(id) == nil)
        await Self.delete([id], in: store)

        store.setReadOnlyVaults([try #require(store.currentVault).id])
        #expect(!store.canRestore(try #require(store.rows.first { $0.id == id })))
        #expect(await store.restoreRow(id) == nil)
        #expect(store.presentedError?.code == "forbidden")
        #expect(Self.live("Coop", in: store).isEmpty)
    }

    @Test("An opening balance has no command that writes it again")
    func openingBalance() {
        let opening = TransactionView(
            id: "opening",
            kind: .income,
            occurredAt: "2026-03-01T10:00:00Z",
            amount: 100,
            categoryId: "category",
            category: "Opening",
            categoryIsSystem: true,
            note: nil,
            person: "matteo",
            createdBy: "matteo",
            voided: true,
            walletId: "wallet",
            flowId: "flow",
            fromId: nil,
            toId: nil
        )
        #expect(RowCopy.command(of: opening, author: "matteo") == nil)
    }
}
