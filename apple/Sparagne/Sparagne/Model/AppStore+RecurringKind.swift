import Foundation
import SparagneCore

/// Changing a recurring template's kind (`RecurringKindChange`).
extension AppStore {
    /// The day the copy of the template with `templateId` would start on, or
    /// why it cannot change kind now: the inspector's menu item and its
    /// question. `target` is the kind asked for, the other of expense and
    /// income when it is left out; a transfer also needs `toWalletId`. `nil`
    /// when the core could not say; the change itself puts that error up.
    func recurringKindStart(
        _ templateId: Uuid,
        to target: TransactionKind? = nil,
        toWalletId: Uuid? = nil
    ) async -> Result<NaiveDate, RecurringKindChange.Refusal>? {
        await quietly("recurringKindPlan") {
            try await recurringKindPlan(templateId, to: target, toWalletId: toWalletId).map(\.start)
        }
    }

    /// Archives the template and creates its copy of the other kind, paused
    /// if it was, in one batch. Returns the copy's id; `nil` when refused,
    /// with the alert up.
    ///
    /// The copy is minted first: `CreateRecurring` has no `enabled`, and the
    /// pause that follows it in the batch names the id the core gives the
    /// template, the command's own.
    ///
    /// One step of Edit ▸ Undo, though recurring templates have no other:
    /// undo archives the copy and restores the original, redo the reverse.
    /// Only while both are as the change left them, their periods too: one
    /// recorded or skipped on the copy would come due again on the original.
    @discardableResult
    func changeRecurringKind(
        _ templateId: Uuid,
        to target: TransactionKind? = nil,
        toWalletId: Uuid? = nil
    ) async -> Uuid? {
        guard let vault = currentVault, !refusedAsReadOnly() else { return nil }
        let plan: RecurringKindPlan
        do {
            switch try await recurringKindPlan(templateId, to: target, toWalletId: toWalletId) {
            case .success(let found):
                plan = found
            case .failure(let refusal):
                presentedError = AppError(
                    code: "invalid_command",
                    message: refusal.reason,
                    headline: String(localized: "The template keeps its kind")
                )
                return nil
            }
        } catch {
            report(error)
            return nil
        }
        let old = plan.template
        let copy = await core.envelope(
            vaultId: vault.id,
            RecurringKindChange.copy(
                of: old,
                to: target,
                toWalletId: toWalletId,
                startingOn: plan.start,
                owner: old.kind == .transferWallet ? nil : explicitPerson(old.owner)
            )
        )
        var envelopes = [await core.envelope(vaultId: vault.id, .archiveRecurring(recurringId: old.id)), copy]
        if !old.enabled {
            envelopes.append(await core.envelope(
                vaultId: vault.id,
                .updateRecurring(recurringId: copy.id, patch: RecurringPatch(enabled: false))
            ))
        }
        guard await apply(envelopes: envelopes, in: vault.id) else { return nil }
        // The steps about the original would find it archived.
        history.forget(rows: [old.id])
        await recordGuarded(
            String(localized: "Kind Change"),
            rows: [old.id, copy.id],
            in: vault.id,
            undo: [UndoableWrite(.archiveRecurring(recurringId: copy.id)), UndoableWrite(.restoreRecurring(recurringId: old.id))],
            redo: [UndoableWrite(.archiveRecurring(recurringId: old.id)), UndoableWrite(.restoreRecurring(recurringId: copy.id))]
        ) { [weak self] in
            await self?.recurringKindState(of: [old.id, copy.id], in: vault.id)
        }
        return copy.id
    }

    /// The templates of a kind change as the core holds them now.
    private func recurringKindState(of ids: [Uuid], in vaultId: Uuid) async -> RecurringKindState? {
        await quietly("the kind change to undo") {
            try await core.read { core in
                let templates = try core.listRecurring(vaultId: vaultId, includeArchived: true)
                let payers = Set(try core.loans(vaultId: vaultId).flatMap(\.payers).map(\.recurringId))
                return RecurringKindState(
                    templates: ids.compactMap { id in templates.first { $0.id == id } },
                    runs: try ids.map { try core.recurringRuns(vaultId: vaultId, recurringId: $0) },
                    paysLoan: !payers.isDisjoint(with: ids)
                )
            }
        }
    }

    /// What a kind change of the template with `templateId` would write from:
    /// the template and its copy's first day, or the refusal. Throws when
    /// the core cannot list the periods already decided: taking none would
    /// start the copy where the template did, and its recorded periods
    /// would come due again.
    ///
    /// Only a running template has periods waiting. A paused one's past
    /// periods are not on the due list until it runs again: those after the
    /// last one decided go to the copy, paused too, and come due there when
    /// it is resumed, as they would have on the template. One before it
    /// would be lost, since the copy starts after that, so it holds the
    /// change back until the template is resumed and it is decided.
    private func recurringKindPlan(
        _ templateId: Uuid,
        to target: TransactionKind? = nil,
        toWalletId: Uuid? = nil,
        today: NaiveDate = CoreDate.day(Date())
    ) async throws -> Result<RecurringKindPlan, RecurringKindChange.Refusal> {
        guard let vault = currentVault, canWrite else { return .failure(.readOnly) }
        // Gone from the list is another vault's template, or one no device
        // will see again: nothing to change either way.
        guard let template = recurringTemplates.first(where: { $0.id == templateId }), !template.archived else {
            return .failure(.archived)
        }
        if let refusal = RecurringKindChange.refusal(
            of: template,
            to: target ?? RecurringKindChange.otherKind(of: template.kind),
            toWalletId: toWalletId
        ) {
            return .failure(refusal)
        }
        // Whoever pays any part of a loan: the copy would leave the loan on
        // the archived template.
        if loanPaid(by: templateId) != nil {
            return .failure(.linkedToLoan)
        }
        // The copy of an entry template names the owner; a transfer's, who
        // created it, is never named again (`ownerHasLeft`).
        if ownerHasLeft(template) { return .failure(.ownerLeft) }
        let runs = try await core.read { try $0.recurringRuns(vaultId: vault.id, recurringId: templateId) }
        let decided = Set(runs.map(\.periodDate))
        let undecided = try RecurringNext.due(
            schedule: template.schedule,
            today: today,
            handled: decided,
            occurrences: CoreSchedule.occurrences
        )
        if template.enabled, !undecided.isEmpty { return .failure(.pendingPeriods) }
        if !template.enabled, let latest = decided.max(), undecided.contains(where: { $0 < latest }) {
            return .failure(.periodsBehindPaused)
        }
        guard let start = RecurringKindChange.start(of: template.schedule, decided: decided) else {
            return .failure(.noPeriodsLeft)
        }
        return .success(RecurringKindPlan(template: template, start: start))
    }
}

/// A template whose kind may change, and the day its copy starts on.
private struct RecurringKindPlan {
    let template: RecurringView
    let start: NaiveDate
}

/// What the undo of a kind change needs to find as the change left it: both templates, the periods decided on each, and no loan paid by either.
private nonisolated struct RecurringKindState: Equatable, Sendable {
    let templates: [RecurringView]
    let runs: [[RecurringRunView]]
    let paysLoan: Bool
}
