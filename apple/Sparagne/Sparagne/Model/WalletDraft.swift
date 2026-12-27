import Foundation
import SparagneCore

/// The cells a wallet line is typed into.
enum WalletField: Hashable {
    case name
    case opening
}

/// The text in the cells of the wallet line being edited.
struct WalletDraft: Equatable {
    var name = ""
    /// Only the empty line has one: the opening balance.
    var opening = ""

    init() {}

    init(wallet: WalletView) {
        name = wallet.name
    }

    /// The new name, or `nil` when NOME is unchanged or emptied: clearing the
    /// cell is not a way to rename a wallet to nothing.
    func rename(against wallet: WalletView) -> String? {
        let trimmed = name.trimmed
        return trimmed.isEmpty || trimmed == wallet.name ? nil : trimmed
    }

    /// The fields of a new wallet, parsed. `nil` when NOME is still blank: ↩ on
    /// an empty line is not an error, it is nothing. An empty SALDO is zero.
    func wallet(currency: Currency) throws -> (name: String, opening: Int64)? {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { return nil }
        return (name: trimmed, opening: try LedgerMoney.cell(opening, currency: currency) ?? 0)
    }
}
