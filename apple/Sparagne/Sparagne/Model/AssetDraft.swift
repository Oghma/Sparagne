import Foundation
import SparagneCore

/// Why a home cannot be saved.
enum AssetDraftError: Error, Equatable, Sendable {
    case name
    /// The deed price does not read, or is not above zero.
    case value
    case owners(OwnersDraftError)
}

/// «Nuova casa» and «Modifica casa» as typed.
///
/// Placeholder: reading the fields is not written yet.
struct AssetDraft: Equatable, Sendable {
    var name = String(localized: "Home")
    /// The deed price as typed.
    var value = ""
    /// The deed date.
    var acquiredOn: Date
    var note = ""
    var owners: OwnersDraft
    /// The loan to put on the home on save, if any.
    var loanId: Uuid?

    /// A new home owned by `owner` alone, bought `today`.
    init(today: Date, owner: String = "") {
        acquiredOn = today
        owners = OwnersDraft(person: owner)
    }

    /// The fields of a saved home, as they are.
    init(asset: AssetView) {
        name = asset.name
        value = LedgerMoney.editable(asset.value).replacingOccurrences(of: ".", with: ",")
        acquiredOn = CoreDate.localDay(asset.acquiredOn) ?? Date()
        note = asset.note ?? ""
        owners = OwnersDraft(owners: asset.owners)
    }

    /// The deed price in minor units, or why not.
    func valueAmount(currency: Currency = .eur) -> Result<Int64, AssetDraftError> {
        .failure(.value)
    }
}
