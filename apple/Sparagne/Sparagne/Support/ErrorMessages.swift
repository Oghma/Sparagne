import Foundation
import SparagneCore

/// The words for the stable error codes in
/// `apple/SparagneCore/Sources/SparagneCore/ErrorCodes.swift`: every
/// `DomainError` and `QuickAddError` code, mapped to a short user-facing
/// headline (`summary`) and to what can be done about it (`recovery`). The
/// text the core or the server sent is English and technical: it comes last,
/// after "Details:" (`explained`).
///
/// `"domain_error"` is never produced by the core itself (`QuickAddError
/// .Domain` carries the wrapped `DomainError`'s own code, not that literal);
/// it exists here only as the catalog key behind `default`, so an
/// unrecognized code still gets a real sentence instead of falling back to
/// the raw code string.
nonisolated enum ErrorMessages {
    static func summary(for code: String) -> String {
        switch code {
        case "insufficient_funds": String(localized: "Not enough money")
        case "max_balance_reached": String(localized: "That would go over the cap")
        case "not_found": String(localized: "Not found")
        case "already_exists": String(localized: "Already exists")
        case "invalid_amount": String(localized: "Invalid amount")
        case "invalid_name": String(localized: "Invalid name")
        case "invalid_flow": String(localized: "Invalid flow")
        case "currency_mismatch": String(localized: "Currency mismatch")
        case "invalid_command": String(localized: "That action is not allowed")
        case "invalid_cursor": String(localized: "Could not load more")
        case "storage_error": String(localized: "A storage error occurred")
        case "empty_input": String(localized: "Type something first")
        case "missing_amount": String(localized: "An amount is required")
        case "duplicate_marker": String(localized: "That marker appears twice")
        case "marker_not_allowed": String(localized: "That marker is not allowed here")
        case "missing_transfer_target": String(localized: "A transfer needs two targets")
        case "invalid_date": String(localized: "Invalid date")
        case "duplicate_date": String(localized: "That date appears twice")
        case "ambiguous_name": String(localized: "Which one did you mean?")
        case "unknown_name": String(localized: "Unknown name")
        case "same_target": String(localized: "Source and destination are the same")
        // Server-side codes plus the two the transport
        // itself raises, `offline` and `invalid_server_url`.
        case "offline": String(localized: "The server is unreachable")
        // A 401 on a request that carried a token: the token expired or was
        // revoked (a password change elsewhere). A 401 on the login itself
        // reads `wrongCredentials` instead.
        case "unauthorized": sessionExpired
        case "too_many_requests": String(localized: "Too many attempts. Try again later.")
        case "forbidden": String(localized: "You are not allowed to do that")
        case "author_mismatch": String(localized: "Those changes belong to another account")
        // One command of a push, not the push: it put a row or a template on
        // someone outside the vault. `summary(for:detail:)` names them.
        case "not_a_member": String(localized: "Not a member of this vault")
        // The app's own reading of a `not_found` (`ServerError.unknownUser`).
        case "unknown_user": String(localized: "No account with this username on this server")
        case "invite_invalid": String(localized: "This invite is not valid")
        case "invite_expired": String(localized: "This invite has expired")
        case "invite_used": String(localized: "This invite was already used")
        // The app's own reading of a route the server does not know
        // (`ServerError.invitesUnsupported`).
        case "invites_unsupported": String(localized: "This server does not support invites yet")
        case "registration_disabled": String(localized: "This server is not accepting new accounts")
        case "invalid_request": String(localized: "The server refused the request")
        case "invalid_response": String(localized: "The server answered something unexpected")
        case "invalid_server_url": String(localized: "That server address is not valid")
        case "server_error": String(localized: "The server had a problem")
        default: String(localized: "Something went wrong")
        }
    }

    /// The headline of a command the server refused, with what its `detail`
    /// adds (`RejectedCommand.detail`): for `not_a_member`, who was named.
    /// The message is English prose and never read: without a detail (a
    /// server older than the field, a row refused before it) the code's own
    /// headline stands.
    static func summary(for code: String, detail: String?) -> String {
        guard code == "not_a_member",
              let name = detail?.trimmed, !name.isEmpty
        else { return summary(for: code) }
        return String(localized: "\(name) is not a member of this vault")
    }

    // MARK: - What to do about it

    /// What the user can do about a `code`, under its headline; `nil` when the
    /// headline says it all. `message` is the text that came with it, read
    /// only for the two cases with no code of their own: data written by a
    /// newer version than this one. `onServer` tells the codes the core and
    /// the server share apart, whose cause is elsewhere when the server is
    /// the one refusing.
    static func recovery(for code: String, message: String = "", onServer: Bool = false) -> String? {
        switch code {
        case "insufficient_funds":
            String(localized: "The flow holds less than this and cannot go below zero. Move money into it first, or allow it to go below zero in Setup.")
        case "max_balance_reached":
            String(localized: "The flow would hold more than its cap. Put less into it, or raise the cap in Setup.")
        // The server answers the same for what does not exist and for what
        // the account may not see.
        case "not_found" where onServer:
            String(localized: "The server knows no such user or vault, or this account may not see it. Check the spelling, and that the vault is still shared with you.")
        case "not_found":
            String(localized: "It may have been changed or deleted in the meantime, here or on another Mac. Look at the list again.")
        // The only name the server refuses is a username.
        case "already_exists" where onServer:
            String(localized: "Someone already has that username. Choose another one, or log in if it is yours.")
        case "already_exists":
            String(localized: "It is already there, perhaps in the archive or added from another Mac. If it is a name, choose another one.")
        case "invalid_amount":
            String(localized: "The figure is out of range or not written as a number: use digits and at most two decimals.")
        case "invalid_name":
            String(localized: "The name is empty, reserved, or that of an archived category. Choose another one, or restore the category in Setup.")
        case "invalid_flow":
            String(localized: "Unallocated cannot be renamed, capped or archived, a cap must be above zero, and a flow has to be empty before it is archived.")
        case "currency_mismatch":
            String(localized: "The vault's amounts are all in its own currency.")
        // A page or an answer this core could not read: a command it does not
        // know yet, written by a newer app (`from_json`, `core/src/sync.rs`).
        case "invalid_command" where message.contains("malformed "):
            String(localized: "The server sent something this version cannot read, probably from a newer Sparagne. Update Sparagne on this Mac, then sync again.")
        case "invalid_command":
            String(localized: "Its state does not allow it, perhaps because something changed in the meantime. Look at it again, then retry.")
        case "invalid_cursor":
            String(localized: "The list changed while it was loading. Go to another month and back to read it again.")
        case "storage_error" where onServer:
            String(localized: "The server could not read or write its data. Try again later; if it goes on, whoever runs it should check its log and its free space.")
        // `Core::init`, `core/src/store.rs`.
        case "storage_error" where message.contains("is newer than this core"):
            String(localized: "A newer Sparagne wrote this database. Update Sparagne on this Mac to open it.")
        case "storage_error":
            String(localized: "The database on this Mac could not be read or written. Check the free space on the disk, save a copy with File \u{25B8} Back Up Database\u{2026}, then quit Sparagne and open it again.")
        case "offline":
            String(localized: "Check the connection, and the server address in Account & Server. What you write stays on this Mac until the server answers.")
        case "unauthorized":
            String(localized: "Log in again in Account & Server. Your changes wait on this Mac.")
        // The wait is in the headline (`tooManyAttempts`).
        case "too_many_requests":
            nil
        case "forbidden":
            String(localized: "Your role in this vault does not allow it, or only its owner may do it. The owner can change your role.")
        case "author_mismatch":
            String(localized: "The changes waiting here are signed with another name. Log out and log in again to sign them with this account.")
        case "not_a_member":
            String(localized: "Share the vault with them first, or put the row on someone who belongs to it.")
        case "unknown_user":
            String(localized: "Check the spelling. If they have no account yet, they sign up first: New Account… in Account & Server on their Mac, with this server's address. If the server does not accept new accounts, whoever runs it can add them, with: sparagne-server user add <name>")
        case "invite_invalid":
            String(localized: "Check that the whole link was copied. It may also have been cancelled: ask who sent it for a new one.")
        case "invite_expired":
            String(localized: "Ask who sent it for a new one.")
        // The sender's copy of the list, or a second try of one's own.
        case "invite_used":
            String(localized: "An invite works once. If you just made your account with it, log in with that; otherwise ask who sent it for a new one.")
        case "invites_unsupported":
            String(localized: "Whoever runs it has to update it. Until then, share the vault with a username.")
        case "registration_disabled":
            String(localized: "Ask whoever runs the server to create the account, then log in with it.")
        // A field the server does not take, or a command it does not know.
        case "invalid_request":
            String(localized: "Check what you typed. If it was syncing, the server may be older than this app: whoever runs it should update it.")
        case "invalid_response":
            String(localized: "Check that the address in Account & Server is a Sparagne server's, and that the server and this app are up to date.")
        case "invalid_server_url":
            String(localized: "Correct it in Account & Server: it is written like https://sparagne.example.com.")
        case "server_error":
            String(localized: "Try again later. If it goes on, whoever runs the server should check its log.")
        default:
            String(localized: "Try again. If it happens again, quit Sparagne and open it again.")
        }
    }

    /// The same for an error of the core. `nil` for one the app raised itself
    /// with a sentence of its own ("A capped flow needs a cap amount"), which
    /// is already what the user needs to read: the core's texts carry the
    /// prefix or the ending of their `Display` (`core/src/error.rs`).
    static func recovery(for error: DomainError) -> String? {
        let isCores = switch error {
        case .InvalidCommand(let message): message.hasPrefix("invalid command: ")
        case .InvalidAmount(let message): message.hasPrefix("invalid amount: ")
        case .NotFound(let message): message.hasSuffix(" not found")
        default: true
        }
        return isCores ? recovery(for: error.code, message: error.message) : nil
    }

    /// The same for a line of the quick-add, by the grammar's own rules
    /// (`core/src/quick_add.rs`).
    static func recovery(for error: QuickAddError) -> String? {
        switch error {
        case .EmptyInput, .MissingAmount:
            String(localized: "The amount comes first, after its sign or its word if there is one: -12.50 pizza, refund 20 shoes")
        case .InvalidAmount:
            String(localized: "Write it above zero, with at most two decimals and nothing between the thousands: 1250.50")
        case .DuplicateMarker:
            String(localized: "A line takes one # category, one @ wallet, one > flow and one ! person; a transfer takes two @ or two >.")
        // `entrata -12` (`sign_against_word`).
        case .MarkerNotAllowed(let message) where message.contains("already says the kind"):
            String(localized: "The word before the amount already says the kind: leave the sign out, or write the word for the kind you mean.")
        case .MarkerNotAllowed:
            String(localized: "tw> takes two @ wallets, tf> takes two > flows, and neither takes a category or a person.")
        case .MissingTransferTarget:
            String(localized: "Say where the money leaves and where it goes: tw> 100 @bank @cash, or tf> 50 >unallocated >groceries")
        case .InvalidDate:
            String(localized: "Write the day as 5/9, 5/9/2026, 2026-09-05, yesterday or -3d.")
        case .DuplicateDate:
            String(localized: "Leave only one on the line.")
        case .AmbiguousName:
            String(localized: "Choose one, or type more of its name.")
        case .UnknownName(let kind, _) where kind == "person":
            String(localized: "Check the spelling: a part of the name is enough.")
        case .UnknownName:
            String(localized: "Check the spelling: a part of the name is enough. Archived ones do not count.")
        case .SameTarget:
            String(localized: "A transfer needs two different ones.")
        case .Domain(let code, let message):
            recovery(for: code, message: message)
        }
    }

    /// The text under a headline: what to do, then the `details` as they came.
    /// With nothing to add to them the details stand alone, being the app's
    /// or the system's own words then.
    static func explained(_ recovery: String?, details: String?) -> String? {
        let details = details.flatMap { $0.isEmpty ? nil : $0 }
        guard let recovery else { return details }
        guard let details else { return recovery }
        return "\(recovery)\n\(String(localized: "Details: \(details)"))"
    }

    /// Why the database could not be opened, for the window that has nothing
    /// else to show: no menu can back it up then.
    static func launchFailure(_ error: Error) -> String {
        guard let error = error as? DomainError else { return error.localizedDescription }
        let isNewer = error.message.contains("is newer than this core")
        let recovery = isNewer
            ? recovery(for: error)
            : String(localized: "Check the free space on the disk, then quit Sparagne and open it again. If it goes on, restore your last backup.")
        return explained(recovery, details: error.message) ?? error.message
    }

    // MARK: - For the sheets

    /// The headline a sheet shows for an error it caught: a server's or the
    /// core's code in words, and the system's own description for anything
    /// else.
    static func headline(for error: Error) -> String {
        switch error {
        case let error as ServerError: error.summary
        case let error as DomainError: summary(for: error.code)
        default: error.localizedDescription
        }
    }

    /// The text under `headline(for:)`: what to do, and the server's or the
    /// core's own words after it; nothing for any other error, whose headline
    /// already says all it has.
    static func detail(for error: Error) -> String? {
        switch error {
        // Status 0 never reached a server: the core's refusal of what one
        // sent (`SyncEngine.asServerError`), or no answer at all.
        case let error as ServerError:
            explained(
                error.isRateLimited ? nil : recovery(for: error.code, message: error.message, onServer: error.status != 0),
                details: error.detail
            )
        case let error as DomainError: explained(recovery(for: error), details: error.message)
        default: nil
        }
    }

    /// Headline and detail in one text, a line each, for a place that has
    /// only one.
    static func text(for error: Error) -> String {
        let headline = headline(for: error)
        return detail(for: error).map { "\(headline)\n\($0)" } ?? headline
    }

    /// A person cell or a `!name` that matches nobody who may be named on a
    /// row (`AppStore.assignablePeople`).
    static func unknownPerson(_ name: String) -> String {
        String(localized: "Unknown person: \(name)")
    }

    /// An `ambiguous_name` that came from a `!name`: the candidates the alert
    /// offers are people, not categories or wallets.
    static var ambiguousPerson: String { String(localized: "Which person did you mean?") }

    /// The status once the server stopped accepting the session's token.
    static var sessionExpired: String { String(localized: "Session expired — log in again") }

    /// A `401` from `POST /auth/login`: the server answers the same for an
    /// unknown user and a wrong password, and so does the app.
    static var wrongCredentials: String { String(localized: "Wrong username or password") }

    /// A `429` from the login or register limits. `Retry-After` is in
    /// seconds; people think in minutes, rounded up so "try again" is never
    /// too early.
    static func tooManyAttempts(retryAfter seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return summary(for: "too_many_requests") }
        let minutes = (seconds + 59) / 60
        return String(localized: "Too many attempts. Try again in \(minutes) minutes.")
    }
}
