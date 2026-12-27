import Foundation
import SparagneCore

/// The cells a line is typed into. `allocation` is the empty line's SALDO,
/// which is the opening allocation and exists nowhere else.
enum EnvelopeField: Hashable, CaseIterable {
    case name
    case type
    case cap
    case negative
    case allocation

    /// Where the caret goes when this cell is clicked. TIPO and NEG are a
    /// menu and a button, so they send it to NOME.
    var caret: EnvelopeField {
        switch self {
        case .type, .negative: .name
        default: self
        }
    }
}

// MARK: - The three kinds of cap

/// `FlowMode` as the TIPO column reads it: which kind of cap, with the amount apart.
enum EnvelopeCapKind: String, CaseIterable, Identifiable {
    case none
    case net
    case income

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: String(localized: "None")
        case .net: String(localized: "On balance")
        case .income: String(localized: "On income")
        }
    }

    /// What the kind limits, on hover.
    var meaning: String {
        switch self {
        case .none: String(localized: "No limit to what the flow holds")
        case .net: ControlHint.balanceCap
        case .income: ControlHint.incomeCap
        }
    }

    var isCapped: Bool { self != .none }

    init(_ mode: FlowMode) {
        switch mode {
        case .unlimited: self = .none
        case .netCapped: self = .net
        case .incomeCapped: self = .income
        }
    }

    func mode(cap: Int64) -> FlowMode {
        switch self {
        case .none: .unlimited
        case .net: .netCapped(cap: cap)
        case .income: .incomeCapped(cap: cap)
        }
    }

    static func cap(of mode: FlowMode) -> Int64? {
        switch mode {
        case .unlimited: nil
        case .netCapped(let cap), .incomeCapped(let cap): cap
        }
    }
}

// MARK: - The draft behind an edited line

/// A cell that refused what was typed. The table reports `underlying`, which
/// carries the core's own message, and puts the focus back on `field`.
struct EnvelopeDraftError: CellDraftError {
    typealias Field = EnvelopeField

    let field: EnvelopeField
    let underlying: Error
}

/// What only an `UpdateFlow` needs to say: the fields that actually changed.
struct EnvelopePatch: Equatable {
    var name: String?
    var mode: FlowMode?
    var allowNegative: Bool?

    var isEmpty: Bool { name == nil && mode == nil && allowNegative == nil }
}

/// The text and the choices in the cells of the line being edited, strings until it commits.
struct EnvelopeDraft: Equatable {
    var name = ""
    var kind: EnvelopeCapKind = .none
    var cap = ""
    var allowNegative = false
    /// Only the empty line has one: the opening allocation from Unallocated.
    var allocation = ""

    init() {}

    init(flow: FlowView) {
        name = flow.name
        kind = EnvelopeCapKind(flow.mode)
        cap = EnvelopeCapKind.cap(of: flow.mode).map(LedgerMoney.editable) ?? ""
        allowNegative = flow.allowNegative
    }

    /// The diff against the envelope as it is stored: only the cells that
    /// changed. An emptied NOME leaves the name alone, the way the ledger
    /// treats an emptied amount: clearing a cell is not a way to say "nothing".
    func patch(against flow: FlowView, currency: Currency) throws -> EnvelopePatch {
        var patch = EnvelopePatch()

        let trimmed = name.trimmed
        if !trimmed.isEmpty, trimmed != flow.name { patch.name = trimmed }

        let mode = try resolvedMode(currency: currency)
        if mode != flow.mode { patch.mode = mode }

        if allowNegative != flow.allowNegative { patch.allowNegative = allowNegative }
        return patch
    }

    /// The fields of a new envelope, resolved and parsed. `nil` when NOME is
    /// still blank: ↩ on an empty line is not an error, it is nothing.
    func envelope(
        currency: Currency
    ) throws -> (name: String, mode: FlowMode, allowNegative: Bool, allocation: Int64)? {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { return nil }
        let mode = try resolvedMode(currency: currency)
        let opening = try amount(allocation, in: .allocation, currency: currency) ?? 0
        return (name: trimmed, mode: mode, allowNegative: allowNegative, allocation: opening)
    }

    /// TIPO and TETTO read together: a capped kind without an amount, or an
    /// amount the core's parser refuses, is a mistake in the TETTO cell.
    func resolvedMode(currency: Currency) throws -> FlowMode {
        guard kind.isCapped else { return .unlimited }
        guard let parsed = try amount(cap, in: .cap, currency: currency) else {
            throw EnvelopeDraftError(
                field: .cap,
                underlying: DomainError.InvalidCommand(
                    message: String(localized: "A capped flow needs a cap amount")
                )
            )
        }
        return kind.mode(cap: parsed)
    }

    /// Money as `LedgerMoney.cell` reads it; `nil` for an empty cell.
    /// Failures are tagged with the cell they came from so the table can send
    /// the focus back there.
    private func amount(_ text: String, in field: EnvelopeField, currency: Currency) throws -> Int64? {
        do {
            return try LedgerMoney.cell(text, currency: currency)
        } catch {
            throw EnvelopeDraftError(field: field, underlying: error)
        }
    }
}
