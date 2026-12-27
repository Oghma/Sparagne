import Foundation
import SparagneCore

/// Edit ▸ Undo for what is not a ledger row: loans, homes, investments and a template's kind change.
extension AppStore {
    // These steps put back several things at once (a loan, its home, its payers' templates),
    // some of which other screens change with no step of their own. So each step remembers
    // what its last write left, and runs only while the core still holds exactly that:
    // otherwise it says so, writes nothing and goes.

    /// Records a write that has just gone through: undo sends `undo` and redo
    /// `redo`, each as one batch. `read` gives what the step is about, as the
    /// core holds it now; without it, nothing is recorded.
    ///
    /// Everything is named by its first id (`RenamedIds`): what a write makes
    /// again takes a new one, which the steps still on the stack follow.
    func recordGuarded<State: Equatable & Sendable>(
        _ name: String,
        rows: Set<Uuid>,
        in vaultId: Uuid,
        undo: [UndoableWrite],
        redo: [UndoableWrite],
        reading read: @escaping @MainActor @Sendable () async -> State?
    ) async {
        guard let left = await read() else {
            history.forget(rows: rows)
            return
        }
        let trail = StateTrail(left)
        history.record(rows: rows) { _ in
            LedgerStep(
                name: name,
                undo: { [weak self] in await self?.replay(undo, on: trail, rows: rows, in: vaultId, reading: read) },
                redo: { [weak self] in await self?.replay(redo, on: trail, rows: rows, in: vaultId, reading: read) }
            )
        }
    }

    private func replay<State: Equatable & Sendable>(
        _ writes: [UndoableWrite],
        on trail: StateTrail<State>,
        rows: Set<Uuid>,
        in vaultId: Uuid,
        reading read: @MainActor @Sendable () async -> State?
    ) async {
        let current = await read()
        guard current == trail.left else {
            history.forget(rows: rows)
            presentedError = AppError(
                code: "invalid_command",
                message: String(localized: "What this step is about was changed again, on this Mac or another. Undoing or redoing it now would undo that too."),
                headline: String(localized: "Nothing was changed")
            )
            return
        }
        let before = history.renamed
        var renamed = before
        var envelopes: [CommandEnvelope] = []
        for write in writes {
            let envelope = await core.envelope(vaultId: vaultId, write.command.naming(renamed.current))
            if let id = write.makes { renamed.rename(id, to: envelope.id) }
            envelopes.append(envelope)
        }
        // Before the write, whose reload already shows the new ids.
        history.renamed = renamed
        guard await apply(envelopes: envelopes, in: vaultId) else {
            history.renamed = before
            history.forget(rows: rows)
            return
        }
        guard let left = await read() else {
            history.forget(rows: rows)
            return
        }
        trail.left = left
    }

    // MARK: - Loans and homes

    /// `envelopes` applied as one batch and recorded as the step `name`, when
    /// what they change can be put back exactly (`WealthState.inverse`).
    /// When it cannot, the write leaves no step and the earlier ones about the
    /// same loans and homes go: they would find them changed. Says whether it
    /// went through; a refusal is on the alert.
    @discardableResult
    func applyUndoable(_ envelopes: [CommandEnvelope], named name: String, in vaultId: Uuid) async -> Bool {
        let renamed = history.renamed
        let writes = envelopes.map { UndoableWrite($0.command.naming(renamed.original), id: $0.id) }
        let ids = WealthIds(writes, loans: loans.map { $0.naming(renamed.original) })
        let undo = await wealthState(ids, in: vaultId)?.inverse(of: writes)
        guard await apply(envelopes: envelopes, in: vaultId) else { return false }
        guard let undo else {
            history.forget(rows: ids.all)
            return true
        }
        await recordGuarded(name, rows: ids.all, in: vaultId, undo: undo, redo: writes.map(\.again)) { [weak self] in
            await self?.wealthState(ids, in: vaultId)
        }
        return true
    }

    private func wealthState(_ ids: WealthIds, in vaultId: Uuid) async -> WealthState? {
        let renamed = history.renamed
        return await quietly("the loans and homes to undo") {
            try await core.read { core in
                let templates = try core.listRecurring(vaultId: vaultId, includeArchived: true)
                // One the write is about to make has none to read yet.
                let withRuns = ids.templatesWithRuns.intersection(templates.map(\.id))
                return WealthState(
                    ids,
                    loans: try core.loans(vaultId: vaultId).map { $0.naming(renamed.original) },
                    assets: try core.assets(vaultId: vaultId).map { $0.naming(renamed.original) },
                    templates: templates,
                    runs: try withRuns.reduce(into: [:]) { runs, id in
                        runs[id] = try core.recurringRuns(vaultId: vaultId, recurringId: id)
                    },
                    holdings: try core.holdings(vaultId: vaultId)
                )
            }
        }
    }
}

/// What a guarded step's last write left in the core.
private final class StateTrail<State: Sendable> {
    var left: State

    init(_ left: State) {
        self.left = left
    }
}
