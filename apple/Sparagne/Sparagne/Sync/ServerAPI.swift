import Foundation
import SparagneCore

/// A refusal with the server's snake_case `code`, or a failure below HTTP: status 0, `offline`.
nonisolated struct ServerError: Error, Equatable, Sendable {
    let status: Int
    let code: String
    let message: String
    /// Seconds the server asked to wait, from the `Retry-After` of a `429`
    /// (login and register limits).
    let retryAfter: Int?

    init(status: Int, code: String, message: String, retryAfter: Int? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
    }

    static func offline(detail: String) -> ServerError {
        ServerError(status: 0, code: "offline", message: detail)
    }

    static let notConfigured = ServerError(status: 0, code: "invalid_server_url", message: "")
    static let notLoggedIn = ServerError(status: 401, code: "unauthorized", message: "")
    /// Sharing with a username that has no account (`SyncEngine.setMember`);
    /// the server itself only says `not_found`.
    static let unknownUser = ServerError(status: 404, code: "unknown_user", message: "")

    var isOffline: Bool { code == "offline" }
    var isUnauthorized: Bool { status == 401 }
    /// A `403 forbidden`: the role does not allow it. `author_mismatch` is a
    /// 403 too, but it means the outbox was not relabelled, not a role.
    var isForbidden: Bool { status == 403 && code == "forbidden" }
    var isNotFound: Bool { status == 404 }
    var isRateLimited: Bool { status == 429 || code == "too_many_requests" }

    /// Nothing more in the round can succeed: the network is gone, or the
    /// server stopped accepting the token.
    var endsRound: Bool { isOffline || isUnauthorized }

    /// The headline for the alert; `message` stays as the detail line.
    var summary: String {
        isRateLimited ? ErrorMessages.tooManyAttempts(retryAfter: retryAfter) : ErrorMessages.summary(for: code)
    }

    /// The server's own English words, when they add something to the
    /// headline: a rate limit's "retry in N seconds" does not.
    var detail: String? {
        guard !message.isEmpty, !isRateLimited, message != code else { return nil }
        return message
    }
}

/// Who may do what with a vault (`vault_memberships.role`).
nonisolated enum MemberRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case owner
    case editor
    case viewer

    var id: String { rawValue }

    /// Owner and editor may push; a viewer only reads.
    var canWrite: Bool { self != .viewer }

    var label: String {
        switch self {
        case .owner: String(localized: "Owner")
        case .editor: String(localized: "Editor")
        case .viewer: String(localized: "Viewer")
        }
    }
}

/// One row of `GET /vaults`: a vault as the server sees it, with my role.
nonisolated struct VaultSummary: Codable, Sendable, Equatable, Identifiable {
    let id: Uuid
    let name: String
    /// The currency code as the wire spells it (`"EUR"`); the app reads the
    /// local vault for anything it has to format.
    let currency: String
    let owner: String
    let role: MemberRole
    let lastSeq: Int64
}

nonisolated struct TokenResponse: Codable, Sendable, Equatable {
    let token: String
    /// Unix seconds.
    let expiresAt: Int64
    let username: String
}

nonisolated struct MemberEntry: Codable, Sendable, Equatable, Identifiable {
    let username: String
    let role: MemberRole

    var id: String { username }
}

private struct SetMemberRequest: Codable, Sendable {
    let username: String
    let role: MemberRole
}

private struct Credentials: Codable, Sendable {
    let username: String
    let password: String
}

private struct PasswordChange: Codable, Sendable {
    let currentPassword: String
    let newPassword: String
}

/// `GET /health`.
private nonisolated struct ServerHealth: Codable, Sendable {
    let status: String
}

private nonisolated struct ErrorBody: Codable, Sendable {
    struct Detail: Codable, Sendable {
        let code: String
        let message: String
    }

    let error: Detail
}

/// The server's HTTP API; commands and push or pull bodies stay opaque strings.
nonisolated struct ServerAPI: Sendable {
    let transport: SyncTransport

    /// `GET /health`, which needs no account. Any other site answers the
    /// address too, with a page or a refusal of its own: only the server's
    /// own answer counts, and nobody else's page becomes the error's detail.
    func checkHealth() async throws {
        let response = try await transport.send(SyncRequest(path: "/health"))
        guard (200..<300).contains(response.status),
              let health = try? JSONDecoder().decode(ServerHealth.self, from: response.body),
              health.status == "ok"
        else {
            throw ServerError(
                status: response.status,
                code: response.status >= 500 ? "server_error" : "invalid_response",
                message: ""
            )
        }
    }

    // MARK: - Auth

    /// `POST /auth/register` or `/auth/login`: the same body, the same answer.
    func authenticate(username: String, password: String, registering: Bool) async throws -> TokenResponse {
        try await decode(
            call(
                SyncRequest(
                    method: "POST",
                    path: registering ? "/auth/register" : "/auth/login",
                    body: try encode(Credentials(username: username, password: password))
                )
            )
        )
    }

    func logout(token: String) async throws {
        _ = try await call(SyncRequest(method: "POST", path: "/auth/logout", bearer: token))
    }

    /// `POST /auth/password`. The token that asks stays valid; every other
    /// token of the account is revoked. A wrong current password is a `401`
    /// that counts as a failed login.
    func changePassword(token: String, currentPassword: String, newPassword: String) async throws {
        _ = try await call(
            SyncRequest(
                method: "POST",
                path: "/auth/password",
                bearer: token,
                body: try encode(PasswordChange(currentPassword: currentPassword, newPassword: newPassword))
            )
        )
    }

    // MARK: - Vaults

    func vaults(token: String) async throws -> [VaultSummary] {
        try await decode(call(SyncRequest(path: "/vaults", bearer: token)))
    }

    /// `body` comes from `pushRequestJson`; the answer goes back to
    /// `applyPushResponseJson`. A vault the server has never seen is created
    /// by this same call, when the body starts with its `CreateVault`.
    func push(token: String, vaultId: Uuid, body: String) async throws -> String {
        let data = try await call(
            SyncRequest(
                method: "POST",
                path: "/vaults/\(escape(vaultId))/push",
                bearer: token,
                body: Data(body.utf8)
            )
        )
        return String(decoding: data, as: UTF8.self)
    }

    /// The answer goes straight to `integratePullJson`.
    func pull(token: String, vaultId: Uuid, since: Int64, limit: Int) async throws -> String {
        let data = try await call(
            SyncRequest(
                path: "/vaults/\(escape(vaultId))/pull?since=\(since)&limit=\(limit)",
                bearer: token
            )
        )
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Members

    func members(token: String, vaultId: Uuid) async throws -> [MemberEntry] {
        try await decode(
            call(SyncRequest(path: "/vaults/\(escape(vaultId))/members", bearer: token))
        )
    }

    func setMember(token: String, vaultId: Uuid, username: String, role: MemberRole) async throws {
        _ = try await call(
            SyncRequest(
                method: "PUT",
                path: "/vaults/\(escape(vaultId))/members",
                bearer: token,
                body: try encode(SetMemberRequest(username: username, role: role))
            )
        )
    }

    /// The owner removing a member, or a member removing themself: leaving
    /// the vault.
    func removeMember(token: String, vaultId: Uuid, username: String) async throws {
        _ = try await call(
            SyncRequest(
                method: "DELETE",
                path: "/vaults/\(escape(vaultId))/members/\(escape(username))",
                bearer: token
            )
        )
    }

    // MARK: - Plumbing

    private func call(_ request: SyncRequest) async throws -> Data {
        let response = try await transport.send(request)
        guard (200..<300).contains(response.status) else {
            throw Self.error(from: response)
        }
        return response.body
    }

    private static func error(from response: SyncResponse) -> ServerError {
        let retryAfter = retryAfter(response.header("Retry-After"))
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: response.body) {
            return ServerError(
                status: response.status,
                code: body.error.code,
                message: body.error.message,
                retryAfter: retryAfter
            )
        }
        return ServerError(
            status: response.status,
            code: fallbackCode(for: response.status),
            message: String(decoding: response.body, as: UTF8.self),
            retryAfter: retryAfter
        )
    }

    /// `Retry-After` in seconds, the only form the server sends; an HTTP
    /// date or anything else reads as "no hint".
    private static func retryAfter(_ value: String?) -> Int? {
        guard let value, let seconds = Int(value.trimmingCharacters(in: .whitespaces)), seconds >= 0
        else { return nil }
        return seconds
    }

    /// What a body without an `ErrorBody` means, by status.
    private static func fallbackCode(for status: Int) -> String {
        switch status {
        case 400: "invalid_request"
        case 401: "unauthorized"
        case 403: "forbidden"
        case 404: "not_found"
        case 409: "already_exists"
        case 429: "too_many_requests"
        default: "server_error"
        }
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ServerError(status: 0, code: "invalid_response", message: "\(error)")
        }
    }

    private func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(value)
    }

    private func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))
            ?? component
    }
}
