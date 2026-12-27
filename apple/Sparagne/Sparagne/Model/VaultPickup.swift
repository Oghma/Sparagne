import Foundation

/// The first run's account page after the login, while no vault has reached this Mac yet.
enum VaultPickup: Equatable, Sendable {
    /// The round that joins the account's vaults is on its way.
    case fetching
    /// The round went through and the server lists none for the account.
    case noVaults
    /// The round did not get through, with why.
    case failed(String)

    /// From the engine's own state: the login runs the round, and only one
    /// that went through leaves a `lastSyncAt`.
    static func resolve(status: SyncEngine.Status, lastSyncAt: Date?) -> VaultPickup {
        switch status {
        case .syncing: .fetching
        case .offline: .failed(ErrorMessages.summary(for: "offline"))
        case .error(let message): .failed(message)
        case .idle: lastSyncAt == nil ? .fetching : .noVaults
        }
    }
}
