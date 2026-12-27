import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The Patrimonio tab's commands on the store (`AppStore+Loans.swift`),
/// against the in-memory core: a loan made with a new template or linked to
/// one, the template kept at the schedule's installment and end by every
/// write in the same batch, an early repayment recorded as an expense, the
/// due periods recorded with the schedule's amount, and a vault only read.
/// The schedule's own figures are core/tests/loans.rs's; here they are read
/// back from the core and compared with what the store wrote.
struct LoanStoreTests {
    /// Vault `Casa`, wallet `Conto` at 1.000,00, envelope `Casa` allowed
    /// below zero.
    private static func vault() async throws -> AppStore {
        let store = try await TestStore.make()
        await store.createEnvelope(name: "Casa", mode: .unlimited, allowNegative: true, openingAllocation: 0)
        #expect(store.presentedError == nil)
        return store
    }

    /// 10.000,00 at 7,5% in 60 months, 1,50 of fee per installment: 200,38
    /// each (B2's reference), 201,88 recorded.
    private static func kitchen(firstDue: NaiveDate) -> LoanTerms {
        LoanTerms(
            principal: 1_000_000,
            annualRatePpm: 75_000,
            months: 60,
            firstDue: firstDue,
            installment: .computed,
            upfrontFees: 0,
            installmentFee: 150
        )
    }

    private static func target(_ store: AppStore) throws -> LoanLedgerTarget {
        LoanLedgerTarget(walletId: nil, flowId: try TestStore.flow("Casa", in: store).id, category: "Prestiti", owner: nil)
    }

    private static func loan(_ store: AppStore, _ name: String) throws -> LoanView {
        try #require(store.loans.first { $0.name == name })
    }

    private static func template(_ store: AppStore, _ id: Uuid?) throws -> RecurringView {
        let id = try #require(id)
        return try #require(store.recurringTemplates.first { $0.id == id })
    }

    private static func schedule(_ store: AppStore, _ loan: LoanView) async throws -> LoanSchedule {
        try #require(await store.loanSchedule(loan.id))
    }

    /// What the template should say for `schedule` now: the installment
    /// after today with its fee, and the last due date.
    private static func expected(_ schedule: LoanSchedule) throws -> (amount: Int64, end: NaiveDate) {
        let row = try #require(schedule.rows.first { $0.dueDate > TestDay.today } ?? schedule.rows.last)
        return (row.payment + row.fee, try #require(schedule.rows.last?.dueDate))
    }

    private static func monthly(on firstDue: NaiveDate) throws -> Frequency {
        .monthly(day: UInt8(try #require(NaiveDay.components(firstDue)).day))
    }

    private static func everyRow(_ store: AppStore) async throws -> [TransactionView] {
        try await VaultExporter.allTransactions(core: store.core, vaultId: try #require(store.currentVault).id)
    }

    /// A monthly expense template of 900,00 under Prestiti from `start`,
    /// open-ended, as typed by hand in the Ricorrenze tab.
    private static func handTemplate(_ store: AppStore, from start: NaiveDate) async throws -> RecurringView {
        let id = await store.createRecurring(
            kind: .expense,
            amount: 90_000,
            walletId: nil,
            flowId: try TestStore.flow("Casa", in: store).id,
            category: "Prestiti",
            note: "Rata cucina",
            schedule: Schedule(frequency: try Self.monthly(on: start), interval: 1, startDate: start, endDate: nil)
        )
        #expect(store.presentedError == nil)
        return try Self.template(store, id)
    }

    // MARK: - Making a loan

    @Test("A loan with a new template is one batch: an expense of the installment and its fee, monthly on the first due day, to the last one")
    func createWithTemplate() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        let before = try await TestStore.outbox(store)

        #expect(await store.createLoan(name: "Cucina", note: "Tasso fisso", terms: terms, payment: .create(try Self.target(store))))

        #expect(store.presentedError == nil)
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.note == "Tasso fisso")
        #expect(loan.terms == terms)
        let template = try Self.template(store, loan.payers.first?.recurringId)
        let schedule = try await Self.schedule(store, loan)
        #expect(schedule.rows.first?.payment == 20_038)
        #expect(template.kind == .expense)
        #expect(template.amount == 20_188)
        #expect(template.flowId == (try TestStore.flow("Casa", in: store).id))
        #expect(template.category == "Prestiti")
        #expect(template.note == "Cucina")
        #expect(template.schedule == Schedule(
            frequency: try Self.monthly(on: terms.firstDue),
            interval: 1,
            startDate: terms.firstDue,
            endDate: try Self.expected(schedule).end
        ))
        // CreateRecurring, CreateLoan and the SetLoanPayers that links them.
        #expect(try await TestStore.outbox(store) == before + 3)
        // What it records, due date by due date, is the schedule's.
        let first = try #require(schedule.rows.first)
        #expect(store.installmentAmount(recurringId: template.id, periodDate: first.dueDate) == 20_188)
        #expect(store.linkableRecurring(for: nil).allSatisfy { $0.id != template.id })
        #expect(store.linkableRecurring(for: loan).contains { $0.id == template.id })
    }

    @Test("A loan the core refuses leaves no template behind: the two go in one batch")
    func createIsOneBatch() async throws {
        let store = try await Self.vault()
        let before = try await TestStore.outbox(store)

        #expect(!(await store.createLoan(name: "  ", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .create(try Self.target(store)))))

        #expect(store.presentedError != nil)
        #expect(store.loans.isEmpty)
        #expect(store.recurringTemplates.isEmpty)
        #expect(try await TestStore.outbox(store) == before)
    }

    @Test("A loan linked to a template typed by hand takes it over: its amount and end become the schedule's")
    func createLinked() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        let typed = try await Self.handTemplate(store, from: terms.firstDue)
        let before = try await TestStore.outbox(store)

        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .link([LoanPayer(recurringId: typed.id, part: .rest)])))

        #expect(store.presentedError == nil)
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.payers.first?.recurringId == typed.id)
        let template = try Self.template(store, typed.id)
        let expected = try Self.expected(try await Self.schedule(store, loan))
        #expect(template.amount == expected.amount)
        #expect(template.schedule.endDate == expected.end)
        #expect(template.schedule.startDate == typed.schedule.startDate)
        #expect(template.note == "Rata cucina")
        // CreateLoan, SetLoanPayers and the UpdateRecurring that brings the
        // template in line.
        #expect(try await TestStore.outbox(store) == before + 3)
    }

    @Test("A loan without a template, linked later, then unlinked; the template made from the inspector")
    func linkLater() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .none))
        #expect(try Self.loan(store, "Cucina").payers.first?.recurringId == nil)
        #expect(store.recurringTemplates.isEmpty)
        let typed = try await Self.handTemplate(store, from: terms.firstDue)

        #expect(await store.linkLoan(try Self.loan(store, "Cucina"), to: typed.id))
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").payers.first?.recurringId == typed.id)
        #expect(try Self.template(store, typed.id).amount == 20_188)

        #expect(await store.linkLoan(try Self.loan(store, "Cucina"), to: nil))
        #expect(try Self.loan(store, "Cucina").payers.first?.recurringId == nil)
        #expect(store.linkedInstallments.isEmpty)

        #expect(await store.createLoanRecurring(for: try Self.loan(store, "Cucina"), target: try Self.target(store)))
        #expect(store.presentedError == nil)
        let made = try Self.template(store, try Self.loan(store, "Cucina").payers.first?.recurringId)
        #expect(made.id != typed.id)
        #expect(made.amount == 20_188)
        #expect(made.note == "Cucina")
    }

    // MARK: - Keeping the template in line

    @Test("An event that changes the installment updates the template in the same batch, and removing it restores it")
    func eventMovesTemplate() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .create(try Self.target(store))))
        let templateId = try #require(try Self.loan(store, "Cucina").payers.first?.recurringId)
        #expect(try Self.template(store, templateId).amount == 20_188)
        let before = try await TestStore.outbox(store)

        // 2.000,00 repaid before the first installment, the end kept: every
        // installment is lower.
        let repayment = LoanEvent.prepayment(date: TestDay.today, amount: 200_000, mode: .lower, fee: 0)
        #expect(await store.addLoanEvent(repayment, to: try Self.loan(store, "Cucina"), expense: nil))

        #expect(store.presentedError == nil)
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.events.map(\.event) == [repayment])
        let lowered = try Self.expected(try await Self.schedule(store, loan))
        #expect(lowered.amount < 20_188)
        #expect(try Self.template(store, templateId).amount == lowered.amount)
        #expect(try await TestStore.outbox(store) == before + 2)

        let eventId = try #require(loan.events.first?.id)
        #expect(await store.removeLoanEvent(eventId, from: loan))

        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").events.isEmpty)
        #expect(try Self.template(store, templateId).amount == 20_188)
        #expect(try await TestStore.outbox(store) == before + 4)
    }

    @Test("Shortening the loan moves the template's end; an edit that changes nothing writes nothing")
    func editMovesEnd() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .create(try Self.target(store))))
        let before = try await TestStore.outbox(store)

        #expect(await store.updateLoan(try Self.loan(store, "Cucina"), name: "Cucina", note: nil, terms: terms))
        #expect(try await TestStore.outbox(store) == before)

        var shorter = terms
        shorter.months = 48
        #expect(await store.updateLoan(try Self.loan(store, "Cucina"), name: "Cucina e bagno", note: nil, terms: shorter))

        #expect(store.presentedError == nil)
        let loan = try Self.loan(store, "Cucina e bagno")
        #expect(loan.terms.months == 48)
        let expected = try Self.expected(try await Self.schedule(store, loan))
        let template = try Self.template(store, loan.payers.first?.recurringId)
        #expect(template.schedule.endDate == expected.end)
        #expect(template.amount == expected.amount)
        #expect(template.amount > 20_188)
        #expect(try await TestStore.outbox(store) == before + 2)
    }

    @Test("An archived loan stays in the list and no longer sets its template's amount; a restored one drives its template again")
    func archiveAndRestore() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .create(try Self.target(store))))

        #expect(await store.setLoanArchived(try Self.loan(store, "Cucina"), true))
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").archived)
        // An archived loan still holds its template: no other loan may link it.
        let templateId = try #require(try Self.loan(store, "Cucina").payers.first?.recurringId)
        #expect(store.linkableRecurring(for: nil).allSatisfy { $0.id != templateId })
        // Nothing follows an archived loan's plan: its payer's amount is
        // typed again, while the loan still refuses its kind change.
        #expect(store.loanPaid(by: templateId) != nil)
        #expect(store.loanSettingAmount(of: templateId) == nil)

        #expect(await store.setLoanArchived(try Self.loan(store, "Cucina"), false))
        #expect(store.presentedError == nil)
        #expect(!(try Self.loan(store, "Cucina").archived))
        #expect(store.loanSettingAmount(of: templateId)?.name == "Cucina")
    }

    // MARK: - An early repayment's expense

    @Test("An early repayment recorded in the Mastro is one expense of the amount and its penalty, on its day, before the event, in one batch")
    func prepaymentExpense() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .none))
        let before = try await TestStore.outbox(store)
        let repayment = LoanEvent.prepayment(date: TestDay.today, amount: 50_000, mode: .shorten, fee: 1_000)

        #expect(await store.addLoanEvent(repayment, to: try Self.loan(store, "Cucina"), expense: try Self.target(store)))

        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").events.map(\.event) == [repayment])
        let note = String(localized: "\("Cucina"): early repayment")
        let row = try #require(try await Self.everyRow(store).first { $0.note == note })
        #expect(row.kind == .expense)
        #expect(row.amount == 51_000)
        #expect(row.flowId == (try TestStore.flow("Casa", in: store).id))
        #expect(row.category == "Prestiti")
        #expect(CoreDate.date(row.occurredAt).map { CoreDate.day($0) } == TestDay.today)
        #expect(try await TestStore.outbox(store) == before + 2)
    }

    @Test("A repayment the core refuses records no expense either")
    func refusedRepaymentRecordsNothing() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .none))
        let before = try await TestStore.outbox(store)
        // Twenty years after a five-year loan's first installment.
        let late = LoanEvent.prepayment(date: try TestDay.fromToday(7_300), amount: 50_000, mode: .shorten, fee: 0)

        #expect(!(await store.addLoanEvent(late, to: try Self.loan(store, "Cucina"), expense: try Self.target(store))))

        #expect(store.presentedError != nil)
        #expect(try Self.loan(store, "Cucina").events.isEmpty)
        #expect(try await TestStore.outbox(store) == before)
    }

    @Test("A repayment above the debt left writes nothing and says the debt; the whole debt repays the loan with its expense")
    func repaymentAboveTheDebt() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .none))
        // Before the first installment the debt is the amount borrowed, less
        // what was repaid before it.
        #expect(await store.residualDebt(of: try Self.loan(store, "Cucina"), on: TestDay.today) == 1_000_000)
        let first = LoanEvent.prepayment(date: TestDay.today, amount: 200_000, mode: .lower, fee: 0)
        #expect(await store.addLoanEvent(first, to: try Self.loan(store, "Cucina"), expense: nil))
        #expect(await store.residualDebt(of: try Self.loan(store, "Cucina"), on: TestDay.today) == 800_000)
        let before = try await TestStore.outbox(store)
        let rowsBefore = try await Self.everyRow(store).count

        let tooMuch = LoanEvent.prepayment(date: TestDay.today, amount: 900_000, mode: .shorten, fee: 5_000)
        #expect(!(await store.addLoanEvent(tooMuch, to: try Self.loan(store, "Cucina"), expense: try Self.target(store))))

        #expect(store.presentedError?.message == LoanText.aboveResidual(800_000))
        store.presentedError = nil
        #expect(try Self.loan(store, "Cucina").events.count == 1)
        #expect(try await Self.everyRow(store).count == rowsBefore)
        #expect(try await TestStore.outbox(store) == before)

        // The whole debt and its penalty: one expense, the loan paid off.
        let payoff = LoanEvent.prepayment(date: TestDay.today, amount: 800_000, mode: .shorten, fee: 5_000)
        #expect(await store.addLoanEvent(payoff, to: try Self.loan(store, "Cucina"), expense: try Self.target(store)))
        #expect(store.presentedError == nil)
        #expect(try await Self.everyRow(store).contains { $0.amount == 805_000 && $0.kind == .expense })
        #expect(await store.residualDebt(of: try Self.loan(store, "Cucina"), on: TestDay.today) == 0)
        // Once paid off, any repayment is too much.
        let after = LoanEvent.prepayment(date: try TestDay.fromToday(40), amount: 100, mode: .shorten, fee: 0)
        #expect(!(await store.addLoanEvent(after, to: try Self.loan(store, "Cucina"), expense: nil)))
        #expect(store.presentedError?.message == LoanText.aboveResidual(0))
    }

    // MARK: - Recording the installments

    @Test("Registra and Registra tutte record each due period with the schedule's installment for that date, not the template's amount")
    func executionSendsTheSchedulesAmount() async throws {
        let store = try await Self.vault()
        // A loan running for 45 days: two installments due, the first on
        // its first day.
        let start = try TestDay.fromToday(-45)
        let typed = try await Self.handTemplate(store, from: start)
        #expect(store.dueDates(of: typed.id).count == 2)
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: start), payment: .link([LoanPayer(recurringId: typed.id, part: .rest)])))
        // From the first installment on the rate drops to 3%: the first one
        // accrued at 7,5%, the next ones less.
        let drop = LoanEvent.rateChange(date: start, annualRatePpm: 30_000, installment: .computed)
        #expect(await store.addLoanEvent(drop, to: try Self.loan(store, "Cucina"), expense: nil))
        #expect(store.presentedError == nil)

        let schedule = try await Self.schedule(store, try Self.loan(store, "Cucina"))
        let rows = Array(schedule.rows.prefix(2))
        let amounts = rows.map { $0.payment + $0.fee }
        #expect(amounts[0] == 20_188)
        #expect(amounts[1] < amounts[0])
        let template = try Self.template(store, typed.id)
        #expect(template.amount != amounts[0])
        let periods = store.duePeriods.filter { $0.template.id == typed.id }
        #expect(periods.map(\.date) == rows.map(\.dueDate))
        #expect(periods.map { store.amount(of: $0) } == amounts)

        await store.executeRecurring(typed.id, periodDate: rows[0].dueDate)
        #expect(store.presentedError == nil)
        await store.executeAllDueRecurring()
        #expect(store.presentedError == nil)
        #expect(store.dueDates(of: typed.id).isEmpty)

        let vaultId = try #require(store.currentVault).id
        let runs = try await store.core.read { try $0.recurringRuns(vaultId: vaultId, recurringId: typed.id) }
        let recorded = try await Self.everyRow(store)
        let byPeriod = try rows.map { row in
            let run = try #require(runs.first { $0.periodDate == row.dueDate })
            return try #require(recorded.first { $0.id == run.transactionId }).amount
        }
        #expect(byPeriod == amounts)
    }

    /// The day `day` of the month `offset` months from today's.
    private static func month(_ offset: Int, day: Int) throws -> NaiveDate {
        let parts = try #require(NaiveDay.components(TestDay.today))
        let index = parts.year * 12 + parts.month - 1 + offset
        return String(format: "%04d-%02d-%02d", index / 12, index % 12 + 1, day)
    }

    @Test("A template typed by hand on the 1st, linked to a loan due on the 5th, records each month's installment of the schedule")
    func templateOnAnotherDay() async throws {
        let store = try await Self.vault()
        // The template on the 1st since two months ago: three periods due.
        let first = try Self.month(-2, day: 1)
        let id = try #require(await store.createRecurring(
            kind: .expense,
            amount: 90_000,
            walletId: nil,
            flowId: try TestStore.flow("Casa", in: store).id,
            category: "Prestiti",
            note: "Mutuo",
            schedule: Schedule(frequency: .monthly(day: 1), interval: 1, startDate: first, endDate: nil)
        ))
        #expect(store.dueDates(of: id) == [first, try Self.month(-1, day: 1), try Self.month(0, day: 1)])
        // The bank takes the installment on the 5th; the rate drops after
        // the first one.
        let terms = Self.kitchen(firstDue: try Self.month(-2, day: 5))
        #expect(store.linkableRecurring(for: nil).contains { $0.id == id })
        #expect(await store.createLoan(name: "Mutuo", note: nil, terms: terms, payment: .link([LoanPayer(recurringId: id, part: .rest)])))
        let drop = LoanEvent.rateChange(date: terms.firstDue, annualRatePpm: 30_000, installment: .computed)
        #expect(await store.addLoanEvent(drop, to: try Self.loan(store, "Mutuo"), expense: nil))
        #expect(store.presentedError == nil)

        let rows = Array(try await Self.schedule(store, try Self.loan(store, "Mutuo")).rows.prefix(3))
        let amounts = rows.map { $0.payment + $0.fee }
        #expect(amounts[0] == 20_188)
        #expect(amounts[1] < amounts[0])
        // The alignment leaves the template's day alone.
        let template = try Self.template(store, id)
        #expect(template.schedule.frequency == .monthly(day: 1))
        #expect(template.amount != amounts[0])
        let periods = store.duePeriods.filter { $0.template.id == id }
        #expect(periods.map { store.amount(of: $0) } == amounts)

        await store.executeAllDueRecurring()

        #expect(store.presentedError == nil)
        let vaultId = try #require(store.currentVault).id
        let runs = try await store.core.read { try $0.recurringRuns(vaultId: vaultId, recurringId: id) }
        let recorded = try await Self.everyRow(store)
        let byPeriod = try periods.map { period in
            let run = try #require(runs.first { $0.periodDate == period.date })
            return try #require(recorded.first { $0.id == run.transactionId }).amount
        }
        #expect(byPeriod == amounts)
    }

    @Test("A weekly template, or one every other month, cannot be linked: its periods would not meet the installments")
    func onlyMonthlyTemplatesLink() async throws {
        let store = try await Self.vault()
        let start = try TestDay.fromToday(10)
        let weekly = try #require(await store.createRecurring(
            kind: .expense, amount: 5_000, walletId: nil, flowId: nil, category: "Spesa", note: "Spesa",
            schedule: Schedule(frequency: .weekly(weekday: 1), interval: 1, startDate: start, endDate: nil)
        ))
        let bimonthly = try #require(await store.createRecurring(
            kind: .expense, amount: 5_000, walletId: nil, flowId: nil, category: "Bollette", note: "Luce",
            schedule: Schedule(frequency: try Self.monthly(on: start), interval: 2, startDate: start, endDate: nil)
        ))
        let monthly = try await Self.handTemplate(store, from: start)
        #expect(store.linkableRecurring(for: nil).map(\.id) == [monthly.id])
        #expect(!store.linkableRecurring(for: nil).contains { [weekly, bimonthly].contains($0.id) })
    }

    @Test("A template made for a running loan that is then paid off before its first period is paused in the same batch, and the alert says so")
    func templateAfterTheEndIsPaused() async throws {
        let store = try await Self.vault()
        // Running for 45 days: the template made now starts with the next
        // installment, after today.
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(-45)), payment: .none))
        #expect(await store.createLoanRecurring(for: try Self.loan(store, "Cucina"), target: try Self.target(store)))
        let templateId = try #require(try Self.loan(store, "Cucina").payers.first?.recurringId)
        let made = try Self.template(store, templateId)
        #expect(made.schedule.startDate > TestDay.today)
        #expect(made.enabled)
        let before = try await TestStore.outbox(store)

        // The whole debt repaid today: the loan ends with the installment
        // already behind, before the template's first period.
        let residual = try #require(await store.residualDebt(of: try Self.loan(store, "Cucina"), on: TestDay.today))
        let payoff = LoanEvent.prepayment(date: TestDay.today, amount: residual, mode: .shorten, fee: 0)
        #expect(await store.addLoanEvent(payoff, to: try Self.loan(store, "Cucina"), expense: nil))

        let notice = try #require(store.presentedError)
        #expect(notice.code == "paused")
        #expect(notice.summary == String(localized: "The recurring entry is paused"))
        // Paused, its schedule kept: an end before its start is no schedule.
        let template = try Self.template(store, templateId)
        #expect(!template.enabled)
        #expect(template.schedule == made.schedule)
        #expect(store.dueDates(of: templateId).isEmpty)
        // AddLoanEvent and the pause, one batch.
        #expect(try await TestStore.outbox(store) == before + 2)
    }

    // MARK: - The template's kind

    @Test("A template a loan records through cannot change kind, and the menu says why")
    func kindChangeRefused() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .create(try Self.target(store))))
        let templateId = try #require(try Self.loan(store, "Cucina").payers.first?.recurringId)

        #expect(await store.recurringKindStart(templateId) == .failure(.linkedToLoan))
        #expect(await store.changeRecurringKind(templateId) == nil)
        #expect(store.presentedError?.message == RecurringKindChange.Refusal.linkedToLoan.reason)
        #expect(try Self.template(store, templateId).kind == .expense)
        #expect(!(try Self.template(store, templateId).archived))
    }

    // MARK: - A vault only read

    @Test("A vault only read refuses every loan command before the core")
    func readOnly() async throws {
        let store = try await Self.vault()
        let vault = try #require(store.currentVault)
        store.setReadOnlyVaults([vault.id])
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        let loan = LoanView(
            id: "loan",
            name: "Cucina",
            note: nil,
            terms: terms,
            events: [LoanEventView(id: "event", event: .prepayment(date: TestDay.today, amount: 100, mode: .shorten, fee: 0))],
            payers: [LoanPayer(recurringId: "template", part: .rest)],
            archived: false,
            createdBy: "matteo"
        )
        let before = try await TestStore.outbox(store)
        let writes: [(String, () async -> Bool)] = [
            ("create", { await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .none) }),
            ("create with template", { await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .create(LoanLedgerTarget(walletId: nil, flowId: nil, category: "", owner: nil))) }),
            ("update", { await store.updateLoan(loan, name: "Altro", note: nil, terms: terms) }),
            ("add event", { await store.addLoanEvent(.prepayment(date: TestDay.today, amount: 100, mode: .lower, fee: 0), to: loan, expense: nil) }),
            ("remove event", { await store.removeLoanEvent("event", from: loan) }),
            ("link", { await store.linkLoan(loan, to: nil) }),
            ("link the same", { await store.linkLoan(loan, to: "template") }),
            ("make the template", { await store.createLoanRecurring(for: loan, target: LoanLedgerTarget(walletId: nil, flowId: nil, category: "", owner: nil)) }),
            ("archive", { await store.setLoanArchived(loan, true) }),
        ]
        for (name, write) in writes {
            #expect(!(await write()), "\(name)")
            #expect(store.presentedError?.code == "forbidden", "\(name)")
            store.presentedError = nil
        }
        #expect(store.loans.isEmpty)
        #expect(try await TestStore.outbox(store) == before)
    }

    // MARK: - Undo

    @Test("⌘Z puts back a loan's terms and its template together, and redo changes both again")
    func undoTerms() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: "Tasso fisso", terms: terms, payment: .create(try Self.target(store))))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let loan = try Self.loan(store, "Cucina")
        let template = try Self.template(store, loan.payers.first?.recurringId)

        var shorter = terms
        shorter.months = 48
        #expect(await store.updateLoan(loan, name: "Cucina nuova", note: nil, terms: shorter))
        let changed = try Self.template(store, template.id)
        #expect(changed.amount > template.amount)
        #expect(manager.undoActionName == String(localized: "Loan Change"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina") == loan)
        #expect(try Self.template(store, template.id) == template)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina nuova").terms == shorter)
        #expect(try Self.template(store, template.id) == changed)
    }

    @Test("Archiving a loan and restoring it are each undone")
    func undoArchive() async throws {
        let store = try await Self.vault()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .none))
        #expect(await store.setLoanArchived(try Self.loan(store, "Cucina"), true))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(!(try Self.loan(store, "Cucina").archived))
        manager.redo()
        await store.settle()
        #expect(try Self.loan(store, "Cucina").archived)
        #expect(await store.setLoanArchived(try Self.loan(store, "Cucina"), false))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").archived)
    }

    @Test("⌘Z on a new loan deletes it, archives the template made with it and frees one linked to it; redo makes it again, and the steps after it follow")
    func undoNewLoan() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        let typed = try await Self.handTemplate(store, from: terms.firstDue)
        let manager = try LedgerHistoryTests.attachManager(to: store)

        // Linked to a template that was there: it gets its amount and end back.
        #expect(await store.createLoan(name: "Auto", note: nil, terms: terms, payment: .link([LoanPayer(recurringId: typed.id, part: .rest)])))
        #expect(manager.undoActionName == String(localized: "Add Loan"))
        #expect(try Self.template(store, typed.id) != typed)
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.loans.isEmpty)
        #expect(try Self.template(store, typed.id) == typed)

        // With a template of its own, then two more steps about it.
        #expect(await store.createLoan(name: "Cucina", note: "Tasso fisso", terms: terms, payment: .create(try Self.target(store))))
        let made = try Self.loan(store, "Cucina")
        let templateId = try #require(made.payers.first?.recurringId)
        let repayment = LoanEvent.prepayment(date: TestDay.today, amount: 200_000, mode: .lower, fee: 0)
        #expect(await store.addLoanEvent(repayment, to: made, expense: nil))
        #expect(await store.setLoanArchived(try Self.loan(store, "Cucina"), true))
        for _ in 0..<3 { manager.undo() }
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.loans.isEmpty)
        let vault = try #require(store.currentVault)
        let archived = try await store.core.read { try $0.listRecurring(vaultId: vault.id, includeArchived: true) }
        #expect(archived.first { $0.id == templateId }?.archived == true)

        for _ in 0..<3 { manager.redo() }
        await store.settle()
        #expect(store.presentedError == nil)
        let again = try Self.loan(store, "Cucina")
        #expect(again.id != made.id)
        #expect(again.archived)
        #expect(again.note == "Tasso fisso")
        #expect(again.events.map(\.event) == [repayment])
        #expect(again.payers == made.payers)
        #expect(!(try Self.template(store, templateId).archived))

        for _ in 0..<3 { manager.undo() }
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.loans.isEmpty)
    }

    @Test("A new loan whose first installment was recorded since stays: the alert says why and the step goes")
    func undoNewLoanInUse() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: TestDay.today)
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .create(try Self.target(store))))
        let loan = try Self.loan(store, "Cucina")
        let templateId = try #require(loan.payers.first?.recurringId)
        let vault = try #require(store.currentVault)
        #expect(await store.apply([.skipRecurring(recurringId: templateId, periodDate: TestDay.today)], in: vault.id))
        let before = try await TestStore.outbox(store)

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        #expect(try await TestStore.outbox(store) == before)
        #expect(try Self.loan(store, "Cucina") == loan)
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
    }

    @Test("The template made from the inspector is one step: undo takes it off the loan and archives it, redo links the same one")
    func undoLoanRecurring() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .none))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        #expect(await store.createLoanRecurring(for: try Self.loan(store, "Cucina"), target: try Self.target(store)))
        let linked = try Self.loan(store, "Cucina")

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").payers.isEmpty)
        #expect(store.recurringTemplates.allSatisfy { $0.archived })
        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina") == linked)
        #expect(try Self.template(store, linked.payers.first?.recurringId).archived == false)
    }

    @Test("An early repayment and its expense go together, and redo brings the same expense back")
    func undoAddedEvent() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .create(try Self.target(store))))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let loan = try Self.loan(store, "Cucina")
        let template = try Self.template(store, loan.payers.first?.recurringId)
        let repayment = LoanEvent.prepayment(date: TestDay.today, amount: 50_000, mode: .lower, fee: 0)
        #expect(await store.addLoanEvent(repayment, to: loan, expense: try Self.target(store)))
        #expect(manager.undoActionName == String(localized: "Add Loan Event"))
        let expense = try #require(try await Self.everyRow(store).first { $0.amount == 50_000 })

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina") == loan)
        #expect(try Self.template(store, template.id) == template)
        #expect(!store.transactions.contains { $0.id == expense.id && !$0.voided })

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").events.map(\.event) == [repayment])
        #expect(try await Self.everyRow(store).first { $0.id == expense.id }?.voided == false)
    }

    @Test("A removed event comes back in its place among those of its day, and the steps before the removal still find it")
    func undoRemovedEvent() async throws {
        let store = try await Self.vault()
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: Self.kitchen(firstDue: try TestDay.fromToday(10)), payment: .create(try Self.target(store))))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        // Same day: which one is first changes what each leaves to repay.
        let first = LoanEvent.prepayment(date: TestDay.today, amount: 200_000, mode: .lower, fee: 0)
        let second = LoanEvent.prepayment(date: TestDay.today, amount: 100_000, mode: .shorten, fee: 0)
        #expect(await store.addLoanEvent(first, to: try Self.loan(store, "Cucina"), expense: nil))
        #expect(await store.addLoanEvent(second, to: try Self.loan(store, "Cucina"), expense: nil))
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.events.map(\.event) == [first, second])
        let rows = try await Self.schedule(store, loan).rows.map(\.residual)

        #expect(await store.removeLoanEvent(try #require(loan.events.first).id, from: loan))
        #expect(manager.undoActionName == String(localized: "Remove Loan Event"))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        let back = try Self.loan(store, "Cucina")
        #expect(back.events.map(\.event) == [first, second])
        #expect(try await Self.schedule(store, back).rows.map(\.residual) == rows)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").events.map(\.event) == [second])

        // The removal, then both additions.
        for _ in 0..<3 { manager.undo() }
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").events.isEmpty)
    }

    @Test("A template changed since stops the undo: nothing is written, the alert says why and the step goes")
    func undoStoppedByAChange() async throws {
        let store = try await Self.vault()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .create(try Self.target(store))))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let loan = try Self.loan(store, "Cucina")
        #expect(await store.setLoanArchived(loan, true))
        let templateId = try #require(loan.payers.first?.recurringId)
        let vault = try #require(store.currentVault)
        // An archived loan sets no amount any more: it is typed by hand.
        #expect(await store.apply([.updateRecurring(recurringId: templateId, patch: RecurringPatch(amount: 1_000))], in: vault.id))
        let before = try await TestStore.outbox(store)

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        #expect(try await TestStore.outbox(store) == before)
        #expect(try Self.loan(store, "Cucina").archived)
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
    }
}
