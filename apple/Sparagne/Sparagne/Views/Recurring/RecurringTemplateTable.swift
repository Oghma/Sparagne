import SwiftUI
import SparagneCore

/// What the Ricorrenze tab's inspector shows: a saved template, or a new one
/// being written.
enum RecurringSelection: Hashable {
    case template(Uuid)
    case new
}

/// Column widths of the "Ricorrenze" card: beside the inspector the narrowest window leaves about 800 points, these 794.
private enum TemplateColumn {
    /// Wide enough for "Enabled", which is longer than the canvas's
    /// "Attiva".
    static var enabled: CGFloat { Metrics.scaled(60) }
    /// A short title whole; a long one gives way to the cadence, which says
    /// more than its last letters.
    static var descriptionMinimum: CGFloat { Metrics.scaled(100) }
    static var amount: CGFloat { Metrics.scaled(88) }
    /// "Every month on day 12", the commonest cadence, whole from 146 and
    /// so whole at the narrowest window, with room for a wider day and for
    /// "Ogni mese il giorno 12". A yearly one or an interval still ends in
    /// "…" there, until the window widens.
    static var cadenceMinimum: CGFloat { Metrics.scaled(152) }
    /// "1 ott · dovuta".
    static var next: CGFloat { Metrics.scaled(96) }
    /// "Contanti".
    static var wallet: CGFloat { Metrics.scaled(72) }
    /// "Non allocato".
    static var envelope: CGFloat { Metrics.scaled(88) }
    /// A first name or a username, as the grid's PERSONA column, and the
    /// heading "Titolare".
    static var owner: CGFloat { Metrics.scaled(64) }
    static var categoryMinimum: CGFloat { Metrics.scaled(74) }
}

/// "Ricorrenze": every template as a row the inspector edits; the last row starts a new one.
struct RecurringTemplateTable: View {
    let store: AppStore
    let today: NaiveDate
    /// Prossima per template, from the tab (`AppStore.nextRecurring`): a row
    /// only reads it, since a hover draws every row again.
    let next: [Uuid: RecurringNext]
    /// What the inspector shows, as the tab resolved it.
    let selection: RecurringSelection?
    let select: (RecurringSelection) -> Void

    @State private var hovered: RecurringSelection?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor

    var body: some View {
        let names = store.names
        let idle = store.idlePayers()
        Panel(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // Not `hint:`: without its two-line limit the words sit where
                // they always have.
                CardHeading(title: String(localized: "Templates")) {
                    Text(String(localized: "click a row to edit it"))
                        .font(Face.ui(11.5, .medium))
                        .foregroundStyle(Ink.text3)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                header
                // The top bar's search narrows the templates only; the due card
                // and the agenda above are what is waiting, whatever is typed.
                ForEach(store.recurringTemplatesInTableOrder.filter { matchesFilter($0, names: names) }, id: \.id) { template in
                    row(template, names: names, idle: idle)
                }
                // A viewer reads the templates; nothing to add.
                if store.canWrite { newRow }
            }
        }
    }

    private func matchesFilter(_ template: RecurringView, names: NameBook) -> Bool {
        TableFilter.matches(store.tabFilter, [
            template.note ?? "",
            template.category ?? "",
            template.walletId.flatMap { names.wallet($0) } ?? "",
            template.flowId.flatMap { names.flow($0) } ?? "",
            template.owner,
        ])
    }

    private var header: some View {
        SetupHeaderRow(horizontalPadding: 4, accessibilityHeader: true) {
            Text(String(localized: "Enabled")).tableCell(width: TemplateColumn.enabled)
                .explained(ControlHint.recurringEnabled)
            Text(String(localized: "Description")).tableCell(minWidth: TemplateColumn.descriptionMinimum)
            Text(String(localized: "Amount")).tableCell(width: TemplateColumn.amount, alignment: .trailing)
                .explained(String(localized: "What each period records; a loan's installment follows the loan's plan"))
            Text(String(localized: "Cadence")).tableCell(minWidth: TemplateColumn.cadenceMinimum)
            Text(String(localized: "Next")).tableCell(width: TemplateColumn.next)
                .explained(String(localized: "The next date it falls due; in red, the oldest one still to record or skip"))
            Text(String(localized: "Wallet")).tableCell(width: TemplateColumn.wallet)
                .explained(String(localized: "Where the money comes from or goes to; a transfer shows both wallets"))
            Text(String(localized: "Flow")).tableCell(width: TemplateColumn.envelope)
            Text(RecurringInspector.ownerLabel).tableCell(width: TemplateColumn.owner)
                .explained(ControlHint.recurringOwner)
            Text(String(localized: "Category")).tableCell(minWidth: TemplateColumn.categoryMinimum)
        }
    }

    // MARK: - A template

    private func row(_ template: RecurringView, names: NameBook, idle: Set<Uuid>) -> some View {
        let key = RecurringSelection.template(template.id)
        let isSelected = selection == key
        // Archived reads as background; paused, one step back from running.
        let ink = template.archived ? Ink.text3 : template.enabled ? Ink.text : Ink.text2
        let side = template.archived ? Ink.text3 : Ink.text2
        let ownerLeft = store.ownerHasLeft(template)
        let lacksWallet = store.lacksWallet(template)
        let isTransfer = template.kind == .transferWallet
        let wallet = isTransfer ? DueRecurringText.transferRoute(template, names: names) : DueRecurringText.wallet(template, names: names)
        return HStack(spacing: 0) {
            FormSwitch(
                label: String(localized: "Enabled \(RecurringTitle.of(template))"),
                isOn: template.enabled && !template.archived,
                help: ControlHint.recurringEnabled
            ) { on in
                Task { await store.setRecurringEnabled(template.id, on) }
            }
            .disabled(!store.canWrite || template.archived)
            .tableCell(width: TemplateColumn.enabled)
            Group {
                if ownerLeft {
                    // The note beside the title where both fit; at the
                    // narrowest widths the owner's red name says it alone.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(RecurringTitle.of(template)).foregroundStyle(ink)
                            RowTag(text: AppStore.noLongerAMember, tint: Ink.negative)
                        }
                        Text(RecurringTitle.of(template)).foregroundStyle(ink)
                    }
                } else if template.kind == .refund {
                    // A refund reads as one at a glance, as a transfer does by
                    // its route: its plus alone could be an income.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(RecurringTitle.of(template)).foregroundStyle(ink)
                            RowTag(text: String(localized: "refund"), tint: Ink.positive)
                                .help(ControlHint.refund)
                        }
                        Text(RecurringTitle.of(template)).foregroundStyle(ink)
                    }
                } else {
                    Text(RecurringTitle.of(template)).foregroundStyle(ink)
                }
            }
            .tableCell(minWidth: TemplateColumn.descriptionMinimum)
            Text(RecurringAmount.text(template, idle: idle))
                .foregroundStyle(template.archived || idle.contains(template.id) ? Ink.text3 : template.kind == .expense ? ink : RecurringAmount.color(template))
                .help(ifAny: idle.contains(template.id) ? RecurringAmount.zeroForNowHelp : nil)
                .accessibilityLabel("\(RecurringAmount.text(template, idle: idle)), \(template.kind.lowercaseTitle)")
                .tableCell(width: TemplateColumn.amount, alignment: .trailing)
            Text(ScheduleFormatting.describe(template.schedule)).foregroundStyle(side)
                .tableCell(minWidth: TemplateColumn.cadenceMinimum)
            nextCell(template, ink: ink).tableCell(width: TemplateColumn.next)
            // No wallet in a vault of several: its periods cannot be recorded.
            // A "!" says it where the red would not.
            Text((lacksWallet && withoutColor ? "! " : "") + wallet)
                .foregroundStyle(lacksWallet ? Ink.negative : side)
                .help(ifAny: lacksWallet ? AppStore.walletNeededExplanation : nil)
                .accessibilityLabel(
                    ([String(localized: "Wallet"), wallet]
                        + (lacksWallet ? [AppStore.walletNeededExplanation] : []))
                        .joined(separator: ", ")
                )
                .tableCell(width: TemplateColumn.wallet)
            Text(isTransfer ? TransactionRow.placeholder : DueRecurringText.envelope(template, names: names)).foregroundStyle(side)
                .tableCell(width: TemplateColumn.envelope)
            // An owner who left the vault: its periods wait for another.
            Text(template.owner)
                .foregroundStyle(ownerLeft && !template.archived ? Ink.negative : side)
                .help(ifAny: ownerLeft ? AppStore.noLongerAMember : nil)
                .accessibilityLabel(
                    ([RecurringInspector.ownerLabel, template.owner] + (ownerLeft ? [AppStore.noLongerAMember] : []))
                        .joined(separator: ", ")
                )
                .tableCell(width: TemplateColumn.owner)
            Text(isTransfer ? TransactionRow.placeholder : template.category.flatMap { $0.isEmpty ? nil : $0 } ?? TransactionRow.placeholder)
                .foregroundStyle(side)
                .tableCell(minWidth: TemplateColumn.categoryMinimum)
        }
        .font(Face.row)
        .padding(.horizontal, 4)
        .frame(height: Metrics.scaled(26))
        .background(background(key, isSelected: isSelected))
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rowLine).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { select(key) }
        .hoverId($hovered, key)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityAction(named: String(localized: "Edit")) { select(key) }
        .contextMenu {
            if store.canWrite {
                if template.archived {
                    Button(String(localized: "Restore")) {
                        Task { await store.perform(.restoreRecurring(recurringId: template.id)) }
                    }
                } else {
                    Button(String(localized: "Archive"), role: .destructive) {
                        Task { await store.perform(.archiveRecurring(recurringId: template.id)) }
                    }
                }
            }
        }
    }

    /// Prossima: the oldest due period in red, or the next date; for an
    /// archived template, the way back. Empty for the moment between a new
    /// template reaching the list and the tab working its date out.
    @ViewBuilder
    private func nextCell(_ template: RecurringView, ink: Color) -> some View {
        switch next[template.id] {
        case nil:
            EmptyView()
        case .due(let day):
            Text(String(localized: "\(RecurringDayText.short(day, today: today)) \u{00B7} due"))
                .foregroundStyle(Ink.negative)
                .help(ControlHint.periodToConfirm)
        case .upcoming(let day):
            Text(RecurringDayText.short(day, today: today)).foregroundStyle(ink)
        case .finished:
            Text(String(localized: "ended")).foregroundStyle(Ink.text3)
                .help(String(localized: "Its end date has passed: nothing more falls due"))
        case .archived:
            if store.canWrite {
                Button(String(localized: "Restore")) {
                    Task { await store.perform(.restoreRecurring(recurringId: template.id)) }
                }
                .buttonStyle(.chrome(.ghost, small: true))
                .explained(ControlHint.recurringRestore)
                .padding(.leading, -8)
            } else {
                Text(String(localized: "archived")).foregroundStyle(Ink.text3)
            }
        }
    }

    // MARK: - The last row

    /// "Nuova ricorrenza…": the inspector in create mode. The cells show what
    /// a new template starts from, its owner among them. A cell with nothing
    /// to show holds an empty text rather than no view: a frame around an
    /// `EmptyView` drops out of the layout, and the cells after it would
    /// slide under the wrong headings.
    private var newRow: some View {
        let key = RecurringSelection.new
        return HStack(spacing: 0) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .accessibilityHidden(true)
                .tableCell(width: TemplateColumn.enabled, alignment: .center)
            Text(String(localized: "New recurring entry\u{2026}")).tableCell(minWidth: TemplateColumn.descriptionMinimum)
            Text(LedgerMoney.bare(0)).tableCell(width: TemplateColumn.amount, alignment: .trailing)
            Text(ScheduleFormatting.every(1, .month)).tableCell(minWidth: TemplateColumn.cadenceMinimum)
            Text(verbatim: "").tableCell(width: TemplateColumn.next)
            Text(verbatim: "").tableCell(width: TemplateColumn.wallet)
            Text(verbatim: "").tableCell(width: TemplateColumn.envelope)
            Text(store.currentAuthor).tableCell(width: TemplateColumn.owner)
            Text(verbatim: "").tableCell(minWidth: TemplateColumn.categoryMinimum)
        }
        .font(Face.row)
        .foregroundStyle(selection == key ? Ink.text2 : Ink.text3)
        .padding(.horizontal, 4)
        .frame(height: Metrics.scaled(26))
        .background(background(key, isSelected: selection == key))
        .newRowButton(String(localized: "New recurring entry\u{2026}")) { select(key) }
        .hoverId($hovered, key)
    }

    private func background(_ key: RecurringSelection, isSelected: Bool) -> Color {
        if isSelected { return Ink.accent.opacity(0.14) }
        return hovered == key ? Ink.raised : .clear
    }
}
