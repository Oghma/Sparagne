import SwiftUI
import SparagneCore

/// A recurring period that fell due this month, at its date among the rows:
/// hatched, in `text2`, with "Salta" and "Registra"
/// in the DESCRIZIONE cell. Nothing is written until one of the two is
/// pressed; a template never writes a transaction by itself.
///
/// Not a row: it has no number, cannot be opened, picked or summed, and the
/// status line's figures leave it out (`SheetStats`).
struct PendingRowView: View {
    let period: DuePeriod
    let store: AppStore
    var showsWallet = false

    /// A command in flight. The buttons wait for it: a double click would
    /// execute the same period twice, and the core would refuse the second.
    @State private var working = false

    private var template: RecurringView { period.template }

    private var columns: LedgerColumnWidths { store.ledgerColumns }

    var body: some View {
        HStack(spacing: 0) {
            GridCell(width: GridColumn.ordinal, alignment: .trailing) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Ink.text3)
            }
            .help(ControlHint.periodToConfirm)
            GridCell(width: columns[.date]) {
                DayLabel(date: CoreDate.localDay(period.date) ?? store.month.start(), tint: Ink.text2)
            }
            if showsWallet {
                GridCell(width: columns[.wallet]) { Text(walletText) }
            }
            GridCell(width: columns[.flow]) { Text(isTransfer ? TransactionRow.placeholder : store.envelopeName(template.flowId)) }
            GridCell(width: columns[.category]) { Text(isTransfer ? TransactionRow.placeholder : category) }
            GridCell {
                HStack(spacing: 6) {
                    // The note and its tag while both fit, the note alone
                    // when they do not: the hatching and the two buttons
                    // already say the period is waiting. Offered the room
                    // before the spacer, or it would get only half of it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            note
                            RowTag(text: String(localized: "to confirm"), tint: Ink.accent)
                                .help(ControlHint.periodToConfirm)
                        }
                        note
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 6)
                    if !store.isReadOnly {
                        Button(String(localized: "Skip")) { $working.run { await store.perform(.skipRecurring(recurringId: template.id, periodDate: period.date)) } }
                            .buttonStyle(RowButtonStyle(tone: .ghost))
                            .help(ControlHint.skipPeriod)
                        // Off while the owner is someone who left the vault:
                        // the server would refuse the row. The row's style
                        // does not dim by itself, as the chrome's does.
                        Button(String(localized: "Record")) { $working.run { await store.executeRecurring(template.id, periodDate: period.date) } }
                            .buttonStyle(RowButtonStyle(tone: .accent))
                            .disabled(ownerLeft)
                            .opacity(ownerLeft ? 0.4 : 1)
                            .help(ownerLeft ? AppStore.ownerLeftExplanation : ControlHint.recordPeriod)
                    }
                }
                .disabled(working)
            }
            // What Registra records: a loan's installment for that date, or
            // the template's amount.
            GridCell(width: columns[.amount], alignment: .trailing) {
                Text(RecurringAmount.text(template, amount: store.amount(of: period)))
                    .foregroundStyle(template.kind == .refund ? Ink.positive : Ink.text2)
            }
            // The template's owner: the row is theirs, whoever records it.
            GridCell(width: columns[.person]) {
                Text(template.owner)
                    .foregroundStyle(ownerLeft ? Ink.negative : Ink.text3)
                    .help(ifAny: ownerLeft ? AppStore.noLongerAMember : nil)
            }
            RowActionTrack()
        }
        .font(Face.row)
        .foregroundStyle(Ink.text2)
        .frame(height: Metrics.rowHeight)
        .background(HatchedFill())
        // One sentence and two actions for VoiceOver, as a stored row reads
        // as one sentence with its menu's actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerAccessibility.label(for: period, amount: store.amount(of: period)))
        .accessibilityActions {
            if !store.isReadOnly, !working {
                if !ownerLeft {
                    Button(String(localized: "Record")) { $working.run { await store.executeRecurring(template.id, periodDate: period.date) } }
                }
                Button(String(localized: "Skip")) { $working.run { await store.perform(.skipRecurring(recurringId: template.id, periodDate: period.date)) } }
            }
        }
    }

    private var isTransfer: Bool { template.kind == .transferWallet }

    /// The wallet cell: a transfer's route, "Conto → Contanti", so the
    /// two wallets it moves between are both on the line.
    private var walletText: String {
        isTransfer
            ? DueRecurringText.transferRoute(template, names: store.names)
            : store.walletName(template.walletId)
    }

    /// The note, and for a transfer with no wallet column the route after
    /// it, since nothing else on the line says where the money goes.
    @ViewBuilder
    private var note: some View {
        let note = template.note ?? ""
        let route = isTransfer && !showsWallet ? DueRecurringText.transferRoute(template, names: store.names) : ""
        if !note.isEmpty || !route.isEmpty {
            Text([note, route].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
        }
    }

    /// The template's owner left the vault: the period can be skipped, not
    /// recorded (`AppStore.ownerHasLeft`).
    private var ownerLeft: Bool { store.ownerHasLeft(template) }

    /// Free text on the template, resolved when it is registered; none is
    /// Uncategorized, as a blank cell is.
    private var category: String {
        guard let category = template.category, !category.isEmpty else { return String(localized: "Uncategorized") }
        return category
    }
}
