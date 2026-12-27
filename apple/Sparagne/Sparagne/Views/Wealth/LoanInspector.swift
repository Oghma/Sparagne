import SwiftUI
import SparagneCore

/// The Patrimonio's inspector: one loan's terms, where it stands today, its
/// residual debt over time, its events and how its installments reach the
/// ledger. What changes the loan opens a sheet of the window; what links or
/// unlinks it acts at once.
struct LoanInspector: View {
    let store: AppStore
    @Environment(WindowCommands.self) private var commands
    let loan: LoanView
    /// The core's, for a loan not archived; an archived one's is worked out
    /// from its schedule.
    let overview: LoanOverview?
    let today: NaiveDate
    /// The household's figures or the PERSONA's: under a person each money
    /// line of «Casa» and «A oggi» gets their part under it.
    var shown = WealthShown.pick(nil, person: nil)

    /// The loan's whole schedule, asked of the core whenever the loan
    /// changes. `nil` until the first answer.
    @State private var schedule: LoanSchedule?
    /// A command in flight: the buttons wait for it.
    @State private var working = false
    /// «Scollega» pressed: the alert names the payers it takes off.
    @State private var confirmingUnlink = false

    /// An archived loan is restored before it changes.
    private var editable: Bool { store.canWrite && !loan.archived }

    private var figures: LoanOverview? {
        overview ?? schedule.map { LoanFacts.overview(of: loan, schedule: $0, today: today) }
    }

    var body: some View {
        InspectorShell(
            title: loan.name,
            subtitle: WealthText.summary(loan),
            footerDisabled: working
        ) {
            if store.canWrite { moreMenu }
        } content: {
            termsGroup
            homeGroup
            chartGroup
            todayGroup
            eventsGroup
            paymentGroup
            if let note = loan.note, !note.isEmpty {
                FormGroup(String(localized: "Note")) {
                    Text(note)
                        .font(Face.row)
                        .foregroundStyle(Ink.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } footer: {
            Button {
                commands.send(.loanSheet(.schedule(loan.id)))
            } label: {
                Text(String(localized: "Amortization schedule\u{2026}")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.chrome())
            if loan.archived, store.canWrite {
                Button(String(localized: "Restore")) {
                    $working.run { await store.setLoanArchived(loan, false) }
                }
                .buttonStyle(.chrome(.ghost, small: true))
            }
        }
        .task(id: loan) {
            schedule = await store.loanSchedule(loan.id)
        }
        .alert(
            String(localized: "Unlink \u{00AB}\(loan.name)\u{00BB} from who pays it?"),
            isPresented: $confirmingUnlink
        ) {
            Button(String(localized: "Unlink"), role: .destructive) {
                $working.run { await store.linkLoan(loan, to: nil) }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(Self.unlinkMessage(loan.payers.map { payer in
                template(payer.recurringId).map(RecurringTitle.of) ?? payer.recurringId
            }))
        }
    }

    /// What «Scollega» does to `payers`, by their titles: off the loan, each
    /// keeps the amount and the end it has.
    static func unlinkMessage(_ payers: [String]) -> String {
        let names = payers.map { "\u{00AB}\($0)\u{00BB}" }.formatted(.list(type: .and))
        return String(localized: "\(names): the amount and the end stay as they are, and no longer follow the plan.")
    }

    // MARK: - Heading

    /// Modifica…, Aggiungi evento… and archive or restore.
    private var moreMenu: some View {
        Menu {
            if !loan.archived {
                Button(String(localized: "Edit\u{2026}")) { commands.send(.loanSheet(.edit(loan.id))) }
                Button(String(localized: "Add event\u{2026}")) { commands.send(.loanSheet(.addEvent(loan.id))) }
                Divider()
                Button(String(localized: "Archive"), role: .destructive) {
                    $working.run { await store.setLoanArchived(loan, true) }
                }
            } else {
                Button(String(localized: "Restore")) {
                    $working.run { await store.setLoanArchived(loan, false) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.text2)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(working)
        .accessibilityLabel(String(localized: "More actions"))
        .explained(loan.archived
            ? String(localized: "Restore the loan")
            : String(localized: "Edit the loan, add a rate change or an early repayment, or archive it"))
    }

    // MARK: - Termini

    private var termsGroup: some View {
        let terms = loan.terms
        let taeg = figures?.taegPpm ?? schedule?.taegPpm
        let last = figures?.endDate ?? schedule?.rows.last?.dueDate
        return FormGroup(String(localized: "Terms")) {
            VStack(spacing: 0) {
                WealthFact(String(localized: "Amount"), LedgerMoney.bare(terms.principal))
                WealthFact(String(localized: "Current rate"), WealthText.rate(LoanFacts.currentRate(loan, today: today)), help: WealthHint.nominalRate)
                WealthFact(
                    String(localized: "APR"),
                    taeg.map { WealthText.rate($0) } ?? TransactionRow.placeholder,
                    help: WealthHint.apr
                )
                WealthFact(String(localized: "Duration"), WealthText.durationWithCount(months: terms.months))
                WealthFact(String(localized: "First installment"), RecurringDayText.full(terms.firstDue))
                WealthFact(String(localized: "Last installment"), last.map { RecurringDayText.full($0) } ?? TransactionRow.placeholder)
                if terms.upfrontFees > 0 {
                    WealthFact(String(localized: "Upfront fees"), LedgerMoney.bare(terms.upfrontFees), help: WealthHint.upfrontFees)
                }
                if terms.installmentFee > 0 {
                    WealthFact(String(localized: "Fee per installment"), LedgerMoney.bare(terms.installmentFee), help: WealthHint.installmentFee)
                }
            }
        }
    }

    // MARK: - Casa e intestatari

    /// The home the loan is on, archived or not.
    private var home: AssetView? {
        loan.assetId.flatMap { id in store.assets.first { $0.id == id } }
    }

    /// The owners whose shares split the loan: the home's while it is on one
    /// (`LoanView.owners` is already them).
    private var owners: [OwnerShare] { loan.owners }

    /// The PERSONA's share of this loan, when one is picked and owns some.
    private var personShare: (person: String, bp: UInt32)? {
        guard let person = shown.person, let bp = OwnersText.share(of: person, in: owners) else { return nil }
        return (person, bp)
    }

    /// «la tua parte (50%) 76.245,48» under a money line, under PERSONA:
    /// `known` when the core counted it, else `amount` split among the owners.
    @ViewBuilder
    private func partLine(_ amount: Int64, owners: [OwnerShare]? = nil, known: Int64? = nil) -> some View {
        let among = owners ?? self.owners
        if let share = personShare,
           let part = known ?? OwnersText.part(of: amount, owners: among, person: share.person),
           let bp = OwnersText.share(of: share.person, in: among) {
            HStack {
                Text(String(localized: "their part (\(OwnersText.percent(bp)))")).foregroundStyle(Ink.text3)
                Spacer(minLength: 8)
                Text(LedgerMoney.bare(part)).foregroundStyle(Ink.text2).lineLimit(1)
            }
            .font(Face.ui(11.5))
            .frame(minHeight: 18)
            .accessibilityElement(children: .combine)
        }
    }

    /// «Casa» for a loan on a home: the home, its value, the debt on it and
    /// what is left, growing with each installment. Without a home, who owns
    /// the loan.
    @ViewBuilder
    private var homeGroup: some View {
        if let home {
            let house = shown.houses[home.id]
            FormGroup(String(localized: "loan.group.home", defaultValue: "Home")) {
                VStack(spacing: 0) {
                    HStack {
                        Text(String(localized: "loan.group.home", defaultValue: "Home")).foregroundStyle(Ink.text2)
                        Spacer(minLength: 8)
                        Text(home.name).fontWeight(.semibold).foregroundStyle(Ink.text).lineLimit(1)
                        if store.canWrite, !home.archived {
                            Button(String(localized: "Open home")) {
                                commands.send(.editHome(home.id))
                            }
                            .buttonStyle(.chrome(.ghost, small: true))
                        }
                    }
                    .font(Face.row)
                    .frame(minHeight: 22)
                    .overlay(alignment: .bottom) { DashedRule() }
                    WealthFact(String(localized: "Owned by"), "\(String(localized: "as the home")) \u{00B7} \(OwnersText.list(home.owners))")
                    if let house {
                        WealthFact(String(localized: "Home value"), LedgerMoney.bare(house.value), help: WealthHint.deedPrice)
                        partLine(house.value, owners: home.owners, known: shown.housePart(home.id, .value))
                        WealthFact(String(localized: "Remaining debt"), LedgerMoney.bare(house.debt))
                        partLine(house.debt, owners: home.owners, known: shown.housePart(home.id, .debt))
                        if house.loanIds.count > 1, let residual = figures?.residual {
                            WealthFact(String(localized: "of which this loan"), LedgerMoney.bare(residual), tint: Ink.text2)
                        }
                        WealthFact(
                            String(localized: "Equity in the home"),
                            LedgerMoney.bare(house.equity),
                            tint: house.equity < 0 ? Ink.negative : Ink.text,
                            help: WealthHint.equity
                        )
                        partLine(house.equity, owners: home.owners, known: shown.housePart(home.id, .equity))
                    }
                }
                note(home.archived
                    ? String(localized: "The home is archived: this loan counts among the debts on no home.")
                    : String(localized: "Grows with each installment. The value is the deed's, it does not follow the market."))
            }
        } else {
            FormGroup(String(localized: "Owned by")) {
                HStack(spacing: 6) {
                    Text(OwnersText.list(owners))
                        .font(Face.row)
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                    if !loan.ownersSet { SetupTag(text: String(localized: "to confirm")).help(WealthHint.ownersToConfirm) }
                    Spacer(minLength: 4)
                    if editable, !loan.ownersSet {
                        Button(String(localized: "Confirm")) {
                            $working.run { await store.setLoanOwners(loan, owners: loan.owners) }
                        }
                        .buttonStyle(.chrome(.ghost, small: true))
                        .disabled(working)
                        .explained(String(localized: "Keeps the owners shown here as the loan's own"))
                    }
                    if editable {
                        Button(String(localized: "Edit\u{2026}")) { commands.send(.loanSheet(.edit(loan.id))) }
                            .buttonStyle(.chrome(.ghost, small: true))
                    }
                }
                if !loan.ownersSet {
                    note(String(localized: "Whoever created the loan, until someone sets the owners."))
                }
            }
        }
    }

    // MARK: - A oggi

    @ViewBuilder
    private var todayGroup: some View {
        if let figures {
            FormGroup(String(localized: "As of today")) {
                VStack(spacing: 0) {
                    WealthFact(String(localized: "Capital repaid"), LedgerMoney.bare(figures.capitalRepaid), help: String(localized: "How much of the amount lent has gone back, early repayments included"))
                    partLine(figures.capitalRepaid)
                    WealthFact(String(localized: "Interest paid"), LedgerMoney.bare(figures.interestPaid))
                    partLine(figures.interestPaid)
                    WealthFact(String(localized: "Interest to pay"), LedgerMoney.bare(figures.interestLeft), help: String(localized: "The interest of the installments still to come, if nothing changes"))
                    partLine(figures.interestLeft)
                    WealthFact(String(localized: "Total cost"), LedgerMoney.bare(figures.totalCost), help: WealthHint.totalCost)
                    partLine(figures.totalCost)
                }
                if let schedule {
                    note(WealthText.costNote(
                        totalCost: schedule.totalCost,
                        totalInterest: schedule.totalInterest,
                        upfrontFees: loan.terms.upfrontFees
                    ))
                }
                // What the schedule says of itself; what the ledger recorded
                // is information, under Pagamento, not a warning, and so are
                // fixed parts above a shorter last installment.
                ForEach(figures.warnings, id: \.self) { warning in
                    FormNote(WealthText.warning(warning), tone: warning.isInformation ? .plain : .warning, indented: false)
                }
            }
        }
    }

    // MARK: - Il grafico

    @ViewBuilder
    private var chartGroup: some View {
        if let schedule, !schedule.rows.isEmpty {
            FormGroup(String(localized: "Remaining debt over time")) {
                LoanChartView(
                    chart: LoanChart.build(loan: loan, schedule: schedule, today: today),
                    name: loan.name,
                    houseValue: home.flatMap { shown.houses[$0.id] }?.value
                )
                .help(String(localized: "The debt left after each installment: behind today darker, a dot on each event, the home's deed price as a dashed line"))
            }
        }
    }

    // MARK: - Eventi

    private var eventsGroup: some View {
        let previous = LoanFacts.previousRates(loan)
        return FormGroup(String(localized: "Events")) {
            if loan.events.isEmpty {
                note(String(localized: "No rate changes or early repayments."))
            }
            VStack(spacing: 0) {
                ForEach(loan.events, id: \.id) { view in
                    eventRow(view, previousRate: previous[view.id])
                }
            }
            if editable {
                Button {
                    commands.send(.loanSheet(.addEvent(loan.id)))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(String(localized: "Add event\u{2026}"))
                    }
                }
                .buttonStyle(.chrome(.ghost, small: true))
                .padding(.leading, -8)
                .disabled(working)
                .explained(String(localized: "A new rate from the bank, or a part of the debt paid back early: the schedule is worked out again"))
            }
        }
    }

    private func eventRow(_ view: LoanEventView, previousRate: UInt32?) -> some View {
        let kind = WealthText.kind(view.event)
        return HStack(spacing: 6) {
            HStack(spacing: 0) {
                Text(kind).foregroundStyle(Ink.text2)
                Text(verbatim: " \u{00B7} ").foregroundStyle(Ink.text3)
                Text(RecurringDayText.full(view.event.effectiveDate)).foregroundStyle(Ink.text)
                Text(verbatim: " \u{00B7} ").foregroundStyle(Ink.text3)
                Text(WealthText.detail(view.event, previousRate: previousRate))
                    .foregroundStyle(Ink.text)
                    .layoutPriority(-1)
            }
            .lineLimit(1)
            .help(WealthText.event(view.event, previousRate: previousRate))
            Spacer(minLength: 4)
            if editable {
                SetupIconButton(
                    symbol: "xmark",
                    help: String(localized: "Remove \(kind.lowercased())"),
                    label: String(localized: "Remove \(kind.lowercased())"),
                    symbolSize: 9,
                    symbolWeight: .semibold
                ) {
                    $working.run { await store.removeLoanEvent(view.id, from: loan) }
                }
                .disabled(working)
            }
        }
        .font(Face.row)
        .frame(minHeight: 24)
        .overlay(alignment: .bottom) { DashedRule() }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Pagamento

    /// «Chi paga le rate»: each payer template with its part of the next
    /// installment and what it recorded, then the months everyone recorded
    /// and the amounts, as information: history older than the vault and
    /// skipped months are normal.
    private var paymentGroup: some View {
        let names = store.names
        let payers = loan.payers
        return FormGroup(String(localized: "Payment")) {
            VStack(spacing: 0) {
                if payers.isEmpty {
                    WealthFact(
                        String(localized: "loan.recurring", defaultValue: "Recurring entry"),
                        String(localized: "loan.recurring.none", defaultValue: "none")
                    )
                }
                ForEach(payers, id: \.recurringId) { payer in
                    payerRow(payer, names: names)
                }
                if !payers.isEmpty, let figures {
                    if let months = figures.registeredMonths {
                        WealthFact(
                            payers.count > 1 ? String(localized: "Months recorded by everyone") : String(localized: "Recorded in the ledger"),
                            String(localized: "\(Int(months)) of \(Int(figures.paidCount))"),
                            tint: Ink.text2,
                            help: String(localized: "Months whose installment is in the Ledger, out of those fallen due: only what is recorded from Ricorrenze counts")
                        )
                    }
                    WealthFact(
                        String(localized: "Recorded"),
                        String(localized: "\(LedgerMoney.bare(figures.registeredAmount)) of \(LedgerMoney.bare(figures.dueAmount))"),
                        tint: Ink.text2,
                        help: String(localized: "What was recorded out of what fell due; a gap is normal for installments from before Sparagne")
                    )
                }
            }
            ForEach(payers.compactMap { template($0.recurringId) }.filter(\.archived), id: \.id) { template in
                FormNote(
                    String(localized: "\u{00AB}\(RecurringTitle.of(template))\u{00BB} is archived: its installments no longer come due"),
                    tone: .warning,
                    indented: false
                )
            }
            if payers.isEmpty {
                note(String(localized: "Without a recurring entry the installments are yours to record."))
            }
            if editable {
                HStack(spacing: 6) {
                    if payers.isEmpty {
                        linkMenu
                        Button(String(localized: "Create recurring entry\u{2026}")) {
                            commands.send(.loanSheet(.createRecurring(loan.id)))
                        }
                        .buttonStyle(.chrome(small: true))
                        .explained(String(localized: "Makes a monthly expense that proposes each installment on its day"))
                    } else {
                        Button(String(localized: "Who pays\u{2026}")) { commands.send(.loanSheet(.edit(loan.id))) }
                            .buttonStyle(.chrome(small: true))
                            .explained(String(localized: "The recurring entries that record the installments, and the part each one pays"))
                        Button(String(localized: "Unlink\u{2026}")) { confirmingUnlink = true }
                        .buttonStyle(.chrome(small: true))
                        .help(String(localized: "Takes every payer off the loan"))
                    }
                }
                .padding(.top, 2)
                .disabled(working)
            }
        }
    }

    private func template(_ id: Uuid) -> RecurringView? {
        store.recurringTemplates.first { $0.id == id }
    }

    /// «elisa · giorno 5 · 220,20 · 11 registrate (2.422,20)».
    private func payerRow(_ payer: LoanPayer, names: NameBook) -> some View {
        let template = template(payer.recurringId)
        let recorded = figures?.payers.first { $0.recurringId == payer.recurringId }
        let next = figures?.nextDue.flatMap { store.installmentAmount(recurringId: payer.recurringId, periodDate: $0) }
        var detail: [String] = []
        if let template, case .monthly(let day) = template.schedule.frequency {
            detail.append(String(localized: "day \(Int(day))"))
        }
        if let next { detail.append(LedgerMoney.bare(next)) }
        if let recorded {
            detail.append(String(localized: "\(Int(recorded.registeredCount)) recorded (\(LedgerMoney.bare(recorded.registeredAmount)))"))
        }
        let who = template.map { $0.owner.isEmpty ? RecurringTitle.of($0) : $0.owner } ?? TransactionRow.placeholder
        return HStack(alignment: .firstTextBaseline) {
            Text(who).foregroundStyle(Ink.text2).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail.joined(separator: " \u{00B7} "))
                .fontWeight(.semibold)
                .foregroundStyle(template?.archived == true ? Ink.text3 : Ink.text)
                .lineLimit(1)
            if let template {
                // «Apri ricorrenza»: the Ricorrenze tab, on this template.
                SetupIconButton(
                    symbol: "arrow.up.forward",
                    help: String(localized: "Open recurring entry"),
                    label: String(localized: "Open \(RecurringTitle.of(template))"),
                    symbolSize: 9,
                    symbolWeight: .semibold
                ) {
                    store.openRecurring(template.id)
                }
            }
        }
        .font(Face.row)
        .frame(minHeight: 22)
        .overlay(alignment: .bottom) { DashedRule() }
        .help(template.map { t in
            [RecurringTitle.of(t), DueRecurringText.envelope(t, names: names), DueRecurringText.wallet(t, names: names), Self.part(payer.part)]
                .joined(separator: " \u{00B7} ")
        } ?? "")
        .accessibilityElement(children: .combine)
    }

    /// «fisso 790,00», «30%», «il resto».
    static func part(_ part: PayerPart) -> String {
        switch part {
        case .share(let bp): OwnersText.percent(bp)
        case .fixed(let amount): String(localized: "fixed \(LedgerMoney.bare(amount))")
        case .rest: String(localized: "the rest")
        }
    }

    /// Collega…: the expense templates no other loan links.
    private var linkMenu: some View {
        let candidates = store.linkableRecurring(for: loan).filter { candidate in
            !loan.payers.contains { $0.recurringId == candidate.id }
        }
        let names = store.names
        return Menu {
            // Linking rewrites the template: said before the click.
            Section(String(localized: "Its amount and end follow the schedule from now on, what was typed in it included.")) {
                ForEach(candidates, id: \.id) { template in
                    Button {
                        $working.run { await store.linkLoan(loan, to: template.id) }
                    } label: {
                        Text(RecurringTitle.of(template))
                        Text(verbatim: linkDetail(template, names: names))
                    }
                }
            }
        } label: {
            Text(String(localized: "Link\u{2026}"))
        }
        .menuStyle(.button)
        .buttonStyle(.chrome(small: true))
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(candidates.isEmpty)
        .help(candidates.isEmpty ? String(localized: "No expense template to link") : String(localized: "Makes an expense already in Ricorrenze record the installments"))
    }

    /// `780,00 → 771,88 · Casa · fino al 1 feb 2049`: what linking does to
    /// the template's amount and end (`LoanLink.alignment`), its flow
    /// between them.
    private func linkDetail(_ template: RecurringView, names: NameBook) -> String {
        let envelope = DueRecurringText.envelope(template, names: names)
        guard let schedule else { return "\(RecurringAmount.text(template)) \u{00B7} \(envelope)" }
        let patch = LoanLink.alignment(of: template, to: schedule, today: today)
        let amount = patch.amount.map { "\(RecurringAmount.text(template)) \u{2192} \(LedgerMoney.bare($0))" }
            ?? RecurringAmount.text(template)
        let end = (patch.schedule?.endDate ?? template.schedule.endDate)
            .map { String(localized: "until \(RecurringDayText.full($0))") }
        return ([amount, envelope] + (end.map { [$0] } ?? [])).joined(separator: " \u{00B7} ")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Face.ui(11.5))
            .foregroundStyle(Ink.text3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
