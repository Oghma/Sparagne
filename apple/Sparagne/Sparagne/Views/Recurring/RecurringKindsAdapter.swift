import Foundation
import SparagneCore

// A stand-in for the model calls the four-kind inspector needs and the model
// does not have yet: delete this file once `RecurringDraft`, `AppStore` and
// `RecurringKindChange` take refunds and transfers, and point the inspector
// at them.

/// The kinds a template can be, in the order the strip shows them.
enum RecurringKinds {
    static let all: [TransactionKind] = [.expense, .income, .refund, .transferWallet]

    /// The kinds a template of `kind` can change into.
    static func targets(from kind: TransactionKind) -> [TransactionKind] {
        all.filter { $0 != kind }
    }

    /// Whether `kind` is a transfer between two wallets.
    static func isTransfer(_ kind: TransactionKind) -> Bool { kind == .transferWallet }
}

extension RecurringDraft {
    /// Whether Crea or Salva may go: an amount above zero, a schedule the
    /// core would take, and for a transfer two different wallets.
    func isFilledIn(currency: Currency) -> Bool {
        guard let amount = amount(currency: currency), amount > 0, when.isValid else { return false }
        guard RecurringKinds.all.contains(kind) else { return false }
        guard RecurringKinds.isTransfer(kind) else { return true }
        guard let walletId, let toWalletId else { return false }
        return walletId != toWalletId
    }

    /// The patch of a transfer's destination, when it moved.
    func destinationPatch(against template: RecurringView) -> Uuid? {
        guard RecurringKinds.isTransfer(template.kind), let toWalletId, toWalletId != template.toWalletId else {
            return nil
        }
        return toWalletId
    }
}

extension AppStore {
    /// The loan that records its installments through the template, if any:
    /// its amount then follows the plan and is not typed.
    func loanPaid(by templateId: Uuid) -> LoanView? {
        loans.first { loan in loan.payers.contains { $0.recurringId == templateId } }
    }

    /// Creates a template of any of the four kinds. A transfer carries no
    /// envelope, category or owner, and its destination; an entry carries
    /// no destination. Returns the new template's id, `nil` when refused.
    @discardableResult
    func createRecurringOfAnyKind(_ draft: RecurringDraft, currency: Currency) async -> Uuid? {
        guard draft.isFilledIn(currency: currency), let amount = draft.amount(currency: currency),
              let vault = currentVault, !refusedAsReadOnly()
        else { return nil }
        let transfer = RecurringKinds.isTransfer(draft.kind)
        let category = draft.category.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = await core.envelope(
            vaultId: vault.id,
            .createRecurring(
                transactionKind: draft.kind,
                amount: amount,
                walletId: draft.walletId,
                flowId: transfer ? nil : draft.flowId,
                category: transfer || category.isEmpty ? nil : category,
                note: note.isEmpty ? nil : note,
                schedule: draft.schedule,
                owner: transfer ? nil : explicitPerson(draft.owner),
                toWalletId: transfer ? draft.toWalletId : nil
            )
        )
        return await apply(envelopes: [envelope], in: vault.id) ? envelope.id : nil
    }

    /// What the core says about changing the template into `kind`: the day
    /// the copy starts, or why it cannot. A template that records a loan's
    /// installments keeps its kind.
    func recurringKindStart(_ templateId: Uuid, to kind: TransactionKind) async -> Result<NaiveDate, RecurringKindChange.Refusal>? {
        if loanPaid(by: templateId) != nil { return .failure(.linkedToLoan) }
        return await recurringKindStart(templateId)
    }

    /// Archives the template and creates its copy of `kind`, from the day
    /// `recurringKindStart` gave, paused if it was. For a transfer the copy
    /// goes from the template's wallet (or `source`, when it had none) to
    /// `destination`. Returns the copy's id, `nil` when refused.
    @discardableResult
    func changeRecurringKind(
        _ templateId: Uuid,
        to kind: TransactionKind,
        from source: Uuid? = nil,
        destination: Uuid? = nil
    ) async -> Uuid? {
        guard let vault = currentVault, !refusedAsReadOnly(),
              let old = recurringTemplates.first(where: { $0.id == templateId })
        else { return nil }
        guard case .success(let start)? = await recurringKindStart(templateId, to: kind) else {
            if case .failure(let refusal)? = await recurringKindStart(templateId, to: kind) {
                presentedError = AppError(
                    code: "invalid_command",
                    message: refusal.reason,
                    headline: String(localized: "The template keeps its kind")
                )
            }
            return nil
        }
        let transfer = RecurringKinds.isTransfer(kind)
        let copy = await core.envelope(
            vaultId: vault.id,
            .createRecurring(
                transactionKind: kind,
                amount: old.amount,
                walletId: old.walletId ?? source,
                flowId: transfer ? nil : old.flowId,
                category: transfer ? nil : old.category,
                note: old.note,
                schedule: RecurringKindChange.schedule(old.schedule, startingOn: start),
                owner: transfer ? nil : explicitPerson(old.owner),
                toWalletId: transfer ? destination : nil
            )
        )
        var envelopes = [await core.envelope(vaultId: vault.id, .archiveRecurring(recurringId: old.id)), copy]
        if !old.enabled {
            envelopes.append(await core.envelope(
                vaultId: vault.id,
                .updateRecurring(recurringId: copy.id, patch: RecurringPatch(enabled: false))
            ))
        }
        return await apply(envelopes: envelopes, in: vault.id) ? copy.id : nil
    }
}
