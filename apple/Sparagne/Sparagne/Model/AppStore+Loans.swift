import Foundation
import SparagneCore

/// How a new loan's installments reach the ledger.
enum LoanPayment: Equatable, Sendable {
    /// Nothing records them: the user types them, or the bank's statement
    /// brings them.
    case none
    /// A new monthly expense template, made with the loan in one batch.
    case create(LoanLedgerTarget)
    /// Expense templates of the vault that no other loan links, each with
    /// its part of every installment.
    case link([LoanPayer])
}

/// Where a loan's money is recorded in the ledger: the linked template's
/// installments, or an early repayment's expense. `nil` wallet = the only
/// active one, `nil` flow = Unallocated, as for any entry.
struct LoanLedgerTarget: Equatable, Sendable {
    var walletId: Uuid?
    var flowId: Uuid?
    /// Free text, resolved by the core; blank = Uncategorized.
    var category: String
    /// Who the rows are for; `nil` = the author.
    var owner: String?
}

/// The Patrimonio tab's commands. Every write that changes a linked loan's
/// installment, end or payers also brings each payer's template in line in
/// the same batch (`UpdateRecurring` of its part of the installment and the
/// end date), so Spese fisse and the Ricorrenze tab say the current parts.
///
/// Every write is one batch on the vault on screen, refused before the core
/// on a vault only read, and one step of Edit ▸ Undo where it can be put back
/// exactly (`applyUndoable`): the edits of a loan, its home and its payers,
/// its archiving and restoring. Not a new loan nor its events: the core
/// deletes no loan, and an event written again is another one.
extension AppStore {
    /// «Crea prestito» and «Salva» of the loan sheet: the draft as one
    /// batch, a new loan's `[CreateRecurring?, CreateLoan, SetLoanAsset?,
    /// SetLoanOwners?, SetLoanPayers?, UpdateRecurring…]`, an edited one's
    /// `[UpdateLoan?, SetLoanAsset?, SetLoanOwners?, SetLoanPayers?,
    /// UpdateRecurring…]` with only what changed against `initial`, the
    /// draft as the sheet opened. Says whether it went through; a refusal is
    /// already on the alert, and a draft that does not read writes nothing.
    @discardableResult
    func saveLoan(_ draft: LoanDraft, editing loan: LoanView?, initial: LoanDraft) async -> Bool {
        guard case .success(let terms) = draft.terms(currency: currency),
              case .success(let name) = draft.loanName(),
              case .success(let links) = draft.links(
                from: initial,
                isNew: loan == nil,
                ownersSet: loan?.ownersSet ?? true,
                currency: currency
              )
        else { return false }
        if let loan {
            return await updateLoan(loan, name: name, note: draft.noteText, terms: terms, links: links)
        }
        guard case .success(let payment) = draft.paymentRequest(currency: currency) else { return false }
        return await createLoan(
            name: name,
            note: draft.noteText,
            terms: terms,
            payment: payment,
            assetId: links.assetId ?? nil,
            owners: links.owners
        )
    }

    /// Makes a loan, with its template when `payment` asks for one, on
    /// `assetId` and owned by `owners` when given. Says whether it went
    /// through; a refusal is already on the alert.
    ///
    /// A new template is minted first, so the loan names it in the same
    /// batch: monthly on the first installment's day, until the last one,
    /// for the installment and its fee (`LoanLink.template`). Templates
    /// linked as they are are brought in line like after any later write,
    /// each to its part.
    @discardableResult
    func createLoan(
        name: String,
        note: String?,
        terms: LoanTerms,
        payment: LoanPayment,
        assetId: Uuid? = nil,
        owners: [OwnerShare]? = nil
    ) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var envelopes: [CommandEnvelope] = []
        let payers: [LoanPayer]
        switch payment {
        case .none:
            payers = []
        case .link(let linked):
            payers = linked
        case .create(let target):
            guard let command = await loanTemplate(named: name, terms: terms, events: [], target: target) else {
                return false
            }
            let template = await core.envelope(vaultId: vault.id, command)
            envelopes.append(template)
            payers = [LoanPayer(recurringId: template.id, part: .rest)]
        }
        let loan = await core.envelope(
            vaultId: vault.id,
            .createLoan(name: name, note: LoanLink.note(note), terms: terms, recurringId: nil)
        )
        envelopes.append(loan)
        if let assetId {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: loan.id, assetId: assetId)))
        }
        if let owners {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanOwners(loanId: loan.id, owners: owners)))
        }
        if !payers.isEmpty {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanPayers(loanId: loan.id, payers: payers)))
        }
        return await applyLoanWrite(envelopes, named: nil, terms: terms, events: [], payers: payers, in: vault.id)
    }

    /// Saves the loan's name, note and terms as edited, and its home,
    /// owners and payers when `links` carries them: only the fields that
    /// changed, and nothing when none did.
    @discardableResult
    func updateLoan(
        _ loan: LoanView,
        name: String,
        note: String?,
        terms: LoanTerms,
        links: LoanLinks = LoanLinks()
    ) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        var envelopes: [CommandEnvelope] = []
        let patch = LoanLink.patch(loan, name: name, note: note, terms: terms)
        if !patch.isEmpty {
            envelopes.append(await core.envelope(vaultId: vault.id, .updateLoan(loanId: loan.id, patch: patch)))
        }
        if let assetId = links.assetId, assetId != loan.assetId {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanAsset(loanId: loan.id, assetId: assetId)))
        }
        if let owners = links.owners, !(loan.ownersSet && loan.assetId == nil && owners == loan.owners) {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanOwners(loanId: loan.id, owners: owners)))
        }
        if let payers = links.payers, payers != loan.payers {
            envelopes.append(await core.envelope(vaultId: vault.id, .setLoanPayers(loanId: loan.id, payers: payers)))
        }
        guard !envelopes.isEmpty else { return true }
        return await applyLoanWrite(
            envelopes,
            named: Self.loanChangeName,
            terms: terms,
            events: loan.events,
            payers: links.payers ?? loan.payers,
            in: vault.id
        )
    }

    /// Adds a rate change or an early repayment; with `expense`, the
    /// repayment and its penalty are recorded as one expense in the same
    /// batch, before the event, dated on its day: `[Expense, AddLoanEvent,
    /// UpdateRecurring?]`. A rate change records nothing.
    ///
    /// An early repayment the schedule would cut to the debt left, or that
    /// comes after the loan is paid off, writes nothing: the alert gives the
    /// debt on that day, and the expense could never say more than the loan
    /// takes. The form checks the same live (`residualDebt`).
    @discardableResult
    func addLoanEvent(_ event: LoanEvent, to loan: LoanView, expense: LoanLedgerTarget?) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        // Minted before the preview: the event's id is the command's, and
        // the schedule orders events of one stretch by it.
        let add = await core.envelope(vaultId: vault.id, .addLoanEvent(loanId: loan.id, event: event))
        let events = loan.events + [LoanEventView(id: add.id, event: event)]
        var schedule: LoanSchedule?
        if case .prepayment(let date, _, _, _) = event {
            guard let preview = await loanPlan(terms: loan.terms, events: events) else { return false }
            if LoanLink.overpays(preview, eventId: add.id) {
                guard let residual = await residualDebt(of: loan, on: date, reporting: true) else { return false }
                presentedError = AppError(
                    code: "invalid_command",
                    message: LoanText.aboveResidual(residual),
                    headline: String(localized: "The early repayment was not recorded")
                )
                return false
            }
            schedule = preview
        }
        var envelopes: [CommandEnvelope] = []
        if let expense, case .prepayment(let date, let amount, _, let fee) = event {
            let now = Date()
            let entry = Entry(
                amount: amount + fee,
                walletId: expense.walletId,
                flowId: expense.flowId,
                category: LoanLink.category(expense.category),
                note: String(localized: "\(loan.name): early repayment"),
                occurredAt: Self.stamp(day: CoreDate.localDay(date) ?? now, likeTimeOf: now),
                person: explicitPerson(expense.owner)
            )
            envelopes.append(await core.envelope(vaultId: vault.id, .expense(entry)))
        }
        envelopes.append(add)
        return await applyLoanWrite(
            envelopes,
            named: nil,
            terms: loan.terms,
            events: events,
            schedule: schedule,
            payers: loan.payers,
            in: vault.id
        )
    }

    /// The debt left on `date` for an early repayment of `loan` made now:
    /// the most an «Estinzione parziale» on that day can repay, for the form
    /// to show and to check the amount against
    /// (`LoanEventDraft.event(residual:)`). `nil` when the core cannot work
    /// the schedule out.
    func residualDebt(of loan: LoanView, on date: NaiveDate) async -> Int64? {
        await residualDebt(of: loan, on: date, reporting: false)
    }

    /// Takes an event away; the payers' templates go back to their parts of
    /// the installment the schedule has without it.
    @discardableResult
    func removeLoanEvent(_ eventId: Uuid, from loan: LoanView) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        let remove = await core.envelope(vaultId: vault.id, .removeLoanEvent(loanId: loan.id, eventId: eventId))
        let events = loan.events.filter { $0.id != eventId }
        return await applyLoanWrite([remove], named: nil, terms: loan.terms, events: events, payers: loan.payers, in: vault.id)
    }

    /// Links the loan to one expense template, which pays the whole
    /// installment, or takes every payer off with `nil`
    /// (`setLoanPayers`).
    @discardableResult
    func linkLoan(_ loan: LoanView, to recurringId: Uuid?) async -> Bool {
        await setLoanPayers(loan, recurringId.map { [LoanPayer(recurringId: $0, part: .rest)] } ?? [])
    }

    /// Replaces the loan's payers with `payers` (none unlinks every one).
    /// Each template paying is brought in line at once: its amount from
    /// then on is its part of the schedule's installment, its end the
    /// schedule's.
    @discardableResult
    func setLoanPayers(_ loan: LoanView, _ payers: [LoanPayer]) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard payers != loan.payers else { return true }
        let set = await core.envelope(vaultId: vault.id, .setLoanPayers(loanId: loan.id, payers: payers))
        return await applyLoanWrite(
            [set],
            named: Self.loanChangeName,
            terms: loan.terms,
            events: loan.events,
            payers: payers,
            in: vault.id
        )
    }

    /// Makes the loan's template from its schedule and links it as the one
    /// payer, in one batch.
    @discardableResult
    func createLoanRecurring(for loan: LoanView, target: LoanLedgerTarget) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard let command = await loanTemplate(named: loan.name, terms: loan.terms, events: loan.events, target: target) else {
            return false
        }
        let template = await core.envelope(vaultId: vault.id, command)
        let link = await core.envelope(
            vaultId: vault.id,
            .setLoanPayers(loanId: loan.id, payers: [LoanPayer(recurringId: template.id, part: .rest)])
        )
        return await applyUndoable([template, link], named: nil, in: vault.id)
    }

    /// Archives the loan, or restores it; a restored loan drives its
    /// payers' templates again, brought in line.
    @discardableResult
    func setLoanArchived(_ loan: LoanView, _ archived: Bool) async -> Bool {
        guard let vault = currentVault, !refusedAsReadOnly() else { return false }
        guard archived != loan.archived else { return true }
        if archived {
            let archive = await core.envelope(vaultId: vault.id, .archiveLoan(loanId: loan.id))
            return await applyUndoable([archive], named: String(localized: "Loan Archiving"), in: vault.id)
        }
        let restore = await core.envelope(vaultId: vault.id, .restoreLoan(loanId: loan.id))
        return await applyLoanWrite(
            [restore],
            named: String(localized: "Loan Restoring"),
            terms: loan.terms,
            events: loan.events,
            payers: loan.payers,
            in: vault.id
        )
    }

    /// What Edit ▸ Undo calls an edit of a loan, its home, owners or payers.
    static var loanChangeName: String { String(localized: "Loan Change") }

    /// One saved loan's whole schedule, `nil` when the core refuses.
    func loanSchedule(_ loanId: Uuid) async -> LoanSchedule? {
        guard let vault = currentVault else { return nil }
        return await quietly("loanSchedule") {
            try await core.read { try $0.loanSchedule(vaultId: vault.id, loanId: loanId) }
        }
    }

    /// The schedule of a form not saved yet, `nil` when the terms are refused.
    func previewLoan(terms: LoanTerms, events: [LoanEventView]) async -> LoanSchedule? {
        let events = LoanLink.ordered(events)
        return await quietly("previewLoan") {
            try await core.read { try $0.previewLoan(terms: terms, events: events) }
        }
    }

    /// The active monthly expense templates a loan may link: none paying
    /// another loan, `loan`'s own included (`LoanLink.linkable`).
    func linkableRecurring(for loan: LoanView?) -> [RecurringView] {
        LoanLink.linkable(recurringTemplates, loans: loans, for: loan)
    }

    /// The loan that records its installments, or part of them, through the
    /// template with `templateId`, if any: its amount then follows the plan.
    func loanPaid(by templateId: Uuid) -> LoanView? {
        loans.first { loan in loan.payers.contains { $0.recurringId == templateId } }
    }

    /// The active loan that sets the template's amount, if any: nothing
    /// follows the plan of an archived one, so its payers' amounts are
    /// typed like any other (`loanPaid` still names it, for the refusals).
    func loanSettingAmount(of templateId: Uuid) -> LoanView? {
        loanPaid(by: templateId).flatMap { $0.archived ? nil : $0 }
    }

    // MARK: - Recording the installments

    /// What recording the period of `recurringId` due on `periodDate` writes
    /// when a loan sets it: the template's part of the schedule's installment
    /// of that month, with its fee. By month, not by day: a template typed by hand on the 1st
    /// records the installment the bank takes on the 5th, both monthly
    /// (`LoanLink.linkable`). `nil` for any other period, which records the
    /// template's amount.
    func installmentAmount(recurringId: Uuid, periodDate: NaiveDate) -> Int64? {
        installmentsByPeriod[LinkedInstallment.key(recurringId, periodDate)]
    }

    /// The payer templates whose part of the current installment is zero
    /// (`LinkedInstallment.idle`): their amount, which cannot be zero, is
    /// left out of the monthly totals.
    func idlePayers(today: NaiveDate = CoreDate.day(Date())) -> Set<Uuid> {
        LinkedInstallment.idle(linkedInstallments, today: today)
    }

    /// The amount a due period shows, the one Registra records.
    func amount(of period: DuePeriod) -> Int64 {
        installmentAmount(recurringId: period.template.id, periodDate: period.date) ?? period.template.amount
    }

    // MARK: - Keeping the templates in line

    /// `envelopes` with, for each of `payers` whose template is still
    /// active, the `UpdateRecurring` that brings it in line with the
    /// schedule of `terms` and `events` (the loan as the batch leaves it):
    /// its part of the installment, and the end. Then applied as one batch,
    /// the undo step `name` when it has one (`applyUndoable`).
    /// `known` is that schedule when the caller already has it. A schedule
    /// the core cannot work out is its refusal, on the alert, and nothing is
    /// written.
    ///
    /// A template whose first period comes after the loan's new end is
    /// paused in the same patch, and the alert says so once the batch went
    /// through: it would otherwise keep coming due on a debt already paid.
    private func applyLoanWrite(
        _ envelopes: [CommandEnvelope],
        named name: String?,
        terms: LoanTerms,
        events: [LoanEventView],
        schedule known: LoanSchedule? = nil,
        payers: [LoanPayer],
        in vaultId: Uuid
    ) async -> Bool {
        var envelopes = envelopes
        var pauses = false
        let templates = payers.compactMap { payer in
            recurringTemplates.first { $0.id == payer.recurringId && !$0.archived }
        }
        if !templates.isEmpty {
            guard let schedule = await loanPlan(terms: terms, events: events, known: known) else { return false }
            let today = CoreDate.day(Date())
            for template in templates {
                let patch = LoanLink.alignment(of: template, to: schedule, today: today, payers: payers)
                guard !patch.isEmpty else { continue }
                if patch.enabled == false { pauses = true }
                envelopes.append(await core.envelope(
                    vaultId: vaultId,
                    .updateRecurring(recurringId: template.id, patch: patch)
                ))
            }
        }
        let applied = await applyUndoable(envelopes, named: name, in: vaultId)
        if applied, pauses {
            presentedError = AppError(
                code: "paused",
                message: String(localized: "The loan now ends before the recurring entry's first period: it no longer comes due. Link another one, or archive it."),
                headline: String(localized: "The recurring entry is paused")
            )
        }
        return applied
    }

    /// The `CreateRecurring` of a loan's new template, or `nil` with the
    /// reason on the alert.
    private func loanTemplate(
        named name: String,
        terms: LoanTerms,
        events: [LoanEventView],
        target: LoanLedgerTarget
    ) async -> Command? {
        guard let schedule = await loanPlan(terms: terms, events: events) else { return nil }
        guard let command = LoanLink.template(
            named: name,
            terms: terms,
            schedule: schedule,
            target: target,
            owner: explicitPerson(target.owner),
            today: CoreDate.day(Date())
        ) else {
            presentedError = AppError(
                code: "invalid_command",
                message: String(localized: "Every installment of the loan is already due: there is nothing left to record"),
                headline: String(localized: "No template was made")
            )
            return nil
        }
        return command
    }

    /// The debt left on `date` for a new early repayment, from the schedule
    /// of the loan as saved (`LoanLink.residual`); with `reporting`, the
    /// core's refusal goes on the alert.
    private func residualDebt(of loan: LoanView, on date: NaiveDate, reporting: Bool) async -> Int64? {
        let schedule = reporting
            ? await loanPlan(terms: loan.terms, events: loan.events)
            : await previewLoan(terms: loan.terms, events: loan.events)
        return schedule.map { LoanLink.residual(on: date, schedule: $0, terms: loan.terms, events: loan.events) }
    }

    /// The schedule of `terms` and `events`, `known` when given, or `nil`
    /// with the core's refusal on the alert.
    private func loanPlan(terms: LoanTerms, events: [LoanEventView], known: LoanSchedule? = nil) async -> LoanSchedule? {
        if let known { return known }
        let events = LoanLink.ordered(events)
        do {
            return try await core.read { try $0.previewLoan(terms: terms, events: events) }
        } catch {
            report(error)
            return nil
        }
    }
}

/// A loan's template in step with its schedule, worked out without the
/// store: what a write appends, and what the tests check on hand-made
/// schedules.
enum LoanLink {
    /// The installment a linked template records from now on: the first
    /// installment due after `today` with its fee, the last one once every
    /// installment is due. `nil` for an empty schedule.
    static func currentInstallment(_ schedule: LoanSchedule, today: NaiveDate) -> Int64? {
        guard let row = schedule.rows.first(where: { $0.dueDate > today }) ?? schedule.rows.last else { return nil }
        return row.payment + row.fee
    }

    /// What `template` needs to say `schedule`: its part of the current
    /// installment (`currentInstallment` split among `payers` as the core
    /// splits it; the whole of it when `payers` does not list the template)
    /// and its period of the last due month as its end (`lastPeriod`). Its start,
    /// cadence and everything else stay: a template linked as it was keeps
    /// the periods it already recorded, its day too: the installments are
    /// matched to its periods by month (`installmentAmount`).
    ///
    /// An end before the template's start cannot be its end, since the core
    /// would refuse the schedule: every period it has comes after the debt
    /// is paid, so a running template is paused instead.
    static func alignment(
        of template: RecurringView,
        to schedule: LoanSchedule,
        today: NaiveDate,
        payers: [LoanPayer] = []
    ) -> RecurringPatch {
        var patch = RecurringPatch()
        if let installment = currentInstallment(schedule, today: today) {
            let amount = part(of: installment, for: template.id, payers: payers)
            // A part of zero cannot be a template's amount: it stays.
            if amount > 0, amount != template.amount { patch.amount = amount }
        }
        if let last = schedule.rows.last?.dueDate, case let end = lastPeriod(of: template, in: last),
           end != template.schedule.endDate {
            if end >= template.schedule.startDate {
                var moved = template.schedule
                moved.endDate = end
                patch.schedule = moved
            } else if template.enabled {
                patch.enabled = false
            }
        }
        return patch
    }

    /// The end that keeps `template`'s period of the month of `lastDue`:
    /// `lastDue` itself, or for a monthly template on a later day its day of
    /// that month (the month's last when shorter). A template on the 16th
    /// paying a loan due on the 5th records the last installment too.
    static func lastPeriod(of template: RecurringView, in lastDue: NaiveDate) -> NaiveDate {
        guard case .monthly(let day) = template.schedule.frequency,
              let due = NaiveDay.components(lastDue), Int(day) > due.day,
              let monthEnd = NaiveDay.lastOfMonth(lastDue),
              let period = NaiveDay.adding(Int(day) - due.day, to: lastDue)
        else { return lastDue }
        return min(period, monthEnd)
    }

    /// `templateId`'s part of `installment` among `payers`
    /// (`PayersDraft.split`); the whole installment when it is not among
    /// them.
    static func part(of installment: Int64, for templateId: Uuid, payers: [LoanPayer]) -> Int64 {
        guard let index = payers.firstIndex(where: { $0.recurringId == templateId }) else { return installment }
        return PayersDraft.split(installment, among: payers)[index]
    }

    /// The first period a new template records: the first installment, or
    /// for a loan already running the first one due today or later, so the
    /// installments the bank took before the template existed do not all
    /// come due at once. `nil` when every one is behind.
    static func templateStart(_ schedule: LoanSchedule, firstDue: NaiveDate, today: NaiveDate) -> NaiveDate? {
        guard firstDue < today else { return firstDue }
        return schedule.rows.first { $0.dueDate >= today }?.dueDate
    }

    /// The `CreateRecurring` of a loan's template: an expense of the current
    /// installment with its fee, monthly on the first installment's day from
    /// `templateStart` to the last due date, noted with the loan's name, for
    /// `owner` (`nil` = the author). `nil` when nothing is left to record.
    static func template(
        named name: String,
        terms: LoanTerms,
        schedule: LoanSchedule,
        target: LoanLedgerTarget,
        owner: String?,
        today: NaiveDate
    ) -> Command? {
        guard let last = schedule.rows.last?.dueDate,
              let start = templateStart(schedule, firstDue: terms.firstDue, today: today),
              let amount = currentInstallment(schedule, today: today), amount > 0,
              let cadence = LoanSchedules.monthly(firstDue: terms.firstDue, start: start, end: last)
        else { return nil }
        return .createRecurring(
            transactionKind: .expense,
            amount: amount,
            walletId: target.walletId,
            flowId: target.flowId,
            category: category(target.category),
            note: name.trimmingCharacters(in: .whitespacesAndNewlines),
            schedule: cadence,
            owner: owner
        )
    }

    /// The fields of `loan` that differ from what the form says. A blank
    /// name is sent, for the core to refuse; a blank note clears it.
    static func patch(_ loan: LoanView, name: String, note: String?, terms: LoanTerms) -> LoanPatch {
        var patch = LoanPatch()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != loan.name { patch.name = name }
        let note = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if note != (loan.note ?? "") { patch.note = note }
        let saved = loan.terms
        if terms.principal != saved.principal { patch.principal = terms.principal }
        if terms.annualRatePpm != saved.annualRatePpm { patch.annualRatePpm = terms.annualRatePpm }
        if terms.months != saved.months { patch.months = terms.months }
        if terms.firstDue != saved.firstDue { patch.firstDue = terms.firstDue }
        if terms.installment != saved.installment { patch.installment = terms.installment }
        if terms.upfrontFees != saved.upfrontFees { patch.upfrontFees = terms.upfrontFees }
        if terms.installmentFee != saved.installmentFee { patch.installmentFee = terms.installmentFee }
        return patch
    }

    /// The active expense templates of `templates` that no loan but `loan`
    /// has among its payers, archived loans included: the core keeps a
    /// template to one loan. A loan may take several.
    /// Only those every month, as the installments are: a period takes the
    /// installment of its month (`AppStore.installmentAmount`), so a weekly
    /// template, or one every other month, would record the wrong ones.
    static func linkable(_ templates: [RecurringView], loans: [LoanView], for loan: LoanView?) -> [RecurringView] {
        let taken = Set(loans.filter { $0.id != loan?.id }.flatMap(\.payers).map(\.recurringId))
        return templates.filter {
            !$0.archived && $0.kind == .expense && !taken.contains($0.id) && isEveryMonth($0.schedule)
        }
    }

    /// Monthly with an interval of one.
    static func isEveryMonth(_ schedule: Schedule) -> Bool {
        guard case .monthly = schedule.frequency else { return false }
        return schedule.interval == 1
    }

    /// Whether the early repayment `eventId` asks for more than the loan
    /// takes: the schedule cut it to the debt left, or it comes after the
    /// loan is paid off.
    static func overpays(_ schedule: LoanSchedule, eventId: Uuid) -> Bool {
        schedule.warnings.contains { warning in
            switch warning {
            case .prepaymentClipped(let id), .eventAfterEnd(let id): id == eventId
            case .installmentBelowInterest, .balloon, .fixedPartsAboveInstallment: false
            }
        }
    }

    /// The debt a new early repayment dated `date` can take, read from the
    /// loan's schedule without it: the residual after the last installment
    /// due on or before that day and the events of its stretch, which a new
    /// event follows, its id being the latest. Before the first installment,
    /// the amount borrowed less the repayments already made before it, each
    /// cut to what was left, in the order the schedule applied them.
    static func residual(on date: NaiveDate, schedule: LoanSchedule, terms: LoanTerms, events: [LoanEventView]) -> Int64 {
        if let row = schedule.rows.last(where: { $0.dueDate <= date }) { return row.residual }
        var left = terms.principal
        for id in schedule.eventIdsBeforeFirst {
            guard case .prepayment(_, let amount, _, _)? = events.first(where: { $0.id == id })?.event else { continue }
            left -= min(amount, left)
        }
        return left
    }

    /// Events by date, then by id, as `LoanView.events` lists them.
    static func ordered(_ events: [LoanEventView]) -> [LoanEventView] {
        events.sorted { (day(of: $0.event), $0.id) < (day(of: $1.event), $1.id) }
    }

    private static func day(of event: LoanEvent) -> NaiveDate {
        switch event {
        case .rateChange(let date, _, _), .prepayment(let date, _, _, _): date
        }
    }

    /// A trimmed note, `nil` when blank.
    static func note(_ text: String?) -> String? {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A trimmed category, `nil` (Uncategorized) when blank.
    static func category(_ text: String) -> String? {
        note(text)
    }
}

extension LoanPatch {
    /// `UpdateLoan` refuses a patch that changes nothing.
    var isEmpty: Bool { self == LoanPatch() }
}

nonisolated extension LinkedInstallment {
    /// `installments` by template and month (`key`): a loan has one due
    /// date a month, the first when the core lists two.
    static func index(_ installments: [LinkedInstallment]) -> [String: Int64] {
        Dictionary(
            installments.map { (key($0.recurringId, $0.dueDate), $0.amount) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The templates whose part of the current installment is zero: the
    /// first one due after `today`, else the last, as keep-in-line reads it
    /// (`LoanLink.currentInstallment`).
    static func idle(_ installments: [LinkedInstallment], today: NaiveDate) -> Set<Uuid> {
        let byTemplate = Dictionary(grouping: installments, by: \.recurringId)
        return Set(byTemplate.compactMap { id, rows in
            let sorted = rows.sorted { $0.dueDate < $1.dueDate }
            let current = sorted.first { $0.dueDate > today } ?? sorted.last
            return current?.amount == 0 ? id : nil
        })
    }

    /// The templates the monthly totals count: all of them but the `idle`
    /// ones.
    static func counted(_ templates: [RecurringView], idle: Set<Uuid>) -> [RecurringView] {
        idle.isEmpty ? templates : templates.filter { !idle.contains($0.id) }
    }

    /// `items` without the periods whose part of the month's installment is
    /// zero in `installments` (`index`): there is nothing to record, and the
    /// core refuses an amount of zero. They stay pending in the core and come
    /// back if the part grows.
    static func recordable(_ items: [PendingRecurring], installments: [String: Int64]) -> [PendingRecurring] {
        items.compactMap { item in
            var item = item
            item.due.removeAll { installments[key(item.template.id, $0)] == 0 }
            return item.due.isEmpty ? nil : item
        }
    }

    /// `templateId` and the month of `date`, `yyyy-MM`: a monthly
    /// template's period and the loan's due date of the same month meet
    /// here whatever their days.
    static func key(_ templateId: Uuid, _ date: NaiveDate) -> String {
        "\(templateId)/\(date.prefix(7))"
    }
}
