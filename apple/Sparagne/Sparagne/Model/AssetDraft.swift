import Foundation
import SparagneCore

/// Why a home cannot be saved.
enum AssetDraftError: DraftError, Equatable, Sendable {
    enum Field: Equatable, Sendable { case name, value, owners }

    case name
    /// The deed price does not read, or is not above zero.
    case value
    case owners(OwnersDraftError)

    var faultyField: Field? {
        switch self {
        case .name: .name
        case .value: .value
        case .owners: .owners
        }
    }

    var message: String {
        switch self {
        case .name: String(localized: "Name the home")
        case .value: String(localized: "The deed price must be an amount above zero")
        case .owners(let error): error.message
        }
    }
}

/// A home as the core takes it, read from the sheet.
struct AssetFields: Equatable, Sendable {
    let name: String
    /// `nil` when blank.
    let note: String?
    let value: Int64
    let acquiredOn: NaiveDate
    let owners: [OwnerShare]
}

/// «Nuova casa» and «Modifica casa» as typed.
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
        value = LedgerMoney.editableWithComma(asset.value)
        acquiredOn = CoreDate.localDay(asset.acquiredOn) ?? Date()
        note = asset.note ?? ""
        owners = OwnersDraft(owners: asset.owners)
    }

    /// The deed price in minor units, or why not: it must read as an amount
    /// above zero (`200.000,00` with its thousands dots reads).
    func valueAmount(currency: Currency = .eur) -> Result<Int64, AssetDraftError> {
        guard let amount = MoneyInput.amount(value, currency: currency), amount > 0 else {
            return .failure(.value)
        }
        return .success(amount)
    }

    /// Every field read, or the first in error, in the sheet's order: name,
    /// deed price, owners.
    func fields(currency: Currency = .eur) -> Result<AssetFields, AssetDraftError> {
        let name = name.trimmed
        guard !name.isEmpty else { return .failure(.name) }
        let value: Int64
        switch valueAmount(currency: currency) {
        case .success(let amount): value = amount
        case .failure(let error): return .failure(error)
        }
        let owners: [OwnerShare]
        switch self.owners.shares() {
        case .success(let shares): owners = shares
        case .failure(let error): return .failure(.owners(error))
        }
        let note = note.trimmed
        return .success(AssetFields(
            name: name,
            note: note.isEmpty ? nil : note,
            value: value,
            acquiredOn: CoreDate.day(acquiredOn),
            owners: owners
        ))
    }

    /// What `UpdateAsset` sends for `asset`: only the fields that differ. A
    /// blank note where there was one clears it (the core takes a blank
    /// note as none). An empty patch changes nothing.
    func patch(of asset: AssetView, currency: Currency = .eur) -> Result<AssetPatch, AssetDraftError> {
        fields(currency: currency).map { fields in
            var patch = AssetPatch()
            if fields.name != asset.name { patch.name = fields.name }
            if fields.note != asset.note { patch.note = fields.note ?? "" }
            if fields.value != asset.value { patch.value = fields.value }
            if fields.acquiredOn != asset.acquiredOn { patch.acquiredOn = fields.acquiredOn }
            if fields.owners != asset.owners { patch.owners = fields.owners }
            return patch
        }
    }
}

extension AssetDraft: TypedDraft {
    typealias Failure = AssetDraftError

    func typed(_ field: AssetDraftError.Field) -> String? {
        switch field {
        case .name: name
        case .value: value
        case .owners: nil
        }
    }

    /// The first thing that stops the save, or `nil` when nothing does. A
    /// price still empty asks for one rather than saying it is wrong.
    func problem(currency: Currency = .eur) -> DraftNote? {
        guard case .failure(let error) = fields(currency: currency) else { return nil }
        if error == .value, value.isBlank { return DraftNote(String(localized: "Type the deed price")) }
        return note(on: error)
    }
}

extension AssetPatch {
    /// `UpdateAsset` refuses a patch that changes nothing.
    var isEmpty: Bool { self == AssetPatch() }
}
