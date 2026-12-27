import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// What a sheet says about an error it caught: the same words the sheets
/// wrote by hand, whatever kind the error is. The codes' own headlines are
/// `ErrorMessagesTests`, in `AppStoreTests.swift`.
struct ErrorHeadlineTests {
    private nonisolated struct Unknown: LocalizedError {
        var errorDescription: String? { "The disk is full" }
    }

    @Test("A server error reads as its code's headline, what to do and the server's own words under it")
    func serverError() throws {
        let error = ServerError(status: 403, code: "forbidden", message: "viewers cannot push")
        #expect(ErrorMessages.headline(for: error) == String(localized: "You are not allowed to do that"))
        #expect(ErrorMessages.headline(for: error) == error.summary)
        let detail = try #require(ErrorMessages.detail(for: error))
        let recovery = try #require(ErrorMessages.recovery(for: "forbidden"))
        #expect(detail == "\(recovery)\n\(String(localized: "Details: \("viewers cannot push")"))")
        #expect(ErrorMessages.text(for: error) == "\(error.summary)\n\(detail)")
    }

    @Test("A rate limit says when to try again and nothing under it")
    func rateLimit() {
        let error = ServerError(status: 429, code: "too_many_requests", message: "retry in 120 seconds", retryAfter: 120)
        #expect(ErrorMessages.headline(for: error) == ErrorMessages.tooManyAttempts(retryAfter: 120))
        #expect(ErrorMessages.detail(for: error) == nil)
        #expect(ErrorMessages.text(for: error) == ErrorMessages.tooManyAttempts(retryAfter: 120))
    }

    @Test("A domain error reads as its code's headline, what to do and the core's message under it")
    func domainError() throws {
        let error = DomainError.InsufficientFunds(message: "balance 10, needs 25")
        #expect(ErrorMessages.headline(for: error) == String(localized: "Not enough money"))
        let detail = try #require(ErrorMessages.detail(for: error))
        let recovery = try #require(ErrorMessages.recovery(for: "insufficient_funds"))
        #expect(detail == "\(recovery)\n\(String(localized: "Details: \("balance 10, needs 25")"))")
        #expect(AppError(error).explanation == detail)
        #expect(AppError(error).message == "balance 10, needs 25")
    }

    @Test("Any other error is its own description, with nothing under it")
    func unknownError() {
        #expect(ErrorMessages.headline(for: Unknown()) == "The disk is full")
        #expect(ErrorMessages.detail(for: Unknown()) == nil)
        #expect(ErrorMessages.text(for: Unknown()) == "The disk is full")
    }

    @Test("A sentence the app wrote itself is what the user reads, not a detail")
    func appsOwnWords() {
        let error = DomainError.InvalidCommand(message: "Pick a flow for the line")
        #expect(ErrorMessages.recovery(for: error) == nil)
        #expect(AppError(error).explanation == "Pick a flow for the line")
        #expect(AppError(code: "forbidden", message: "Read only").explanation == "Read only")
        // The same case from the core carries its `Display` prefix.
        let core = DomainError.InvalidCommand(message: "invalid command: flow is already archived")
        #expect(ErrorMessages.recovery(for: core) == ErrorMessages.recovery(for: "invalid_command"))
    }

    @Test("A code the server shares with the core says what is true of the server")
    func serverSide() {
        for code in ["not_found", "already_exists", "storage_error"] {
            #expect(ErrorMessages.recovery(for: code, onServer: true) != ErrorMessages.recovery(for: code))
        }
        // The core's own refusal of what the server sent has no status.
        let local = ServerError(status: 0, code: "not_found", message: "flow not found")
        #expect(ErrorMessages.detail(for: local) == ErrorMessages.explained(
            ErrorMessages.recovery(for: "not_found"), details: "flow not found"
        ))
    }

    @Test("Data from a newer Sparagne says to update this Mac, not to retry")
    func newerVersions() {
        let database = DomainError.Storage(message: "storage error: database schema version 99 is newer than this core (12)")
        #expect(ErrorMessages.recovery(for: database) != ErrorMessages.recovery(for: "storage_error"))
        #expect(ErrorMessages.launchFailure(database) == ErrorMessages.detail(for: database))
        let page = DomainError.InvalidCommand(message: "invalid command: malformed pull response: unknown variant `x`")
        #expect(ErrorMessages.recovery(for: page) != ErrorMessages.recovery(for: "invalid_command"))
    }

    @Test("A refused change says what to do, and keeps the app's own words when this Mac refused it")
    func refusedChange() {
        func reason(_ code: String, _ message: String) -> String {
            let command = RejectedCommand(commandId: UUID().uuidString, kind: "expense", code: code, message: message)
            return RejectedEntry(vaultId: UUID().uuidString, vaultName: "Casa", command: command).reason
        }
        #expect(reason("forbidden", SyncEngine.readOnlyMessage) == SyncEngine.readOnlyMessage)
        #expect(reason("not_found", SyncEngine.noLongerSharedMessage) == SyncEngine.noLongerSharedMessage)
        let refused = reason("insufficient_funds", "no room")
        #expect(refused.hasPrefix(ErrorMessages.recovery(for: "insufficient_funds") ?? "?"))
        #expect(refused.hasSuffix("no room"))
    }

    @Test("Every way a quick-add line can be wrong says how to write it")
    func quickAdd() {
        let errors: [QuickAddError] = [
            .EmptyInput(message: ""), .MissingAmount(message: ""), .InvalidAmount(message: ""),
            .DuplicateMarker(message: ""), .MarkerNotAllowed(message: ""), .MissingTransferTarget(message: ""),
            .InvalidDate(message: ""), .DuplicateDate(message: ""), .AmbiguousName(name: "c", candidates: []),
            .UnknownName(kind: "wallet", name: "c"), .UnknownName(kind: "person", name: "c"), .SameTarget(message: ""),
        ]
        for error in errors {
            #expect(ErrorMessages.recovery(for: error)?.isEmpty == false, "nothing to do for \(error.code)")
        }
        let wrapped = QuickAddError.Domain(code: "not_found", message: "flow not found")
        #expect(ErrorMessages.recovery(for: wrapped) == ErrorMessages.recovery(for: "not_found"))
        let unknown = AppError(QuickAddError.UnknownName(kind: "wallet", name: "banca"))
        #expect(unknown.summary == String(localized: "No wallet matches “\("banca")”"))
    }
}
