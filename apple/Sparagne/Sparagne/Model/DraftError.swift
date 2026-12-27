import Foundation
import SparagneCore

/// Why a draft cannot be saved, whatever the shape of the error that says
/// so: the field to point at, the words, and whether they are guidance on a
/// form still incomplete or a mistake.
protocol DraftError: Error {
    associatedtype Field

    /// The field at fault; `nil` when it is about the whole form. Named apart
    /// from the errors' own `field`, which is never `nil`.
    var faultyField: Field? { get }
    /// Already localized; empty when there is nothing to say.
    var message: String { get }
    /// Something still missing, by the error alone. A field left empty is
    /// guidance too, which only its draft knows (`TypedDraft.note(on:)`).
    var isGuidance: Bool { get }
}

extension DraftError {
    var isGuidance: Bool { false }
}

/// An error that only says where another one, `underlying`, comes from.
protocol WrappingError: Error {
    var underlying: Error { get }
}

/// A cell of a table that refused what was typed: the table reports
/// `underlying`, which carries the core's own message, and puts the focus
/// back on `field`.
struct CellDraftError<Field: Sendable>: DraftError, WrappingError {
    let field: Field
    let underlying: Error

    init(field: Field, underlying: Error) {
        self.field = field
        self.underlying = underlying
    }

    /// A refusal of the table's own, in the shape of the core's.
    init(_ field: Field, _ message: String) {
        self.init(field: field, underlying: DomainError.InvalidCommand(message: message))
    }

    var faultyField: Field? { field }
    var message: String { ErrorMessages.text(for: underlying) }
}

extension Error {
    /// What to report: the error under a cell's, or the error itself.
    var reported: Error { (self as? any WrappingError)?.underlying ?? self }
}

/// The line at the left of a form's footer (`FormFooterNote`): in grey what
/// is missing or what saving does, in red what is wrong.
struct DraftNote: Equatable {
    let text: String
    let isMistake: Bool

    init(_ text: String) {
        self.text = text
        isMistake = false
    }

    /// `nil` for an error without words.
    init?(_ error: some DraftError, isGuidance: Bool? = nil) {
        guard !error.message.isEmpty else { return nil }
        text = error.message
        isMistake = !(isGuidance ?? error.isGuidance)
    }
}

/// A draft that can say what its fields hold.
protocol TypedDraft {
    associatedtype Failure: DraftError

    /// The text typed in `field`; `nil` for a field that is not typed.
    func typed(_ field: Failure.Field) -> String?
}

extension TypedDraft {
    /// `error` in the footer's words. On a field still empty it is guidance,
    /// not a mistake.
    func note(on error: Failure) -> DraftNote? {
        let isBlank = error.faultyField.flatMap(typed)?.isBlank ?? false
        return DraftNote(error, isGuidance: isBlank || error.isGuidance)
    }
}
