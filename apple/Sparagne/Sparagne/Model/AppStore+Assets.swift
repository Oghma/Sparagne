import Foundation
import SparagneCore

/// Homes and the net-worth figures of the Patrimonio tab: the writes the
/// home sheet and the loan's owners send, each one batch, and the loader of
/// `assets` and `wealthSummary`, which every `reload()` refreshes.
///
/// Refused before the core on a vault only read. Like a loan's, an edit, an
/// archiving and a restoring are each a step of Edit ▸ Undo
/// (`applyUndoable`); a new home is not, since the core deletes none.
extension AppStore {
    /// «Nuova casa»: `CreateAsset`, then `SetLoanAsset` when the draft names
    /// a loan. Says whether it went through; a draft that does not read
    /// writes nothing, a refusal is on the alert.
    @discardableResult
    func createAsset(_ draft: AssetDraft) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard case .success(let fields) = draft.fields(currency: currency) else { return false }
        let asset = await core.envelope(
            vaultId: vault.id,
            .createAsset(
                assetKind: .home,
                name: fields.name,
                note: fields.note,
                value: fields.value,
                acquiredOn: fields.acquiredOn,
                owners: fields.owners
            )
        )
        var envelopes = [asset]
        if let loanId = draft.loanId {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: loanId, assetId: asset.id)))
        }
        return await applyUndoable(envelopes, named: nil, in: vault.id)
    }

    /// «Modifica casa»: `UpdateAsset` with what changed, and the mortgage
    /// moved when the draft names another one than the loan on the home
    /// (`mortgage(of:)`, what the sheet opened with): the old one taken off,
    /// the new one put on. Nothing changed writes nothing.
    @discardableResult
    func updateAsset(_ asset: AssetView, draft: AssetDraft) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard case .success(let patch) = draft.patch(of: asset, currency: currency) else { return false }
        var envelopes: [CommandEnvelope] = []
        if !patch.isEmpty {
            envelopes.append(await core.envelope(vaultId: vault.id, .updateAsset(assetId: asset.id, patch: patch)))
        }
        let current = mortgage(of: asset)
        if draft.loanId != current {
            if let current {
                envelopes.append(await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: current, assetId: nil)))
            }
            if let loanId = draft.loanId {
                envelopes.append(await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: loanId, assetId: asset.id)))
            }
        }
        guard !envelopes.isEmpty else { return true }
        return await applyUndoable(envelopes, named: String(localized: "Home Change"), in: vault.id)
    }

    /// The first active loan on `asset`, as the home sheet shows it.
    func mortgage(of asset: AssetView) -> Uuid? {
        loans.first { $0.assetId == asset.id && !$0.archived }?.id
    }

    /// Archives the home, or restores it. Its loans stay on it; archived, it
    /// counts nothing and they count as other debt.
    @discardableResult
    func setAssetArchived(_ asset: AssetView, _ archived: Bool) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard archived != asset.archived else { return true }
        let command: Command = archived ? .archiveAsset(assetId: asset.id) : .restoreAsset(assetId: asset.id)
        let name = archived ? String(localized: "Home Archiving") : String(localized: "Home Restoring")
        return await applyUndoable([await core.envelope(vaultId: vault.id, command)], named: name, in: vault.id)
    }

    /// «Intestato a» of a loan on no home. The first owners a loan gets, or
    /// their confirmation, leave no undo step: the core cannot unset them.
    @discardableResult
    func setLoanOwners(_ loan: LoanView, owners: [OwnerShare]) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        let set = await core.envelope(vaultId: vault.id, .setLoanOwners(loanId: loan.id, owners: owners))
        return await applyUndoable([set], named: Self.loanChangeName, in: vault.id)
    }

    /// «Conferma» on a loan whose owners wait to be confirmed: saves the
    /// owners it shows (its author at 100%) as its own.
    @discardableResult
    func confirmLoanOwners(_ loan: LoanView) async -> Bool {
        await setLoanOwners(loan, owners: loan.owners)
    }

    /// Puts the loan on a home, or takes it off with `nil`.
    @discardableResult
    func setLoanAsset(_ loan: LoanView, assetId: Uuid?) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard assetId != loan.assetId else { return true }
        let set = await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: loan.id, assetId: assetId))
        return await applyUndoable([set], named: Self.loanChangeName, in: vault.id)
    }

    // MARK: - Loading

    /// The homes and the summary a `reload()` brought.
    func takeWealth(from loaded: VaultLoad) {
        assets = loaded.assets
        wealthSummary = loaded.wealthSummary
    }

    /// No vault on screen: no homes, no figures.
    func clearWealth() {
        assets = []
        wealthSummary = nil
    }
}
