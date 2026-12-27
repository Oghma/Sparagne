import Foundation
import SparagneCore

/// Why a payers list cannot be saved.
enum PayersDraftError: DraftError, Equatable, Sendable {
    /// More templates than the core takes (8).
    case count
    /// A row without a template, or a template twice.
    case template
    /// A share or an amount that does not read, or is not above zero.
    case part
    /// Without «il resto», the shares do not make 100% (or a fixed amount
    /// has nobody to take what it leaves); with it, they make 100% or more.
    case sum
    /// More than one row takes «il resto».
    case rest

    var faultyField: Never? { nil }

    var message: String {
        switch self {
        case .count: String(localized: "A loan has at most 8 payers")
        case .template: String(localized: "Choose a recurring entry for each payer, each once")
        case .part: String(localized: "Type each part above zero: a percentage or an amount")
        case .sum: String(localized: "Without \u{00AB}the rest\u{00BB} the percentages make 100%; with it, less than 100%")
        case .rest: String(localized: "Only one payer takes \u{00AB}the rest\u{00BB}")
        }
    }
}

/// «Chi paga le rate» as typed in the loan sheet: one row per expense
/// template with its part of every installment, a percentage, a fixed
/// amount or what the others leave. Payers say whose template records how
/// much; who owns the loan is «Intestato a».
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

    /// The core takes at most eight payers.
    static let maxPayers = 8

    init() {}

    /// The saved payers, as they are typed: a share in percent (`"21,8"`), a
    /// fixed part as an amount (`"790,00"`).
    init(payers: [LoanPayer]) {
        rows = payers.map { payer in
            switch payer.part {
            case .share(let bp): Row(recurringId: payer.recurringId, kind: .share, text: AllocationPercent.text(bp))
            case .fixed(let amount): Row(recurringId: payer.recurringId, kind: .fixed, text: LedgerMoney.bare(amount))
            case .rest: Row(recurringId: payer.recurringId, kind: .rest)
            }
        }
    }

    /// The list `SetLoanPayers` takes, or why not, checked as the core
    /// checks it (`core/src/loan/payers.rs`). No row is no payer. One row
    /// pays the whole installment whatever its part says: it takes the rest.
    /// Several: at most eight, each its own template, at most one «il
    /// resto», each part above zero; with the rest the shares make less than
    /// 100%, without it the rows are shares making exactly 100%.
    func payers(currency: Currency = .eur) -> Result<[LoanPayer], PayersDraftError> {
        guard !rows.isEmpty else { return .success([]) }
        guard rows.count <= Self.maxPayers else { return .failure(.count) }
        let templates = rows.compactMap(\.recurringId)
        guard templates.count == rows.count, Set(templates).count == templates.count else { return .failure(.template) }
        if rows.count == 1 { return .success([LoanPayer(recurringId: templates[0], part: .rest)]) }
        guard rows.filter({ $0.kind == .rest }).count <= 1 else { return .failure(.rest) }
        var payers: [LoanPayer] = []
        var shares: UInt32 = 0
        for (row, template) in zip(rows, templates) {
            let part: PayerPart
            switch row.kind {
            case .rest:
                part = .rest
            case .share:
                guard let bp = OwnersDraft.basisPoints(row.text), bp > 0 else { return .failure(.part) }
                shares += bp
                part = .share(bp: bp)
            case .fixed:
                guard let amount = MoneyInput.amount(row.text, currency: currency), amount > 0 else {
                    return .failure(.part)
                }
                part = .fixed(amount: amount)
            }
            payers.append(LoanPayer(recurringId: template, part: part))
        }
        let hasRest = rows.contains { $0.kind == .rest }
        let hasFixed = rows.contains { $0.kind == .fixed }
        if hasRest {
            guard shares < AllocationPercent.full else { return .failure(.sum) }
        } else {
            guard !hasFixed, shares == AllocationPercent.full else { return .failure(.sum) }
        }
        return .success(payers)
    }

    /// Each row's part of an installment of `installment`, as the core
    /// would split it; all `nil` while the list does not read.
    func parts(of installment: Int64, currency: Currency = .eur) -> [Int64?] {
        guard case .success(let payers) = payers(currency: currency) else { return rows.map { _ in nil } }
        return Self.split(installment, among: payers)
    }

    /// `due` split among `payers` as the core splits it
    /// (`loan::payers::parts`): the fixed parts in order, each taking at
    /// most what is left; the shares of what they leave, rounded down; the
    /// rest what is left after them. Without a rest the cents the rounding
    /// leaves go one each to the largest remainders, ties to the earlier
    /// payer. The parts sum to `due`.
    static func split(_ due: Int64, among payers: [LoanPayer]) -> [Int64] {
        var out = [Int64](repeating: 0, count: payers.count)
        var left = max(due, 0)
        for (index, payer) in payers.enumerated() {
            if case .fixed(let amount) = payer.part {
                let take = min(max(amount, 0), left)
                out[index] = take
                left -= take
            }
        }
        let afterFixed = left
        var remainders: [(remainder: Int64, index: Int)] = []
        for (index, payer) in payers.enumerated() {
            if case .share(let bp) = payer.part {
                let product = afterFixed.multipliedFullWidth(by: Int64(bp))
                let (whole, remainder) = Int64(AllocationPercent.full).dividingFullWidth(product)
                out[index] = whole
                left = max(left - whole, 0)
                remainders.append((remainder, index))
            }
        }
        if let rest = payers.firstIndex(where: { $0.part == .rest }) {
            out[rest] = left
            return out
        }
        remainders.sort { $0.remainder != $1.remainder ? $0.remainder > $1.remainder : $0.index < $1.index }
        let takers = remainders.isEmpty ? (payers.isEmpty ? [] : [payers.count - 1]) : remainders.map(\.index)
        var turn = 0
        while left > 0, !takers.isEmpty {
            out[takers[turn % takers.count]] += 1
            left -= 1
            turn += 1
        }
        return out
    }

    /// The list with row `index` filled in, as a payer joins or its
    /// template changes before its part is typed; the other rows stay as
    /// they are. With no other row taking the rest, it takes it. Else, when
    /// every template's own amount is known and they add up to
    /// `installment`, it keeps its amount as a fixed part: the standing
    /// orders as they are (790,00 fixed beside the rest). Else an equal
    /// share. Nothing changes for a row without a template, or alone.
    func filling(_ index: Int, amounts: [Uuid: Int64], installment: Int64?) -> PayersDraft {
        guard rows.count >= 2, rows.indices.contains(index), rows[index].recurringId != nil else { return self }
        var filled = self
        let othersRest = rows.indices.contains { $0 != index && rows[$0].kind == .rest }
        let known = rows.compactMap { $0.recurringId.flatMap { amounts[$0] } }
        if !othersRest {
            filled.rows[index].kind = .rest
            filled.rows[index].text = ""
        } else if let installment, known.count == rows.count, known.reduce(0, +) == installment {
            filled.rows[index].kind = .fixed
            filled.rows[index].text = LedgerMoney.bare(known[index])
        } else {
            filled.rows[index].kind = .share
            filled.rows[index].text = AllocationPercent.text(AllocationPercent.full / UInt32(rows.count))
        }
        return filled
    }

    /// The templates of the rows, in order, without the empty ones.
    var templates: [Uuid] { rows.compactMap(\.recurringId) }
}
