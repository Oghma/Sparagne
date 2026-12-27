import Foundation
import SparagneCore

/// Bringing back deleted rows: the grid's Restore, and Edit ▸ Undo once a delete was written.
extension AppStore {
    /// Whether Restore is offered on `row`: a deleted one, in a vault that
    /// may be written. The core may still refuse it (a wallet archived since,
    /// a cap).
    func canRestore(_ row: TransactionRow) -> Bool {
        canWrite && row.voided
    }

    /// Brings the deleted row with `rowId` back, as one undo step. Says
    /// whether it did, with the alert up for a refusal.
    @discardableResult
    func restoreRow(_ rowId: Uuid) async -> Bool {
        guard let vault = currentVault else { return false }
        await flushPendingUndo()
        guard transactions.contains(where: { $0.id == rowId && $0.voided }),
              await restore([rowId], in: vault.id)
        else { return false }
        recordAddedRow(id: rowId, vaultId: vault.id, name: String(localized: "Restore Row"))
        return true
    }

    /// The delete of `pending` has just been written: `waiting`, the step ⌘Z
    /// cancelled it with, now brings the rows back together, from the place
    /// it has on the stack, and redo deletes them at once, with no toast.
    /// Refused, the step goes: the other half of it could not go through.
    /// Nothing is offered when the rows' vault is not the one on screen, whose
    /// steps these are.
    func recordDeletion(_ pending: PendingUndo, waiting: LedgerHistory.PendingVoid?) {
        let (ids, vaultId) = (pending.ids, pending.vaultId)
        guard vaultId == currentVault?.id else {
            history.drop(waiting)
            return
        }
        history.voidWritten(waiting, rows: Set(ids)) { target in
            LedgerStep(
                name: String(localized: "Delete Transactions"),
                undo: { [weak self] in
                    guard let self, !(await restore(ids, in: vaultId)) else { return }
                    history.drop(target)
                },
                redo: { [weak self] in
                    guard let self, !(await apply(ids.map { .voidTransaction(transactionId: $0) }, in: vaultId)) else { return }
                    history.drop(target)
                }
            )
        }
    }
}
