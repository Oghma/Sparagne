import Foundation
import SparagneCore

/// Sharing with a link: the owner's side, and that of whoever got one.
extension SyncEngine {
    // MARK: - The owner

    func invites(toVault vaultId: Uuid) async throws -> [InviteEntry] {
        let session = try authorized()
        return try await session.api.invites(token: session.token, vaultId: vaultId)
    }

    func createInvite(toVault vaultId: Uuid, role: MemberRole) async throws -> CreatedInvite {
        let session = try authorized()
        return try await session.api.createInvite(token: session.token, vaultId: vaultId, role: role)
    }

    func revokeInvite(_ inviteId: Uuid, toVault vaultId: Uuid) async throws {
        let session = try authorized()
        try await session.api.revokeInvite(token: session.token, vaultId: vaultId, inviteId: inviteId)
    }

    // MARK: - Whoever got one

    /// What the invite is to, from its own server, which need not be the one
    /// in the settings.
    func preview(_ invite: InviteLink) async throws -> InvitePreview {
        try await inviteAPI(invite).previewInvite(invite.token)
    }

    /// Joins with the account logged in, and fetches the vault. Only on the
    /// account's own server: its token is never sent to another.
    func accept(_ invite: InviteLink) async throws {
        let session = try authorized()
        guard let url = account.baseURL, invite.isOn(url) else { throw ServerError.notLoggedIn }
        try await Self.join(session.api, token: session.token, invite: invite)
        // A round already under way may have read the vaults before this one
        // was among them.
        await waitForRound()
        await syncNow()
    }

    /// Joins with an account made with the invite, or with one that exists,
    /// and logs in. A refusal leaves the settings and the session as they
    /// were.
    func join(_ invite: InviteLink, username raw: String, password: String, registering: Bool) async throws {
        let api = try inviteAPI(invite)
        let username = AccountRules.normalize(username: raw)
        let response: TokenResponse
        if registering {
            response = try await api.register(invite: invite.token, username: username, password: password)
        } else {
            response = try await api.authenticate(username: username, password: password, registering: false)
            do {
                try await Self.join(api, token: response.token, invite: invite)
            } catch {
                _ = try? await api.logout(token: response.token)
                throw error
            }
        }
        account.serverURLText = invite.server
        try await adopt(response)
    }

    /// Already being in the vault is what was wanted.
    private static func join(_ api: ServerAPI, token: String, invite: InviteLink) async throws {
        do {
            try await api.acceptInvite(token: token, invite: invite.token)
        } catch let error as ServerError where error.code == ServerError.alreadyMemberCode {}
    }

    private func inviteAPI(_ invite: InviteLink) throws -> ServerAPI {
        guard let url = invite.url else { throw ServerError.notConfigured }
        return api(at: url)
    }
}
