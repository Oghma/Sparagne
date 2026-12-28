import Foundation
import SparagneCore

/// Why a savings plan cannot be saved.
enum HoldingPlanDraftError: DraftError, Equatable, Sendable {
    enum Field: Equatable, Sendable { case amount, day, end }

    case amount
    case day
    case end

    var faultyField: Field? {
        switch self {
        case .amount: .amount
        case .day: .day
        case .end: .end
        }
    }

    var message: String {
        switch self {
        case .amount: String(localized: "Type how much each installment is, like 100,00")
        case .day: String(localized: "The day goes from 1 to 31")
        case .end: String(localized: "The plan cannot end before it starts")
        }
    }
}

/// «Piano di accumulo» as typed: the same amount every month.
struct HoldingPlanDraft: Equatable, Sendable {
    var amount = ""
    /// 1 to 31; a shorter month has it on its last day.
    var day: Int
    var start: NaiveDate
    var hasEnd = false
    var end: NaiveDate
    /// A change leaves a paused plan paused.
    private var pausedFrom: NaiveDate?

    /// A new one starts today, on today's day: nothing of the past is due.
    init(today: NaiveDate = CoreDate.day(Date())) {
        day = NaiveDay.components(today)?.day ?? 1
        start = today
        end = NaiveDay.adding(365, to: today) ?? today
    }

    init(_ plan: HoldingPlan) {
        amount = LedgerMoney.editableWithComma(plan.amount)
        day = Int(plan.day)
        start = plan.startDate
        hasEnd = plan.endDate != nil
        end = plan.endDate ?? NaiveDay.adding(365, to: max(plan.startDate, CoreDate.day(Date()))) ?? plan.startDate
        pausedFrom = plan.pausedFrom
    }

    func plan(currency: Currency = .eur) -> Result<HoldingPlan, HoldingPlanDraftError> {
        Result { () throws(HoldingPlanDraftError) in
            guard let amount = MoneyInput.amount(amount, currency: currency), amount > 0 else { throw .amount }
            guard let day = UInt8(exactly: day), (1...31).contains(day) else { throw .day }
            guard !hasEnd || end >= start else { throw .end }
            return HoldingPlan(
                amount: amount,
                day: day,
                startDate: start,
                endDate: hasEnd ? end : nil,
                pausedFrom: pausedFrom
            )
        }
    }

    /// How many installments up to `today` the plan would have wait at once on
    /// `holding`, the months already recorded or skipped left out.
    func backlog(of holding: HoldingView, today: NaiveDate = CoreDate.day(Date())) -> Int {
        guard case .success(let plan) = plan() else { return 0 }
        return plan.undecided(on: holding, from: plan.startDate).count { $0 <= today && $0 < plan.pausedFrom ?? "9999" }
    }
}

extension HoldingPlanDraft: TypedDraft {
    typealias Failure = HoldingPlanDraftError

    func typed(_ field: HoldingPlanDraftError.Field) -> String? {
        field == .amount ? amount : nil
    }

    func problem(currency: Currency = .eur) -> DraftNote? {
        guard case .failure(let error) = plan(currency: currency) else { return nil }
        return note(on: error)
    }
}

extension HoldingPlan {
    /// The core's schedule for it.
    var schedule: Schedule {
        Schedule(frequency: .monthly(day: day), interval: 1, startDate: startDate, endDate: endDate)
    }

    /// The due dates from `first` on, the ones ahead included, in a month of
    /// `holding` neither recorded nor skipped: an installment is known by its
    /// month (`core/src/holding.rs`).
    func undecided(on holding: HoldingView, from first: NaiveDate) -> [NaiveDate] {
        let decided = Set((holding.operations.compactMap(\.planDate) + holding.skipped).map { $0.prefix(7) })
        let dates = (try? scheduleOccurrences(schedule: schedule, from: first, limit: 600)) ?? []
        return dates.filter { !decided.contains($0.prefix(7)) }
    }

    /// `"100,00 € · ogni mese il giorno 5"`.
    func describe() -> String {
        "\(WealthText.euro(amount)) \u{00B7} \(ScheduleFormatting.describe(schedule))"
    }
}
