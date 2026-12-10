import Foundation
import SparagneCore

/// Why a payers list cannot be saved.
enum PayersDraftError: Error, Equatable, Sendable {
    /// More templates than the core takes (8).
    case count
    /// A row without a template, or a template twice.
    case template
    /// A share or an amount that does not read, or is not above zero.
    case part
    /// Without «il resto», the shares do not make 100%; with it, they make
    /// 100% or more.
    case sum
    /// More than one row takes «il resto».
    case rest
}

/// «Chi paga le rate» as typed in the loan sheet: one row per expense
/// template with its part of every installment, a percentage, a fixed
/// amount or what the others leave.
///
/// Placeholder: validation, pre-fill and the parts preview are not written
/// yet.
struct PayersDraft: Equatable, Sendable {
    enum PartKind: Equatable, Sendable {
        /// A percentage of what the fixed parts leave.
        case share
        /// A fixed amount.
        case fixed
        /// What the others leave.
        case rest
    }

    struct Row: Equatable, Sendable, Identifiable {
        var id = UUID()
        /// `nil` until a template is picked.
        var recurringId: Uuid?
        var kind: PartKind = .rest
        /// The percentage or the amount as typed; unused for `.rest`.
        var text = ""
    }

    var rows: [Row] = []

    init() {}

    /// The saved payers, as they are.
    init(payers: [LoanPayer]) {
        rows = payers.map { payer in
            switch payer.part {
            case .share(let bp): Row(recurringId: payer.recurringId, kind: .share, text: String(bp))
            case .fixed(let amount): Row(recurringId: payer.recurringId, kind: .fixed, text: String(amount))
            case .rest: Row(recurringId: payer.recurringId, kind: .rest)
            }
        }
    }

    /// The list `SetLoanPayers` takes, or why not.
    func payers() -> Result<[LoanPayer], PayersDraftError> {
        .failure(.sum)
    }

    /// Each row's part of an installment of `installment`, as the core would
    /// split it; `nil` for a row that does not read yet.
    func parts(of installment: Int64) -> [Int64?] {
        rows.map { _ in nil }
    }
}
