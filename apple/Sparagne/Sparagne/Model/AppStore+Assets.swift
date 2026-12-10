import Foundation
import SparagneCore

/// Homes and the net-worth figures of the Patrimonio tab: the writes the
/// home sheet and the loan's owners send, each one batch.
///
/// Placeholder: every write answers `false` and nothing loads `assets` or
/// `wealthSummary` yet.
extension AppStore {
    /// «Nuova casa»: `CreateAsset`, then `SetLoanAsset` when the draft names
    /// a loan.
    func createAsset(_ draft: AssetDraft) async -> Bool {
        false
    }

    /// «Modifica casa»: `UpdateAsset` with what changed, and the loan link.
    func updateAsset(_ asset: AssetView, draft: AssetDraft) async -> Bool {
        false
    }

    func setAssetArchived(_ asset: AssetView, _ archived: Bool) async -> Bool {
        false
    }

    /// «Intestato a» of a loan on no home.
    func setLoanOwners(_ loan: LoanView, owners: [OwnerShare]) async -> Bool {
        false
    }

    /// Puts the loan on a home, or takes it off with `nil`.
    func setLoanAsset(_ loan: LoanView, assetId: Uuid?) async -> Bool {
        false
    }
}
