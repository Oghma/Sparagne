import SwiftUI
import SparagneCore

/// Column geometry of «Prestiti e mutui», as the canvas has it: Nome takes
/// what is left. Beside the inspector the narrowest window leaves Nome
/// about 160 points.
private enum LoanColumn {
    static var nameMinimum: CGFloat { Metrics.scaled(150) }
    static var installment: CGFloat { Metrics.scaled(104) }
    static var rate: CGFloat { Metrics.scaled(64) }
    static var progress: CGFloat { Metrics.scaled(124) }
    static var home: CGFloat { Metrics.scaled(96) }
    static var ownersMinimum: CGFloat { Metrics.scaled(130) }
    static var residual: CGFloat { Metrics.scaled(120) }
    static var end: CGFloat { Metrics.scaled(84) }
    static let warning: CGFloat = 28
    static var rowHeight: CGFloat { Metrics.scaled(32) }
    static var meter: CGFloat { Metrics.scaled(110) }
}

/// «Prestiti e mutui»: every loan as a row, the running ones first and the
/// archived ones under them, and «Nuovo prestito…» last, with the home it is
/// on and who owns it. A click shows the loan in the inspector. Under
/// PERSONA the rows are the person's loans and the installment and the debt
/// their part.
struct LoanTable: View {
    let store: AppStore
    @Environment(WindowCommands.self) private var commands
    let rows: [LoanRow]
    let shown: WealthShown
    let today: NaiveDate
    /// What the inspector shows, as the tab resolved it.
    let selection: Uuid?
    let select: (Uuid) -> Void

    @State private var hovered: Uuid?

    var body: some View {
        SetupCard(
            title: String(localized: "Loans and mortgages"),
            hint: shown.isPerson
                ? String(localized: "the loans they owe a share of \u{00B7} figures as of today, \(RecurringDayText.full(today))")
                : String(localized: "figures as of today, \(RecurringDayText.full(today)) \u{00B7} the tab ignores the month")
        ) {
            SetupTableBody {
                header
                ForEach(rows) { row in
                    loanRow(row)
                }
                // A viewer reads the loans; nothing to add.
                if store.canWrite { newRow }
            }
        }
    }

    private var header: some View {
        SetupHeaderRow(accessibilityHeader: true) {
            Text(String(localized: "Name")).tableCell(minWidth: LoanColumn.nameMinimum)
            Text(String(localized: "Installment")).tableCell(width: LoanColumn.installment, alignment: .trailing)
                .explained(String(localized: "The next installment, its fee included"))
            Text(String(localized: "loan.column.rate", defaultValue: "Rate"))
                .tableCell(width: LoanColumn.rate, alignment: .trailing)
                .explained(WealthHint.nominalRate)
            Text(String(localized: "Progress")).tableCell(width: LoanColumn.progress)
                .explained(String(localized: "Installments fallen due out of all of them: it goes by the date, not by what the Ledger recorded"))
            Text(String(localized: "Remaining debt")).tableCell(width: LoanColumn.residual, alignment: .trailing)
                .explained(WealthHint.remainingDebt)
            Text(String(localized: "loan.column.home", defaultValue: "Home")).tableCell(width: LoanColumn.home)
                .explained(String(localized: "The home the loan is a mortgage on, if any"))
            Text(String(localized: "Owned by")).tableCell(minWidth: LoanColumn.ownersMinimum)
                .explained(String(localized: "Whose the debt is, in shares: not who pays the installments, which the panel on the right shows"))
            Text(String(localized: "End")).tableCell(width: LoanColumn.end)
                .explained(String(localized: "The month of the last installment, the events counted"))
            Text(verbatim: "").tableCell(width: LoanColumn.warning)
            Text(verbatim: "").tableCell(width: SetupColumn.action)
        }
    }

    // MARK: - A loan

    private func loanRow(_ row: LoanRow) -> some View {
        let isSelected = selection == row.id
        // Archived reads as background, as in the Setup tables.
        let ink = row.archived ? Ink.text3 : Ink.text
        let side = row.archived ? Ink.text3 : Ink.text2
        return SetupRow(
            highlighted: isSelected || hovered == row.id,
            editing: isSelected,
            height: LoanColumn.rowHeight,
            barInset: 4
        ) {
            nameCell(row, ink: ink).tableCell(minWidth: LoanColumn.nameMinimum, hitTestable: true)
            HStack(spacing: 5) {
                Text(installment(row).map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                    .foregroundStyle(ink)
                if let share = part(row)?.shareBp { SetupTag(text: OwnersText.percent(share)).help(ControlHint.personShare) }
            }
            .tableCell(width: LoanColumn.installment, alignment: .trailing, hitTestable: true)
            Text(WealthText.rate(row.rate))
                .foregroundStyle(side)
                .tableCell(width: LoanColumn.rate, alignment: .trailing, hitTestable: true)
            progressCell(row).tableCell(width: LoanColumn.progress, hitTestable: true)
            Text(residual(row).map(LedgerMoney.bare) ?? TransactionRow.placeholder)
                .foregroundStyle(residual(row) == 0 ? Ink.text3 : ink)
                .tableCell(width: LoanColumn.residual, alignment: .trailing, hitTestable: true)
            Text(homeName(row) ?? TransactionRow.placeholder)
                .foregroundStyle(side)
                .lineLimit(1)
                .tableCell(width: LoanColumn.home, hitTestable: true)
            ownersCell(row, side: side).tableCell(minWidth: LoanColumn.ownersMinimum, hitTestable: true)
            Text(row.end.map { WealthText.monthYear($0) } ?? TransactionRow.placeholder)
                .foregroundStyle(side)
                .tableCell(width: LoanColumn.end, hitTestable: true)
            warningCell(row).tableCell(width: LoanColumn.warning, alignment: .center)
            SetupArchiveCell(name: row.name, archived: row.archived, shown: hovered == row.id && store.canWrite) {
                Task { await setArchived(row) }
            }
        }
        .font(Face.row)
        .onTapGesture { select(row.id) }
        .hoverId($hovered, row.id)
        .contextMenu { menu(row) }
        // One stop per loan, its figures in one sentence; the icons'
        // actions come as the row's own.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.name)
        .accessibilityValue(spoken(row))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(row.id) }
        .archivableRowActions(
            archived: row.archived,
            canWrite: store.canWrite,
            edit: { commands.send(.loanSheet(.edit(row.id))) },
            toggleArchived: { Task { await setArchived(row) } }
        )
    }

    // MARK: - Homes, owners and parts

    private func loan(_ row: LoanRow) -> LoanView? {
        store.loans.first { $0.id == row.id }
    }

    /// The person's part of the loan, under PERSONA.
    private func part(_ row: LoanRow) -> PersonLoanPart? {
        shown.isPerson ? shown.loanParts[row.id] : nil
    }

    private func installment(_ row: LoanRow) -> Int64? {
        if let part = part(row) { return part.nextPaymentPart }
        return row.installment
    }

    private func residual(_ row: LoanRow) -> Int64? {
        part(row)?.residualPart ?? row.residual
    }

    /// The home the loan is on, by name.
    private func homeName(_ row: LoanRow) -> String? {
        guard let id = loan(row)?.assetId else { return nil }
        return store.assets.first { $0.id == id }?.name
    }

    /// «come la casa» for a loan on a home, else its owners, «da confermare»
    /// while nobody set them.
    @ViewBuilder
    private func ownersCell(_ row: LoanRow, side: Color) -> some View {
        if let loan = loan(row) {
            if homeName(row) != nil {
                Text(String(localized: "as the home")).foregroundStyle(side).lineLimit(1)
            } else {
                HStack(spacing: 5) {
                    Text(OwnersText.list(loan.owners)).foregroundStyle(side).lineLimit(1)
                    if !loan.ownersSet, !loan.archived { SetupTag(text: String(localized: "to confirm")).help(WealthHint.ownersToConfirm) }
                }
                .help(OwnersText.list(loan.owners))
            }
        } else {
            Text(TransactionRow.placeholder).foregroundStyle(Ink.text3)
        }
    }

    /// The name, then «variabile», «estinto» and «archiviato».
    private func nameCell(_ row: LoanRow, ink: Color) -> some View {
        HStack(spacing: 6) {
            Text(row.name).foregroundStyle(ink).lineLimit(1)
            if row.variable { SetupTag(text: Self.variableTag).help(WealthHint.variable) }
            if row.paidOff { SetupTag(text: Self.paidOffTag).help(WealthHint.paidOff) }
            if row.archived { SetupTag(text: Self.archivedTag).help(WealthHint.archived) }
        }
    }

    private func tags(_ row: LoanRow) -> [String] {
        var tags: [String] = []
        if row.variable { tags.append(Self.variableTag) }
        if row.paidOff { tags.append(Self.paidOffTag) }
        if row.archived { tags.append(Self.archivedTag) }
        return tags
    }

    private static var variableTag: String { String(localized: "variable") }
    private static var paidOffTag: String { String(localized: "paid off") }
    private static var archivedTag: String { String(localized: "loan.archived", defaultValue: "archived") }

    /// `33/300` over its meter.
    @ViewBuilder
    private func progressCell(_ row: LoanRow) -> some View {
        if let paid = row.paid, let total = row.total {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(paid)/\(total)")
                    .font(Face.ui(11.5))
                    .foregroundStyle(row.archived ? Ink.text3 : Ink.text2)
                MeterBar(
                    fraction: row.progress ?? 0,
                    tint: row.archived ? Ink.text3.opacity(0.5) : Ink.chartIncome,
                    track: Ink.track,
                    height: 3,
                    rounded: true
                )
                .frame(width: LoanColumn.meter)
            }
        } else {
            Text(TransactionRow.placeholder).foregroundStyle(Ink.text3)
        }
    }

    /// The triangle, its sentences on hover, when the schedule or the ledger
    /// has something to say. A text, not nothing, otherwise: a frame around
    /// nothing takes no room.
    @ViewBuilder
    private func warningCell(_ row: LoanRow) -> some View {
        if row.warnings.isEmpty {
            Text(verbatim: "")
        } else {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Ink.warning)
                .help(row.warnings.map(WealthText.warning).joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private func menu(_ row: LoanRow) -> some View {
        if store.canWrite, !row.archived {
            Button(String(localized: "Edit\u{2026}")) { commands.send(.loanSheet(.edit(row.id))) }
            Button(String(localized: "Add event\u{2026}")) { commands.send(.loanSheet(.addEvent(row.id))) }
        }
        Button(String(localized: "Amortization schedule\u{2026}")) { commands.send(.loanSheet(.schedule(row.id))) }
        if store.canWrite {
            Divider()
            if row.archived {
                Button(String(localized: "Restore")) { Task { await setArchived(row) } }
            } else {
                Button(String(localized: "Archive"), role: .destructive) { Task { await setArchived(row) } }
            }
        }
    }

    private func setArchived(_ row: LoanRow) async {
        guard let loan = store.loans.first(where: { $0.id == row.id }) else { return }
        await store.setLoanArchived(loan, !loan.archived)
    }

    /// "variabile, Rata 771,88, TAN 2,85%, 33 di 300, Debito residuo
    /// 152.490,96, Fine feb 2049", then the warnings.
    private func spoken(_ row: LoanRow) -> String {
        var parts = tags(row)
        if let installment = installment(row) {
            parts.append(AccessibilityText.figure(String(localized: "Installment"), amount: LedgerMoney.amount(installment)))
        }
        parts.append(AccessibilityText.figure(String(localized: "loan.column.rate", defaultValue: "Rate"), amount: WealthText.rate(row.rate)))
        if let paid = row.paid, let total = row.total {
            parts.append(AccessibilityText.figure(
                String(localized: "Progress"),
                amount: String(localized: "\(Int(paid)) of \(Int(total))")
            ))
        }
        if let residual = residual(row) {
            parts.append(AccessibilityText.figure(String(localized: "Remaining debt"), amount: LedgerMoney.amount(residual)))
        }
        if let end = row.end {
            parts.append(AccessibilityText.figure(String(localized: "End"), amount: WealthText.monthYear(end)))
        }
        return (parts + row.warnings.map(WealthText.warning)).joined(separator: ", ")
    }

    // MARK: - The last row

    /// «Nuovo prestito…»: the sheet, as the top bar's button opens it.
    private var newRow: some View {
        SetupNewRow(title: String(localized: "New loan\u{2026}")) {
            commands.send(.newLoan)
        }
    }
}
