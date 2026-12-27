import SwiftUI
import SparagneCore

/// A stored row, drawn as text: every cell of it, including the rest of the
/// row whose cell is being typed into, which alone is a field. A click on a
/// cell selects it, two type into it (`LedgerGrid.click`); the keys that
/// move the cursor and start typing are the grid's.
struct LedgerRowView: View, SheetLine {
    let ordinal: Int
    let row: TransactionRow
    @Bindable var store: AppStore
    /// Draws the WALLET column when the View menu is showing it.
    var showsWallet = false
    /// The cursor, while it is on this row.
    let cursor: LineCursor?
    /// What the cell being typed into needs; only that cell reads it.
    let edited: EditedCell
    /// The grid's one completion list, for the CATEGORY cell.
    let completion: CategoryCompletionModel
    /// The grid's one envelope list, for the ENVELOPE cell.
    let envelopes: EnvelopeChoiceModel
    /// A click on a cell of the row.
    let onClick: (RowField) -> Void
    /// Deletes the row from its trash icon. Non-nil only while the icon
    /// shows: the row is under the pointer and may be deleted alone
    /// (`LedgerGrid.trashAction`).
    var onDelete: (() -> Void)?
    /// The editor has the row's "Da → A" popover open (`LedgerEditor.endsRowId`).
    var showsEnds = false

    var rowId: Uuid? { row.id }

    private var columns: LedgerColumnWidths { store.ledgerColumns }

    var body: some View {
        HStack(spacing: 0) {
            GridCell(width: GridColumn.ordinal, alignment: .trailing) {
                Text(ordinal, format: .number.grouping(.never))
                    .font(Face.small)
                    .foregroundStyle(Ink.text3)
            }
            // # holds no field of its own, but a click anywhere on a line
            // should land on it; DESCRIZIONE is the widest cell and the one
            // most often retyped, so it takes the cursor.
            .onTapGesture { onClick(.note) }
            dateCell
            if showsWallet { walletCell }
            envelopeCell
            categoryCell
            noteCell
            amountCell
            personCell
            RowActionTrack {
                if let onDelete { RowDeleteButton(action: onDelete) }
            }
        }
        .frame(height: Metrics.rowHeight)
        .contentShape(Rectangle())
    }

    /// `field`'s cell: `editor` while it is typed into, which a cell that is
    /// not `editable` never is; `shown` otherwise.
    @ViewBuilder
    private func cell<Editor: View, Shown: View>(
        _ field: RowField,
        width: CGFloat?,
        alignment: Alignment = .leading,
        editable: Bool = true,
        @ViewBuilder editor: () -> Editor,
        @ViewBuilder shown: () -> Shown
    ) -> some View {
        if editable, isEdited(field) {
            GridCell(width: width, alignment: alignment, content: editor)
        } else {
            sheetCell(field, width: width, alignment: alignment, hint: hint(field), content: shown)
        }
    }

    /// What the selected cell takes, on hover; the other cells stay quiet,
    /// and so does the PERSONA of a row recorded for someone else, whose
    /// tooltip says by whom.
    private func hint(_ field: RowField) -> String? {
        guard isSelected(field), store.canWrite, !row.voided, !(field == .person && row.isOnBehalf) else { return nil }
        return LedgerHint.cell(field, of: row.kind)
    }

    private var dateCell: some View {
        cell(.date, width: columns[.date]) {
            CellField(field: .date, key: key(.date), edited: edited, kind: row.kind)
        } shown: {
            DayLabel(date: row.occurredAt, tint: ink(Ink.text), struck: row.voided)
        }
    }

    /// A transfer's envelopes are its two ends, as its wallets are
    /// (`walletCell`), so the cell is never a field. Between envelopes it is
    /// the cell of the route (`route`).
    private var envelopeCell: some View {
        cell(.flow, width: columns[.flow], editable: !row.isTransfer) {
            EnvelopeSelectCell(placeholder: row.envelopeDisplay, store: store, choices: envelopes, key: key(.flow), edited: edited)
        } shown: {
            route(.flow) { text(row.envelopeColumn, Ink.text2) }
        }
        .transferEndsPopover(for: row, store: store, editor: edited.editor, isPresented: endsAnchor == .flow && showsEnds)
    }

    /// The core takes no category on a transfer, as it takes no person:
    /// the cell can be selected, never typed into.
    private var categoryCell: some View {
        cell(.category, width: columns[.category], editable: !row.isTransfer) {
            CategoryCell(placeholder: "", store: store, completion: completion, key: key(.category), edited: edited)
        } shown: {
            text(row.category, categoryTint)
        }
    }

    private var noteCell: some View {
        cell(.note, width: nil) {
            CellField(field: .note, key: key(.note), edited: edited, kind: row.kind)
        } shown: {
            HStack(spacing: 6) {
                if row.note.isEmpty {
                    text(TransactionRow.placeholder, Ink.text3)
                } else {
                    text(row.note, Ink.text)
                }
                if row.kind == .refund {
                    RowTag(text: String(localized: "refund"), tint: Ink.positive)
                        .help(ControlHint.refund)
                }
                if let route = row.transferRoute {
                    RowTag(text: route, tint: ink(Ink.text2))
                        .help(String(localized: "Money moved from the first to the second: neither an expense nor an income"))
                }
            }
        }
        .transferEndsPopover(for: row, store: store, editor: edited.editor, isPresented: endsAnchor == .note && showsEnds)
    }

    /// A transfer's wallets are its two ends, not a field: `UpdateTransaction`
    /// moves them with `from_id` and `to_id` together, so the cell is never
    /// typed into. Between wallets it is the cell of the route (`route`).
    private var walletCell: some View {
        cell(.wallet, width: columns[.wallet], editable: !row.isTransfer) {
            CellField(field: .wallet, key: key(.wallet), edited: edited, kind: row.kind)
        } shown: {
            route(.wallet) { text(row.walletDisplay, Ink.text2) }
        }
        .transferEndsPopover(for: row, store: store, editor: edited.editor, isPresented: endsAnchor == .wallet && showsEnds)
    }

    /// The cell that writes a transfer's route, ENVELOPE between envelopes
    /// and WALLET between wallets: ↩ or a double click on it opens the
    /// "Da → A" popover rather than a field (`LedgerEditor.edit`). `nil` for
    /// an entry.
    private var routeField: RowField? { LedgerCursor.routeField(of: row.kind) }

    /// Where the popover hangs: from the route's cell, or while WALLET is
    /// hidden from DESCRIZIONE, whose tag writes the route too.
    private var endsAnchor: RowField? {
        routeField == .wallet && !showsWallet ? .note : routeField
    }

    /// The route's cell with the cursor on it: the mark of a select after
    /// it, as an ENVELOPE cell has while typed into, since ↩ opens a choice
    /// here too. Only where the ends can be changed.
    @ViewBuilder
    private func route<Content: View>(_ field: RowField, @ViewBuilder _ content: () -> Content) -> some View {
        if field == routeField, isSelected(field), store.canWrite, !row.voided {
            HStack(spacing: 4) {
                content()
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Ink.text3)
                    .accessibilityHidden(true)
            }
        } else {
            content()
        }
    }

    /// Who typed a row recorded for someone else is on hover only: the
    /// column stays one short name wide. A transfer is always its author's,
    /// so its cell is never typed into.
    private var personCell: some View {
        cell(.person, width: columns[.person], editable: row.isPersonEditable) {
            CellField(
                field: .person,
                key: key(.person),
                edited: edited,
                hint: row.isOnBehalf ? LedgerAccessibility.recordedBy(row.recordedBy) : "",
                kind: row.kind
            )
        } shown: {
            text(row.person, Ink.text2)
        }
        .help(ifAny: row.isOnBehalf ? Self.recordedByHelp(row.recordedBy) : nil)
    }

    private var amountCell: some View {
        cell(.amount, width: columns[.amount], alignment: .trailing) {
            CellField(field: .amount, key: key(.amount), edited: edited, alignment: .trailing, kind: row.kind)
        } shown: {
            text(Self.amountText(row), amountTint)
        }
    }

    private func text(_ value: String, _ tint: Color) -> some View {
        Text(value)
            .font(Face.row)
            .foregroundStyle(ink(tint))
            .strikethrough(row.voided)
    }

    /// A voided row is all `text3`: still legible, plainly not counted.
    private func ink(_ tint: Color) -> Color { row.voided ? Ink.text3 : tint }

    /// "Senza categoria" is the absence of a choice, so it is drawn faint.
    private var categoryTint: Color {
        row.category == String(localized: "Uncategorized") ? Ink.text3 : Ink.text
    }

    /// The figure without the symbol, as the canvas writes the column. A
    /// refund carries a minus: it takes money off the month's expenses.
    static func amountText(_ row: TransactionRow) -> String {
        let bare = LedgerMoney.bare(row.absoluteAmount)
        return row.kind == .refund ? "\u{2212}\(bare)" : bare
    }

    /// Money coming in is green: income, and a refund in the USCITE list.
    /// Everything else is the ledger's default ink: in a month filtered to
    /// USCITE every row is an expense, so painting them all red would say
    /// nothing.
    private var amountTint: Color {
        switch row.kind {
        case .income, .refund: Ink.positive
        case .expense: Ink.text
        case .transferWallet, .transferFlow: Ink.text3
        }
    }

    /// "Registrata da Matteo", the tooltip of a row recorded for someone else.
    static func recordedByHelp(_ name: String) -> String {
        String(localized: "Recorded by \(name)")
    }
}
