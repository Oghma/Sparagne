import SwiftUI
import SparagneCore

/// «Nuovo prestito» and «Modifica prestito»: the terms as typed, the home it
/// is on and who owns it, who pays the installments, and a live preview of
/// the schedule they make. The draft reads every figure; the sheet only
/// shows what it made of them.
struct LoanSheet: View {
    let store: AppStore
    /// `nil` for a new loan.
    let loan: LoanView?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: LoanDraft
    /// The draft as the sheet opened: what the save compares against, so a
    /// part of the loan left alone is not written again.
    private let initial: LoanDraft
    /// The schedule of the terms as typed, asked of the core whenever they
    /// change; `nil` while they make none.
    @State private var preview: LoanSchedule?
    @State private var working = false
    /// The list under the CATEGORY field (`CategoryFormField`).
    @State private var completion = CategoryCompletionModel()
    /// The row the sheet last filled in (`PayersDraft.filling`): while its
    /// part is still that one, a change of its template fills it in again.
    @State private var prefill: PayersDraft.Row?

    init(store: AppStore, loan: LoanView? = nil) {
        self.store = store
        self.loan = loan
        let draft: LoanDraft
        if let loan {
            draft = LoanDraft(loan: loan)
        } else {
            var new = LoanDraft(firstDue: Self.firstOfNextMonth())
            new.payment = .create
            new.target = LoanTargetRows.defaults(store)
            new.owners = OwnersDraft(person: store.currentAuthor)
            draft = new
        }
        initial = draft
        _draft = State(initialValue: draft)
    }

    private var isNew: Bool { loan == nil }
    private var terms: LoanTerms? { try? draft.terms(currency: store.currency).get() }

    var body: some View {
        FormSheet(
            isNew ? String(localized: "New loan") : String(localized: "Edit loan"),
            subtitle: String(localized: "The amortization schedule follows from the terms: the bank charges the installments itself, Sparagne keeps count of the debt."),
            width: 720
        ) {
            FormGroup {
                // The note beside the name: the canvas has no row for it.
                FormRow(String(localized: "Name")) {
                    HStack(spacing: 10) {
                        FormTextField(label: String(localized: "Name"), text: $draft.name).frame(width: Metrics.scaled(260))
                        FormTextField(label: String(localized: "Note"), text: $draft.note, prompt: String(localized: "note, optional"))
                    }
                }
                FormRow(String(localized: "Amount")) {
                    UnitField(label: String(localized: "Amount"), text: $draft.principal, unit: "\u{20AC}").frame(width: Metrics.scaled(160))
                }
                rateRow
                if draft.rateIsEstimate {
                    FormNote(String(localized: "Estimate: the nominal rate is worked out without fees. If the bank states it, choose Nominal for the exact installment."))
                }
                durationRow
                FormRow(String(localized: "First installment")) {
                    HStack(spacing: 10) {
                        LoanDayField(label: String(localized: "First installment"), date: $draft.firstDue).frame(width: Metrics.scaled(200))
                        hint(String(localized: "then every month, on day \(Calendar.current.component(.day, from: draft.firstDue))"))
                    }
                }
                installmentRow
                FormRow(String(localized: "Upfront fees")) {
                    HStack(spacing: 10) {
                        UnitField(label: String(localized: "Upfront fees"), text: $draft.upfrontFees, unit: "\u{20AC}", prompt: "0,00")
                            .frame(width: Metrics.scaled(130))
                        hint(String(localized: "application, survey, substitute tax"))
                    }
                }
                FormRow(String(localized: "Fee per installment")) {
                    HStack(spacing: 10) {
                        UnitField(label: String(localized: "Fee per installment"), text: $draft.installmentFee, unit: "\u{20AC}", prompt: "0,00")
                            .frame(width: Metrics.scaled(130))
                        hint(String(localized: "collection fee, if the bank charges it"))
                    }
                }
            }
            homeGroup
            if isNew { paymentGroup } else { payersGroup }
            previewGroup
        } footer: {
            footerNote
            FormCancelButton(shortcut: !completion.isOpen) { dismiss() }
                .disabled(working)
            FormPrimaryButton(
                title: isNew ? String(localized: "Create loan") : String(localized: "Save"),
                shortcut: !completion.isOpen
            ) {
                submit()
            }
            .disabled(!canSubmit || working)
        }
        .hangingCategoryList(completion)
        .task(id: PreviewKey(terms: terms, events: loan?.events ?? [])) {
            guard let terms else {
                preview = nil
                return
            }
            preview = await store.previewLoan(terms: terms, events: loan?.events ?? [])
        }
        .onChange(of: draft.payers.rows.map(\.recurringId)) { old, new in
            fillPayers(old: old, new: new)
        }
    }

    /// A payer added, or the template changed of the row last filled in
    /// while its part is still the one filled: that row's part from the
    /// templates' amounts (`PayersDraft.filling`). The other rows, saved or
    /// typed, stay as they are.
    private func fillPayers(old: [Uuid?], new: [Uuid?]) {
        let index: Int
        if new.count > old.count {
            index = new.count - 1
        } else if new.count == old.count,
                  let prefill,
                  let row = draft.payers.rows.firstIndex(where: { $0.id == prefill.id }),
                  old[row] != new[row],
                  draft.payers.rows[row].kind == prefill.kind,
                  draft.payers.rows[row].text == prefill.text {
            index = row
        } else {
            return
        }
        let amounts = Dictionary(
            store.recurringTemplates.map { ($0.id, $0.amount) },
            uniquingKeysWith: { first, _ in first }
        )
        draft.payers = draft.payers.filling(index, amounts: amounts, installment: nextInstallment)
        prefill = draft.payers.rows[index]
    }

    private struct PreviewKey: Equatable {
        let terms: LoanTerms?
        let events: [LoanEventView]
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Face.ui(12))
            .foregroundStyle(Ink.text3)
            .lineLimit(1)
    }

    // MARK: - Rate, duration, installment

    /// [TAN | TAEG] and the rate; with the TAEG, the TAN the draft worked out
    /// beside it.
    private var rateRow: some View {
        FormRow(String(localized: "Rate")) {
            HStack(spacing: 10) {
                SegmentedStrip(
                    options: [LoanDraft.RateKind.tan, .taeg],
                    selection: $draft.rateKind,
                    label: { $0 == .tan ? Self.tanLabel : Self.taegLabel },
                    name: String(localized: "Rate"),
                    fixed: true
                )
                UnitField(label: draft.rateKind == .tan ? Self.tanLabel : Self.taegLabel, text: $draft.rate, unit: "%")
                    .frame(width: Metrics.scaled(100))
                if let terms, draft.rateIsEstimate || draft.solvesRate {
                    hint("\(Self.tanLabel) \(WealthText.rate(terms.annualRatePpm, decimals: 3))")
                }
            }
        }
    }

    private var durationRow: some View {
        FormRow(String(localized: "Duration")) {
            HStack(spacing: 10) {
                UnitField(label: String(localized: "Duration"), text: $draft.duration).frame(width: Metrics.scaled(64))
                SegmentedStrip(
                    options: [LoanDraft.DurationUnit.years, .months],
                    selection: $draft.durationUnit,
                    label: { $0 == .years ? String(localized: "years") : String(localized: "months") },
                    name: String(localized: "Duration"),
                    fixed: true
                )
                if let terms {
                    hint(String(localized: "\(Int(terms.months)) monthly installments"))
                }
            }
        }
    }

    /// [Calcolata | Come da contratto]: the installment the preview worked
    /// out, or the contract's as typed.
    private var installmentRow: some View {
        FormRow(String(localized: "Installment")) {
            HStack(spacing: 10) {
                SegmentedStrip(
                    options: [LoanDraft.InstallmentMode.computed, .contract],
                    selection: $draft.installmentMode,
                    label: { $0 == .computed ? String(localized: "Computed") : String(localized: "As in the contract") },
                    name: String(localized: "Installment"),
                    fixed: true
                )
                switch draft.installmentMode {
                case .computed:
                    if let first = preview?.rows.first {
                        Text(WealthText.euro(first.payment))
                            .font(Face.ui(13, .semibold))
                            .foregroundStyle(Ink.text)
                        if draft.rateIsEstimate {
                            RowTag(text: String(localized: "estimate"), tint: Ink.accent, opacity: 0.14)
                        } else {
                            hint(String(localized: "worked out from the rate"))
                        }
                    }
                case .contract:
                    UnitField(label: String(localized: "Installment"), text: $draft.installment, unit: "\u{20AC}")
                        .frame(width: Metrics.scaled(130))
                    // A total with the collection fee in it would count the
                    // fee twice, with «Spese per rata».
                    hint(String(localized: "without the fee per installment"))
                }
            }
        }
    }

    // MARK: - Pagamento

    /// Crea ricorrenza, Collega a una esistente or Nessuna, and what each
    /// needs.
    private var paymentGroup: some View {
        let templates = store.linkableRecurring(for: nil)
        return VStack(alignment: .leading, spacing: 8) {
            FormGroupLabel(String(localized: "Payment"))
            HStack(spacing: 8) {
                ChoiceCard(
                    title: String(localized: "Create recurring entry"),
                    detail: monthlyDetail,
                    selected: draft.payment == .create
                ) { draft.payment = .create }
                ChoiceCard(
                    title: String(localized: "Link to an existing one"),
                    detail: String(localized: "the amount follows the schedule"),
                    selected: draft.payment == .link
                ) { draft.payment = .link }
                ChoiceCard(
                    title: String(localized: "loan.payment.none", defaultValue: "None"),
                    detail: String(localized: "you record the installments"),
                    selected: draft.payment == .none
                ) { draft.payment = .none }
            }
            switch draft.payment {
            case .create:
                FormGroup {
                    LoanTargetRows(store: store, target: $draft.target, completion: completion)
                }
            case .link:
                FormGroup {
                    if templates.isEmpty {
                        FormNote(String(localized: "No expense template to link"), indented: false)
                    } else {
                        PayersField(store: store, draft: $draft.payers, installment: nextInstallment)
                        FormNote(
                            linkWarning(templates.first { $0.id == draft.payers.rows.first?.recurringId }),
                            tone: .warning,
                            indented: false
                        )
                    }
                }
            case .none:
                EmptyView()
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Hairline() }
    }

    /// What linking `template` does to it: its part of the schedule's
    /// installment replaces the amount typed in it, and its last due date
    /// becomes its end (`LoanLink.alignment`), said with the figures once the
    /// terms make a schedule and the payers read.
    private func linkWarning(_ template: RecurringView?) -> String {
        let general = String(localized: "Its amount and end follow the schedule from now on, what was typed in it included.")
        guard let template, let preview, case .success(let payers) = draft.payers.payers(currency: store.currency) else {
            return general
        }
        let patch = LoanLink.alignment(of: template, to: preview, today: CoreDate.day(Date()), payers: payers)
        let name = RecurringTitle.of(template)
        let end = (patch.schedule?.endDate ?? template.schedule.endDate).map { RecurringDayText.full($0) }
            ?? TransactionRow.placeholder
        if let amount = patch.amount {
            return String(localized: "Linked, \u{00AB}\(name)\u{00BB} goes from \(WealthText.euro(template.amount)) to \(WealthText.euro(amount)) and ends on \(end): the schedule's installment replaces what was typed in it.")
        }
        if patch.schedule != nil {
            return String(localized: "Linked, \u{00AB}\(name)\u{00BB} keeps its amount and ends on \(end), with the schedule's last installment.")
        }
        return general
    }

    /// «una nuova, 948,42 € al mese»: the template's amount, fee included.
    private var monthlyDetail: String {
        guard let first = preview?.rows.first else { return String(localized: "a new one, monthly") }
        return String(localized: "a new one, \(WealthText.euro(first.payment + first.fee)) a month")
    }

    // MARK: - Casa, intestatari, chi paga

    /// The installment the payers' parts preview splits: the first one due
    /// from today on, with its fee, else the first.
    private var nextInstallment: Int64? {
        guard let rows = preview?.rows, !rows.isEmpty else { return nil }
        let today = CoreDate.day(Date())
        let row = rows.first { $0.dueDate >= today } ?? rows[0]
        return row.payment + row.fee
    }

    /// The homes a loan may go on: the running ones, and the one it is on.
    private var homes: [AssetView] {
        store.assets.filter { !$0.archived || $0.id == loan?.assetId }
    }

    /// «Casa» and «Intestato a»: on a home the loan takes its owners;
    /// on none, its own.
    private var homeGroup: some View {
        let home = draft.assetId.flatMap { id in store.assets.first { $0.id == id } }
        return FormGroup {
            FormRow(String(localized: "loan.group.home", defaultValue: "Home")) {
                FormMenu(
                    label: String(localized: "loan.group.home", defaultValue: "Home"),
                    value: home?.name ?? String(localized: "home.mortgage.none", defaultValue: "None")
                ) {
                    Button(String(localized: "home.mortgage.none", defaultValue: "None")) { draft.assetId = nil }
                    if !homes.isEmpty { Divider() }
                    ForEach(homes, id: \.id) { home in
                        Button(home.name) { draft.assetId = home.id }
                    }
                }
                .frame(width: Metrics.scaled(260))
                .disabled(homes.isEmpty)
            }
            if let home {
                FormRow(String(localized: "Owned by")) {
                    hint("\(String(localized: "as the home")) \u{00B7} \(OwnersText.list(home.owners))")
                }
            } else {
                FormRow(String(localized: "Owned by"), alignment: .top) {
                    OwnersField(draft: $draft.owners, people: store.assignablePeople)
                }
                if let loan, !loan.ownersSet, draft.owners == initial.owners {
                    FormNote(String(localized: "To confirm: whoever created the loan, until you save its owners."))
                }
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Hairline() }
    }

    /// «Chi paga le rate», editing a loan.
    private var payersGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            FormGroupLabel(String(localized: "Who pays the installments"))
            PayersField(store: store, draft: $draft.payers, installment: nextInstallment, loan: loan)
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Hairline() }
    }

    // MARK: - Anteprima

    @ViewBuilder
    private var previewGroup: some View {
        if let preview, let first = preview.rows.first, let last = preview.rows.last {
            VStack(alignment: .leading, spacing: 8) {
                PreviewBlock(figures: [
                    PreviewFigure(
                        label: String(localized: "Installment"),
                        value: WealthText.euro(first.payment),
                        caption: first.fee > 0 ? String(localized: "plus \(LedgerMoney.bare(first.fee)) of fees") : nil
                    ),
                    PreviewFigure(
                        label: String(localized: "Last installment"),
                        value: WealthText.euro(last.payment),
                        caption: RecurringDayText.full(last.dueDate)
                    ),
                    PreviewFigure(label: String(localized: "Total interest"), value: WealthText.euro(preview.totalInterest)),
                    PreviewFigure(
                        label: String(localized: "APR"),
                        value: preview.taegPpm.map { WealthText.rate($0) } ?? TransactionRow.placeholder,
                        caption: (terms?.upfrontFees ?? 0) > 0 || (terms?.installmentFee ?? 0) > 0
                            ? String(localized: "with the fees")
                            : nil
                    ),
                    PreviewFigure(
                        label: String(localized: "Total cost of credit"),
                        value: WealthText.euro(preview.totalCost),
                        caption: String(localized: "interest and fees")
                    ),
                ])
                ForEach(preview.warnings, id: \.self) { warning in
                    FormNote(WealthText.warning(warning), tone: .warning, indented: false)
                }
            }
        }
    }

    // MARK: - Footer

    /// At the footer's left: what is missing or wrong, else what the button
    /// does beside the loan.
    @ViewBuilder
    private var footerNote: some View {
        let words: (String, Bool)? = if case .failure(let error) = draft.terms(currency: store.currency) {
            error.message.isEmpty ? nil : (error.message, !isBlank(error.field))
        } else if case .failure(let error) = draft.loanName() {
            (error.message, false)
        } else if isNew, case .failure(let error) = draft.paymentRequest(currency: store.currency) {
            error.message.isEmpty ? nil : (error.message, true)
        } else if let error = ownersError {
            (OwnersFieldText.error(error), true)
        } else if let error = payersError {
            (PayersField.error(error), true)
        } else if isNew, draft.payment == .create {
            (String(localized: "also creates the recurring entry \u{00AB}\(draftName)\u{00BB}"), false)
        } else {
            nil
        }
        Text(words?.0 ?? "")
            .font(Face.ui(11.5))
            .foregroundStyle(words?.1 == true ? Ink.negative : Ink.text3)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var draftName: String {
        (try? draft.loanName().get()) ?? ""
    }

    /// An error on a field still empty is guidance, not a mistake.
    private func isBlank(_ field: LoanDraftError.Field) -> Bool {
        let text: String = switch field {
        case .name: draft.name
        case .principal: draft.principal
        case .rate: draft.rate
        case .duration: draft.duration
        case .installment: draft.installment
        case .upfrontFees: draft.upfrontFees
        case .installmentFee: draft.installmentFee
        case .firstDue, .payment, .date, .amount, .fee: "x"
        }
        return text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var canSubmit: Bool {
        guard terms != nil, !draftName.isEmpty else { return false }
        if isNew, case .failure = draft.paymentRequest(currency: store.currency) { return false }
        return ownersError == nil && payersError == nil
    }

    /// Why the owners typed cannot be saved; nothing on a home, whose owners
    /// the loan takes, or while they are as they were.
    private var ownersError: OwnersDraftError? {
        guard draft.assetId == nil, draft.owners != initial.owners else { return nil }
        if case .failure(let error) = draft.owners.shares() { return error }
        return nil
    }

    /// Why the payers typed cannot be saved, once they changed.
    private var payersError: PayersDraftError? {
        draft.payers == initial.payers ? nil : PayersField.problem(draft.payers)
    }

    /// One batch: the terms, the home, the owners and the payers, each only
    /// when it changed (`AppStore.saveLoan`).
    private func submit() {
        guard !working, canSubmit else { return }
        $working.run {
            if await store.saveLoan(draft, editing: loan, initial: initial) { dismiss() }
        }
    }

    // MARK: - Seeds

    static var tanLabel: String { String(localized: "loan.tan", defaultValue: "Nominal") }
    static var taegLabel: String { String(localized: "loan.taeg", defaultValue: "APR") }

    /// The first day of next month: where a loan signed now usually starts.
    private static func firstOfNextMonth(_ now: Date = Date(), calendar: Calendar = .current) -> Date {
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return calendar.date(byAdding: .month, value: 1, to: start) ?? now
    }
}
