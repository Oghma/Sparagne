import Foundation
import SparagneCore

/// The investments of the Patrimonio tab: what the sheet, the table and the
/// Scalable import write, each one batch and one step of Edit ▸ Undo, and the
/// coins' prices, which leave no step.
extension AppStore {
    /// «Nuovo investimento», with its price when one was typed.
    @discardableResult
    func createHolding(_ draft: HoldingDraft, today: NaiveDate = CoreDate.day(Date())) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard case .success(let fields) = draft.fields(currency: currency) else { return false }
        let envelopes = await creation(fields.details, owners: fields.owners, price: draft.newPrice(of: nil, today: today), in: vault.id)
        return await applyUndoable(envelopes, named: String(localized: "New Investment"), in: vault.id)
    }

    /// «Modifica investimento»: what changed, and the price when another was
    /// typed. Nothing changed writes nothing.
    @discardableResult
    func updateHolding(_ holding: HoldingView, draft: HoldingDraft, today: NaiveDate = CoreDate.day(Date())) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard case .success(let patch) = draft.patch(of: holding, currency: currency) else { return false }
        var commands: [Command] = []
        if patch != HoldingPatch() { commands.append(.updateHolding(holdingId: holding.id, patch: patch)) }
        if let price = draft.newPrice(of: holding, today: today) {
            commands.append(.setHoldingPrice(holdingId: holding.id, price: price))
        }
        guard !commands.isEmpty else { return true }
        return await applyUndoable(await minted(commands, in: vault.id), named: String(localized: "Investment Change"), in: vault.id)
    }

    /// Archives the investment, sold or no longer followed, or restores it.
    @discardableResult
    func setHoldingArchived(_ holding: HoldingView, _ archived: Bool) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard archived != holding.archived else { return true }
        let command: Command = archived ? .archiveHolding(holdingId: holding.id) : .restoreHolding(holdingId: holding.id)
        let name = archived ? String(localized: "Investment Archiving") : String(localized: "Investment Restoring")
        return await applyUndoable(await minted([command], in: vault.id), named: name, in: vault.id)
    }

    @discardableResult
    func deleteHolding(_ holding: HoldingView) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        return await applyUndoable(
            await minted([.deleteHolding(holdingId: holding.id)], in: vault.id),
            named: String(localized: "Investment Deletion"),
            in: vault.id
        )
    }

    // MARK: - Scalable

    /// The ticked rows of a Scalable file, all of them or none: one batch and
    /// one undo step. A new position is the author's, whole.
    @discardableResult
    func importScalable(_ file: ScalableImport) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        var envelopes: [CommandEnvelope] = []
        for row in file.included {
            switch row.change {
            case .new(let position):
                let owners = [OwnerShare(person: currentAuthor, shareBp: AllocationPercent.full)]
                envelopes += await creation(position.details, owners: owners, price: position.price, in: vault.id)
            case .update(let holding, let patch, let price):
                var commands: [Command] = holding.archived ? [.restoreHolding(holdingId: holding.id)] : []
                if patch != HoldingPatch() { commands.append(.updateHolding(holdingId: holding.id, patch: patch)) }
                if let price { commands.append(.setHoldingPrice(holdingId: holding.id, price: price)) }
                envelopes += await minted(commands, in: vault.id)
            case .sold(let holding):
                envelopes += await minted([.archiveHolding(holdingId: holding.id)], in: vault.id)
            }
        }
        guard !envelopes.isEmpty else { return true }
        return await applyUndoable(envelopes, named: String(localized: "Update from Scalable"), in: vault.id)
    }

    // MARK: - Prices

    /// Brings the coins' prices from the price service: with `isAsked`, every
    /// one now; else the ones whose turn it is (`HoldingPriceUpdater`). No
    /// answer leaves the prices as they are.
    func updateHoldingPrices(isAsked: Bool, now: Date = Date()) async {
        guard canWrite, let vaultId = currentVault?.id else { return }
        let today = CoreDate.day(now)
        let coins = holdingPrices.due(holdings, today: today, now: now, isAsked: isAsked)
        guard let prices = await holdingPrices.fetch(coins, now: now) else { return }
        // Another vault, or a sync, came while the service was answering.
        guard vaultId == currentVault?.id, canWrite else { return }
        let commands = holdings.compactMap { holding -> Command? in
            guard !holding.archived, let coin = holding.details.coinId, let price = prices[coin] else { return nil }
            return HoldingPriceUpdater.write(price, for: holding, today: today, isAsked: isAsked)
                .map { .setHoldingPrice(holdingId: holding.id, price: $0) }
        }
        await apply(commands, in: vaultId)
    }

    // MARK: - Envelopes

    private func creation(
        _ details: HoldingDetails,
        owners: [OwnerShare],
        price: HoldingPrice?,
        in vaultId: Uuid
    ) async -> [CommandEnvelope] {
        let holding = await core.envelope(vaultId: vaultId, .createHolding(details: details, owners: owners))
        guard let price else { return [holding] }
        return [holding, await core.envelope(vaultId: vaultId, .setHoldingPrice(holdingId: holding.id, price: price))]
    }

    private func minted(_ commands: [Command], in vaultId: Uuid) async -> [CommandEnvelope] {
        var envelopes: [CommandEnvelope] = []
        for command in commands { envelopes.append(await core.envelope(vaultId: vaultId, command)) }
        return envelopes
    }
}
