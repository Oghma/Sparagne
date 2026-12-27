import Foundation
import SparagneCore

extension LoanWarning {
    /// Information rather than a problem: fixed parts above a shorter last
    /// installment are what a loan ending early gives. The table leaves it
    /// out of its warning icon; the inspector says it quietly.
    var isInformation: Bool {
        if case .fixedPartsAboveInstallment = self { true } else { false }
    }
}

/// What the Patrimonio reads off a loan beside the core's overview: the rate
/// in force, whether it ever changed, and, for an archived loan the overview
/// leaves out, the same figures worked out from its schedule.
enum LoanFacts {
    /// The TAN in force today: the last rate change dated on or before
    /// today, else the terms'. The events come by date, so the last one that
    /// qualifies wins.
    static func currentRate(_ loan: LoanView, today: NaiveDate) -> UInt32 {
        var rate = loan.terms.annualRatePpm
        for view in loan.events {
            if case .rateChange(let date, let ppm, _) = view.event, date <= today {
                rate = ppm
            }
        }
        return rate
    }

    /// A loan with a rate change is a variable-rate one, the «variabile» tag.
    static func isVariable(_ loan: LoanView) -> Bool {
        loan.events.contains { if case .rateChange = $0.event { true } else { false } }
    }

    /// The rate each rate change replaced, by event id: `3,25% → 2,85%`.
    static func previousRates(_ loan: LoanView) -> [Uuid: UInt32] {
        var rate = loan.terms.annualRatePpm
        var previous: [Uuid: UInt32] = [:]
        for view in loan.events {
            if case .rateChange(_, let ppm, _) = view.event {
                previous[view.id] = rate
                rate = ppm
            }
        }
        return previous
    }

    /// The overview of a loan the core's leaves out (an archived one), from
    /// its schedule, as of `today`: the installments due on or before it are
    /// paid. No template is compared and no warning repeated: an archived
    /// loan is only looked back on.
    static func overview(of loan: LoanView, schedule: LoanSchedule, today: NaiveDate) -> LoanOverview {
        let paid = schedule.rows.filter { $0.dueDate <= today }
        let left = schedule.rows.dropFirst(paid.count)
        let residual = residual(on: today, of: loan, schedule: schedule)
        let next = left.first
        return LoanOverview(
            loanId: loan.id,
            residual: residual,
            paidCount: UInt32(paid.count),
            totalCount: UInt32(schedule.rows.count),
            nextDue: next?.dueDate,
            nextPayment: next.map { $0.payment + $0.fee },
            capitalRepaid: loan.terms.principal - residual,
            interestPaid: paid.reduce(0) { $0 + $1.interest },
            interestLeft: left.reduce(0) { $0 + $1.interest },
            endDate: schedule.rows.last?.dueDate,
            taegPpm: schedule.taegPpm,
            totalCost: schedule.totalCost,
            payers: [],
            registeredMonths: nil,
            registeredAmount: 0,
            dueAmount: paid.reduce(0) { $0 + $1.payment + $1.fee },
            warnings: []
        )
    }

    /// The debt left on `date`, before any event added on that day: the
    /// residual after the last installment due by then and the events of its
    /// stretch, which a new event follows, its id being the latest.
    static func residual(on date: NaiveDate, of loan: LoanView, schedule: LoanSchedule) -> Int64 {
        schedule.rows.last { $0.dueDate <= date }?.residual ?? opening(loan, schedule: schedule)
    }

    /// The debt before the first installment: the principal, less the
    /// early repayments made before it. Nothing once they paid it all.
    static func opening(_ loan: LoanView, schedule: LoanSchedule) -> Int64 {
        let before = Set(schedule.eventIdsBeforeFirst)
        let repaid = loan.events.reduce(Int64(0)) { sum, view in
            guard before.contains(view.id), case .prepayment(_, let amount, _, _) = view.event else { return sum }
            return sum + amount
        }
        return max(loan.terms.principal - repaid, 0)
    }
}

/// One line of the «Prestiti e mutui» table.
struct LoanRow: Identifiable, Equatable, Sendable {
    let id: Uuid
    let name: String
    let archived: Bool
    /// It has a rate change: the «variabile» tag.
    let variable: Bool
    /// Nothing left to pay: the «estinto» tag.
    let paidOff: Bool
    /// The next installment with its fee; a loan with none left shows its
    /// last one. `nil` when nothing is known of it.
    let installment: Int64?
    /// The TAN in force today.
    let rate: UInt32
    /// Installments due by today, of `total`.
    let paid: UInt32?
    let total: UInt32?
    let residual: Int64?
    /// The last installment's due date.
    let end: NaiveDate?
    /// What the warning icon says; empty for an archived loan, and without
    /// the information-only ones (`LoanWarning.isInformation`). What the payers
    /// recorded is no warning: history older than the vault, skipped months and
    /// edited rows are normal, and the inspector says it as information.
    let warnings: [LoanWarning]

    /// How much of the schedule is behind: the meter under `paid/total`.
    var progress: Double? {
        guard let paid, let total, total > 0 else { return nil }
        return Double(paid) / Double(total)
    }

    /// The loans as the table lists them: the running ones in the vault's
    /// order (by name), then the archived ones. `overview` covers the
    /// running loans; `schedules` stands in for the ones it leaves out,
    /// when the tab has loaded theirs.
    static func rows(
        loans: [LoanView],
        overview: [LoanOverview],
        schedules: [Uuid: LoanSchedule],
        today: NaiveDate
    ) -> [LoanRow] {
        let byLoan = Dictionary(overview.map { ($0.loanId, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = loans.filter { !$0.archived } + loans.filter(\.archived)
        return ordered.map { loan in
            let schedule = schedules[loan.id]
            let figures = byLoan[loan.id] ?? schedule.map { LoanFacts.overview(of: loan, schedule: $0, today: today) }
            let last = schedule?.rows.last.map { $0.payment + $0.fee }
            let contract: Int64? = if case .contract(let amount) = loan.terms.installment {
                amount + loan.terms.installmentFee
            } else {
                nil
            }
            return LoanRow(
                id: loan.id,
                name: loan.name,
                archived: loan.archived,
                variable: LoanFacts.isVariable(loan),
                paidOff: figures.map { $0.residual == 0 } ?? false,
                installment: figures?.nextPayment ?? last ?? contract,
                rate: LoanFacts.currentRate(loan, today: today),
                paid: figures?.paidCount,
                total: figures?.totalCount,
                residual: figures?.residual,
                end: figures?.endDate,
                warnings: loan.archived ? [] : (figures?.warnings ?? []).filter { !$0.isInformation }
            )
        }
    }
}
