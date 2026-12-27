import Foundation
import SparagneCore

/// Bringing back deleted rows: the grid's Restore, and Edit ▸ Undo once a delete was written.
extension AppStore {
    // The core has no un-void: a deleted row comes back as a new row with the same fields,
    // under a new id, and the deleted one stays in the history, struck through. What was
    // tied to the old id (a recurring period, a statement import) does not follow it; for a
    // loan's installment, `noticeRestoredInstallments` says so.

    /// Whether Restore is offered on `row`: a deleted one the core would take
    /// again (`RowCopy`), in a vault that may be written.
    func canRestore(_ row: TransactionRow) -> Bool {
        guard canWrite, row.voided, let view = transactions.first(where: { $0.id == row.id }) else { return false }
        return RowCopy.command(of: view, author: currentAuthor) != nil
    }

    /// Writes the deleted row with `rowId` again, as one undo step. Returns
    /// the new row's id; `nil` when nothing was written, with the alert up for
    /// a refusal (a wallet archived since, a cap).
    @discardableResult
    func restoreRow(_ rowId: Uuid) async -> Uuid? {
        guard let vault = currentVault, !refusedAsReadOnly() else { return nil }
        await flushPendingUndo()
        guard let view = transactions.first(where: { $0.id == rowId }), view.voided,
              let command = RowCopy.command(of: view, author: currentAuthor),
              let created = await applyMinted(command, in: vault.id)
        else { return nil }
        // The delete's own step would bring the row back a second time.
        history.forget(rows: [rowId])
        recordAddedRow(command, id: created, vaultId: vault.id, name: String(localized: "Restore Row"))
        await noticeRestoredInstallments([rowId], as: [created], in: vault.id)
        return created
    }

    /// The delete of `pending` has just been written: `waiting`, the step ⌘Z
    /// cancelled it with, now brings the rows back, from the place it has on
    /// the stack. Nothing is offered when a row cannot be written again as it
    /// was, or when its vault is not the one on screen, whose steps these are.
    func recordDeletion(_ pending: PendingUndo, waiting: LedgerHistory.PendingVoid?) async {
        guard pending.vaultId == currentVault?.id, let deleted = await deletedRows(pending.ids, in: pending.vaultId, span: pending.span)
        else {
            history.drop(waiting)
            return
        }
        let trail = DeletedRows(deleted, span: pending.span)
        history.voidWritten(waiting, rows: Set(pending.ids)) { target in
            LedgerStep(
                name: String(localized: "Delete Transactions"),
                undo: { [weak self] in await self?.bringBack(trail, of: pending.ids, target: target, in: pending.vaultId) },
                redo: { [weak self] in await self?.deleteAgain(trail, target: target, in: pending.vaultId) }
            )
        }
    }

    /// Undo: every row again, in one batch, each under a new id the step
    /// follows. Refused, the step goes: redoing it would delete rows that are
    /// deleted already. Restore still takes them one at a time. `deleted` are
    /// the rows' first ids, which a recurring period still names.
    private func bringBack(_ trail: DeletedRows, of deleted: [Uuid], target: LedgerHistory.Target, in vaultId: Uuid) async {
        var envelopes: [CommandEnvelope] = []
        for command in trail.commands {
            envelopes.append(await core.envelope(vaultId: vaultId, command))
        }
        guard await apply(envelopes: envelopes, in: vaultId) else {
            history.forget(rows: target.rows)
            return
        }
        trail.ids = envelopes.map(\.id)
        target.rows = Set(trail.ids)
        await noticeRestoredInstallments(Set(deleted), as: target.rows, in: vaultId)
    }

    /// Redo: the rows deleted at once, with no toast, and read again, since a
    /// sync may have changed them after they came back.
    private func deleteAgain(_ trail: DeletedRows, target: LedgerHistory.Target, in vaultId: Uuid) async {
        guard await apply(trail.ids.map { .voidTransaction(transactionId: $0) }, in: vaultId),
              let deleted = await deletedRows(trail.ids, in: vaultId, span: trail.span)
        else {
            history.forget(rows: target.rows)
            return
        }
        trail.commands = deleted
        forgetRestoredInstallment(of: Set(trail.ids))
    }

    /// The commands that write the rows of `ids` again, in that order, read
    /// from the core now that they are deleted and can no longer change.
    /// `span` is when they happened, `nil` to look through the whole vault.
    /// `nil` unless every one is there and may be written again.
    private func deletedRows(_ ids: [Uuid], in vaultId: Uuid, span: DateInterval?) async -> [Command]? {
        let filter = TransactionFilter(
            from: span.map { CoreDate.utcString($0.start) },
            to: span.map { CoreDate.utcString($0.end.addingTimeInterval(1)) },
            includeVoided: true,
            includeTransfers: true
        )
        let wanted = Set(ids)
        let found = await quietly("the deleted rows") {
            var views: [Uuid: TransactionView] = [:]
            var cursor: String?
            repeat {
                let page = try await core.read { [cursor, limit = Self.pageSize] in
                    try $0.listTransactions(vaultId: vaultId, filter: filter, limit: limit, cursor: cursor)
                }
                for view in page.items where wanted.contains(view.id) { views[view.id] = view }
                cursor = page.nextCursor
            } while cursor != nil && views.count < wanted.count
            return views
        }
        guard let found else { return nil }
        let commands = ids.compactMap { id in
            found[id].flatMap { $0.voided ? RowCopy.command(of: $0, author: currentAuthor) : nil }
        }
        return commands.count == ids.count ? commands : nil
    }
}

/// The rows of one delete, as its undo and redo move them from id to id.
private final class DeletedRows {
    /// What writes them again.
    var commands: [Command]
    /// The ids they were last brought back under; none before the first undo.
    var ids: [Uuid] = []
    let span: DateInterval?

    init(_ commands: [Command], span: DateInterval?) {
        self.commands = commands
        self.span = span
    }
}
