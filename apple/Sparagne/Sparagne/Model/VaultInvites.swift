import Foundation
import Observation
import SparagneCore

/// The invites of one vault, as its owner sees them in the Share sheet.
@Observable
final class VaultInvites {
    /// One just made. The server keeps only a digest of the token, so this
    /// is the one time the link can be copied.
    struct Fresh: Equatable {
        let id: Uuid
        let link: String
        let expiresAt: Date
    }

    @ObservationIgnored private let engine: SyncEngine
    @ObservationIgnored private let vaultId: Uuid

    private(set) var entries: [InviteEntry] = []
    private(set) var fresh: Fresh?
    /// The server is older than invites.
    private(set) var isUnsupported = false
    private(set) var failure: String?
    private(set) var busy = false

    init(engine: SyncEngine, vaultId: Uuid) {
        self.engine = engine
        self.vaultId = vaultId
    }

    func load() async {
        await attempt {}
    }

    func create(role: MemberRole) async {
        guard let server = engine.account.baseURL else { return }
        await attempt { [self] in
            let made = try await engine.createInvite(toVault: vaultId, role: role)
            fresh = Fresh(
                id: made.id,
                link: InviteLink(server: server, token: made.token).text,
                expiresAt: Date(timeIntervalSince1970: TimeInterval(made.expiresAt))
            )
        }
    }

    func revoke(_ entry: InviteEntry) async {
        await attempt { [self] in
            try await engine.revokeInvite(entry.id, toVault: vaultId)
            if fresh?.id == entry.id { fresh = nil }
        }
    }

    /// Runs a change, then reads the list again whether it went through or
    /// not: a refusal often means that somebody used the invite meanwhile.
    private func attempt(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        failure = nil
        do {
            try await work()
        } catch {
            note(error)
        }
        do {
            entries = try await engine.invites(toVault: vaultId)
            isUnsupported = false
        } catch {
            if failure == nil { note(error) }
        }
        busy = false
    }

    private func note(_ error: Error) {
        if error as? ServerError == .invitesUnsupported {
            isUnsupported = true
        } else {
            failure = ErrorMessages.text(for: error)
        }
    }
}

extension InviteEntry {
    /// Where it stands, for its row in the list.
    var stateText: String {
        switch state {
        case .pending:
            let until = Date(timeIntervalSince1970: TimeInterval(expiresAt))
                .formatted(date: .abbreviated, time: .shortened)
            return String(localized: "Waiting, until \(until)")
        case .used:
            return usedBy.map { String(localized: "Used by \($0)") } ?? String(localized: "Used")
        case .expired:
            return String(localized: "Expired")
        }
    }
}
