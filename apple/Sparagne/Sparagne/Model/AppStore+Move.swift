import Foundation
import SparagneCore

/// "Move between flows" and "Move between wallets", the Riparto tab's one-off sheet (`MoveSheet`).
extension AppStore {
    /// How long the toast after a move offers to undo it.
    static let moveUndoWindow: Duration = .seconds(8)

    /// The active flows or wallets a move of `side` goes between, in the
    /// pickers' order.
    func moveTargets(_ side: TargetKind) -> [MoveTarget] {
        switch side {
        case .flow: flows.map(MoveTarget.init)
        case .wallet: wallets.map(MoveTarget.init)
        }
    }

    /// What every flow, or every wallet by `side`, holds at the end of `day`
    /// and how low and how high it goes from then on, by id: the figures a
    /// move dated that day is checked against (`MoveBalance`). `nil` when
    /// the core cannot say, with its error on the alert.
    func moveBalances(_ side: TargetKind, on day: NaiveDate, calendar: Calendar = .current) async -> [Uuid: MoveBalance]? {
        guard let vault = currentVault,
              let start = CoreDate.localDay(day, timeZone: calendar.timeZone),
              let end = calendar.date(byAdding: .day, value: 1, to: start)
        else { return nil }
        do {
            let from = CoreDate.utcString(end)
            let ranges = try await core.read { try $0.balanceRanges(vaultId: vault.id, from: from, target: side) }
            return Dictionary(
                ranges.map { ($0.targetId, MoveBalance($0, timeZone: calendar.timeZone)) },
                uniquingKeysWith: { first, _ in first }
            )
        } catch {
            report(error)
            return nil
        }
    }

    /// Every line of `draft` as a transfer out of its source, in one batch,
    /// so either every flow or wallet gets its amount or none does, on this
    /// Mac: on a shared vault the server still judges each transfer on its
    /// own, and one it refuses comes back among the refused changes. Checked
    /// again here against the targets as they are now and as they were from
    /// the draft's day on, since a sync may have changed a balance since the
    /// sheet last drew. Dated on the draft's day at the time of the click, as
    /// a row moved to another day keeps its time. One step of Edit ▸ Undo,
    /// offered by a toast too: every transfer is deleted, or none.
    ///
    /// Says whether it went through, for the sheet to close; a refusal is
    /// already on the alert. A vault that is only read is refused before the
    /// core is asked anything.
    func move(_ draft: MoveDraft, now: Date = Date()) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly(),
              let balances = await moveBalances(draft.side, on: draft.day)
        else { return false }
        let occurredAt = Self.stamp(day: CoreDate.localDay(draft.day) ?? now, likeTimeOf: now)
        let targets = moveTargets(draft.side)
        let commands = draft.commands(targets: targets, currency: currency, balances: balances, occurredAt: occurredAt)
        guard let ids = await addTransfers(commands, in: vault.id) else { return false }
        recordMove(commands, ids: ids, vaultId: vault.id)
        moveUndo = MoveUndo(
            vaultId: vault.id,
            ids: ids,
            total: draft.check(targets: targets, currency: currency, balances: balances).total,
            startedAt: Date(),
            duration: Self.moveUndoWindow
        )
        return true
    }

    /// Undo on the toast: what ⌘Z does to the move, wherever its step is on
    /// the stack by now.
    func undoMove() async {
        // A delete still on its own toast may name one of the transfers.
        await flushPendingUndo()
        guard let undo = moveUndo else { return }
        moveUndo = nil
        // Before the write, so ⌘Z pressed meanwhile does not delete them twice.
        history.forget(rows: undo.ids)
        await apply(undo.ids.map { .voidTransaction(transactionId: $0) }, in: undo.vaultId)
    }

    /// The toast's window elapsed.
    func dismissMoveUndo(_ id: UUID) {
        if moveUndo?.id == id { moveUndo = nil }
    }

    /// Transfers of a move were deleted, one or all: the toast can no longer
    /// take the whole of it back.
    func forgetMoveUndo(rows: Set<Uuid>) {
        if let undo = moveUndo, !undo.ids.isDisjoint(with: rows) { moveUndo = nil }
    }

    /// The transfers of one move as one batch, under ids minted for them;
    /// `nil` when nothing was written.
    private func addTransfers(_ commands: [Command], in vaultId: Uuid) async -> Set<Uuid>? {
        var envelopes: [CommandEnvelope] = []
        for command in commands {
            envelopes.append(await core.envelope(vaultId: vaultId, command))
        }
        return await apply(envelopes: envelopes, in: vaultId) ? Set(envelopes.map(\.id)) : nil
    }

    /// One step for the whole move: undo deletes its transfers together, redo
    /// writes them again under new ids, which the step follows. Refused (one
    /// deleted on another Mac, a cap reached since), the step goes: neither
    /// half of it could go through later.
    private func recordMove(_ commands: [Command], ids: Set<Uuid>, vaultId: Uuid) {
        history.record(rows: ids) { target in
            LedgerStep(
                name: String(localized: "Move Money"),
                undo: { [weak self] in
                    guard let self else { return }
                    forgetMoveUndo(rows: target.rows)
                    guard await apply(target.rows.map { .voidTransaction(transactionId: $0) }, in: vaultId) else {
                        history.forget(rows: target.rows)
                        return
                    }
                },
                redo: { [weak self] in
                    guard let self else { return }
                    if let ids = await addTransfers(commands, in: vaultId) {
                        target.rows = ids
                    } else {
                        history.forget(rows: target.rows)
                    }
                }
            )
        }
    }
}

/// A move just went through: what its toast says, and the transfers its Undo deletes.
struct MoveUndo: Identifiable, Equatable, Sendable, UndoCountdown {
    let id = UUID()
    let vaultId: Uuid
    let ids: Set<Uuid>
    /// What left the source, in minor units.
    let total: Int64
    let startedAt: Date
    let duration: Duration
}
