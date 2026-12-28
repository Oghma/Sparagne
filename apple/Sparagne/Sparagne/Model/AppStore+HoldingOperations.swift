import Foundation
import SparagneCore

/// What was bought and sold of an investment, and its savings plan: each
/// action one batch and one step of Edit ▸ Undo. None writes to the Mastro.
extension AppStore {
    @discardableResult
    func addHoldingOperation(_ operation: HoldingOperation, to holding: HoldingView) async -> Bool {
        await write(
            [.addHoldingOperation(holdingId: holding.id, operation: operation, planDate: nil)],
            named: String(localized: "Add Operation")
        )
    }

    /// Nothing changed writes nothing.
    @discardableResult
    func updateHoldingOperation(_ old: HoldingOperationView, to operation: HoldingOperation, of holding: HoldingView) async -> Bool {
        guard operation != old.operation else { return true }
        return await write(
            [.updateHoldingOperation(holdingId: holding.id, operationId: old.id, operation: operation)],
            named: String(localized: "Operation Change")
        )
    }

    /// Takes the operation away; one that was an installment is due again. A
    /// purchase of what was sold since stays, and an alert says why.
    @discardableResult
    func removeHoldingOperation(_ operation: HoldingOperationView, of holding: HoldingView) async -> Bool {
        let left = holding.operations.filter { $0.id != operation.id }.map(\.operation)
        guard !refusedAsShort(HoldingBalance.shortDay(opening: holding.details.quantity, left)) else { return false }
        return await write(
            [.removeHoldingOperation(holdingId: holding.id, operationId: operation.id)],
            named: String(localized: "Operation Removal")
        )
    }

    /// What was held before the first operation; `HoldingPatch(quantity: "0",
    /// invested: .some(nil))` takes it away.
    @discardableResult
    func updateHoldingOpening(_ patch: HoldingPatch, of holding: HoldingView) async -> Bool {
        guard patch != HoldingPatch() else { return true }
        let opening = patch.quantity ?? holding.details.quantity
        guard !refusedAsShort(HoldingBalance.shortDay(opening: opening, holding.operations.map(\.operation))) else { return false }
        return await write([.updateHolding(holdingId: holding.id, patch: patch)], named: String(localized: "Operation Change"))
    }

    // MARK: - The savings plan

    /// The installments up to today neither recorded nor skipped, of every
    /// investment. None on a vault the account only reads.
    var actionableInstallmentCount: Int {
        isReadOnly ? 0 : holdingInstallments.reduce(0) { $0 + $1.due.count }
    }

    /// The plan of an investment not archived, with what waits.
    func installments(of holdingId: Uuid) -> HoldingInstallments? {
        holdingInstallments.first { $0.holdingId == holdingId }
    }

    /// Sets the plan up or changes it; `nil` ends it, and what it bought stays.
    @discardableResult
    func setHoldingPlan(_ plan: HoldingPlan?, of holding: HoldingView) async -> Bool {
        guard plan != holding.plan else { return true }
        return await write(
            [.setHoldingPlan(holdingId: holding.id, plan: plan)],
            named: plan == nil ? String(localized: "Savings Plan Removal") : String(localized: "Savings Plan Change")
        )
    }

    /// Paused, no installment falls due from today on; the earlier ones still
    /// wait. Resumed, the ones of the days meanwhile are skipped: the broker
    /// made none.
    @discardableResult
    func setHoldingPlanPaused(_ paused: Bool, of holding: HoldingView, today: NaiveDate = CoreDate.day(Date())) async -> Bool {
        guard var plan = holding.plan, paused != (plan.pausedFrom != nil) else { return true }
        let since = plan.pausedFrom
        plan.pausedFrom = paused ? today : nil
        var commands: [Command] = [.setHoldingPlan(holdingId: holding.id, plan: plan)]
        if let since {
            commands += plan.undecided(on: holding, from: since).filter { $0 < today }
                .map { .skipHoldingInstallment(holdingId: holding.id, date: $0) }
        }
        return await write(
            commands,
            named: paused ? String(localized: "Savings Plan Pause") : String(localized: "Savings Plan Resuming")
        )
    }

    /// Records the purchases of the installments of those dates, together.
    @discardableResult
    func confirmInstallments(_ made: [(date: NaiveDate, operation: HoldingOperation)], of holding: HoldingView) async -> Bool {
        await write(
            made.map { .addHoldingOperation(holdingId: holding.id, operation: $0.operation, planDate: $0.date) },
            named: String(localized: "Installment Confirmation")
        )
    }

    /// The installments of `dates` were not made: they wait no more.
    @discardableResult
    func skipInstallments(_ dates: [NaiveDate], of holding: HoldingView) async -> Bool {
        await write(
            dates.map { .skipHoldingInstallment(holdingId: holding.id, date: $0) },
            named: String(localized: "Installment Skipping")
        )
    }

    /// Has a skipped installment wait again.
    @discardableResult
    func reopenInstallment(_ date: NaiveDate, of holding: HoldingView) async -> Bool {
        await write(
            [.reopenHoldingInstallment(holdingId: holding.id, date: date)],
            named: String(localized: "Installment Reopening")
        )
    }

    // MARK: - Writing

    private func write(_ commands: [Command], named name: String) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard !commands.isEmpty else { return true }
        var envelopes: [CommandEnvelope] = []
        for command in commands { envelopes.append(await core.envelope(vaultId: vault.id, command)) }
        return await applyUndoable(envelopes, named: name, in: vault.id)
    }

    /// Says why, when `day` is one on which more would have been sold than
    /// there was.
    private func refusedAsShort(_ day: NaiveDate?) -> Bool {
        guard let day else { return false }
        presentedError = AppError(
            code: "invalid_command",
            message: HoldingOperationDraftError.short(day).message,
            headline: String(localized: "Nothing was changed")
        )
        return true
    }
}
