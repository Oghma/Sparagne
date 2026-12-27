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
    /// `redo` must create nothing: its commands are sent as they are.
    func recordGuarded<State: Equatable & Sendable>(
        _ name: String,
        rows: Set<Uuid>,
        in vaultId: Uuid,
        undo: [Command],
        redo: [Command],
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
        _ commands: [Command],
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
        guard await apply(commands, in: vaultId), let left = await read() else {
            history.forget(rows: rows)
            return
        }
        trail.left = left
    }

    // MARK: - Loans and homes

    /// `envelopes` applied as one batch and recorded as the step `name`, when
    /// what they change can be put back exactly (`WealthState.inverse`).
    /// When it cannot, or `name` is `nil`, the write leaves no step and the
    /// earlier ones about the same loans and homes go: they would find them
    /// changed. Says whether it went through; a refusal is on the alert.
    @discardableResult
    func applyUndoable(_ envelopes: [CommandEnvelope], named name: String?, in vaultId: Uuid) async -> Bool {
        // An investment created is, for undo and redo, one deleted and
        // brought back: redo creates nothing.
        let commands = envelopes.map { envelope in
            if case .createHolding = envelope.command { Command.restoreHolding(holdingId: envelope.id) } else { envelope.command }
        }
        let ids = WealthIds(commands, loans: loans)
        let undo = name == nil ? nil : await wealthState(ids, in: vaultId)?.inverse(of: commands)
        guard await apply(envelopes: envelopes, in: vaultId) else { return false }
        guard let name, let undo else {
            history.forget(rows: ids.all)
            return true
        }
        await recordGuarded(name, rows: ids.all, in: vaultId, undo: undo, redo: commands) { [weak self] in
            await self?.wealthState(ids, in: vaultId)
        }
        return true
    }

    private func wealthState(_ ids: WealthIds, in vaultId: Uuid) async -> WealthState? {
        await quietly("the loans and homes to undo") {
            try await core.read { core in
                WealthState(
                    ids,
                    loans: try core.loans(vaultId: vaultId),
                    assets: try core.assets(vaultId: vaultId),
                    templates: try core.listRecurring(vaultId: vaultId, includeArchived: true),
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
