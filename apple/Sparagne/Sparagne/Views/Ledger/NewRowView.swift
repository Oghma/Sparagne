import SwiftUI
import SparagneCore

/// Always the last line of the grid, filled cell by cell as any other line
/// and registered as the cursor leaves it with an amount in it
/// (`LedgerEditor.newLine`). An accent `+` in the # column says what it is
/// for.
///
/// Its cells are drawn as text like a stored row's, what was typed into them
/// or, while empty, what saving them would write: the sticky envelope and
/// wallet, the author, the category the history suggests for the note (in
/// `text2`, brighter than a plain placeholder, since it is what will be
/// written) and a zero.
struct NewRowView: View, SheetLine {
    @Bindable var store: AppStore
    /// The cursor, while it is on this line.
    let cursor: LineCursor?
    let edited: EditedCell
    /// The grid's one completion list, for the CATEGORY cell.
    let completion: CategoryCompletionModel
    /// The grid's one envelope list, for the ENVELOPE cell.
    let envelopes: EnvelopeChoiceModel
    /// With the column hidden the new row still lands on the sticky default
    /// wallet; showing it lets the wallet be picked per row.
    var showsWallet = false
    /// A click on a cell of the line.
    let onClick: (RowField) -> Void

    var rowId: Uuid? { nil }

    private var columns: LedgerColumnWidths { store.ledgerColumns }

    private var line: RowDraft { edited.editor.newLine }

    var body: some View {
        HStack(spacing: 0) {
            GridCell(width: GridColumn.ordinal, alignment: .trailing) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Ink.accent)
                    .accessibilityHidden(true)
            }
            .help(String(localized: "The next row: fill it in and press \u{21A9}, or move off it, to record it; without an amount nothing is recorded"))
            .onTapGesture { onClick(.note) }
            if isEdited(.date) {
                GridCell(width: columns[.date]) { CellField(field: .date, key: key(.date), edited: edited) }
            } else {
                cell(.date, width: columns[.date], spoken: LedgerDate.day(line.day)) {
                    DayLabel(date: line.day)
                }
            }
            if showsWallet {
                field(
                    .wallet,
                    line.wallet,
                    placeholder: store.defaultWalletName ?? String(localized: "Wallet"),
                    width: columns[.wallet]
                )
            }
            if isEdited(.flow) {
                GridCell(width: columns[.flow]) {
                    EnvelopeSelectCell(
                        placeholder: String(localized: "Flow"),
                        store: store,
                        choices: envelopes,
                        key: key(.flow),
                        edited: edited
                    )
                }
            } else {
                value(.flow, line.flowId.map { store.envelopeName($0) } ?? "", placeholder: envelopePlaceholder, width: columns[.flow])
            }
            if isEdited(.category) {
                GridCell(width: columns[.category]) {
                    CategoryCell(
                        placeholder: line.suggestedCategory ?? String(localized: "Category"),
                        placeholderTint: line.suggestedCategory == nil ? Ink.text3 : Ink.text2,
                        store: store,
                        completion: completion,
                        key: key(.category),
                        edited: edited
                    )
                }
            } else {
                value(
                    .category,
                    line.category,
                    placeholder: line.suggestedCategory ?? String(localized: "Category"),
                    placeholderTint: line.suggestedCategory == nil ? Ink.text3 : Ink.text2,
                    width: columns[.category]
                )
            }
            field(.note, line.note, placeholder: String(localized: "Description"), width: nil)
            // A duplicated refund is saved as one, and says so in the green
            // the saved row will have.
            field(
                .amount,
                line.amount,
                placeholder: LedgerMoney.bare(0),
                width: columns[.amount],
                alignment: .trailing,
                tint: line.kind == .refund ? Ink.positive : Ink.text
            )
            // The author until another name is typed; emptied, it still
            // means the author, and says so.
            field(.person, line.person, placeholder: store.currentAuthor, width: columns[.person])
            RowActionTrack()
        }
        .frame(height: Metrics.rowHeight)
        // One group VoiceOver can name, with the cells inside it.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "New row"))
    }

    /// No envelope picked yet: the line lands on the sticky one, which it
    /// names while the vault has one.
    private var envelopePlaceholder: String {
        store.defaultFlowId.map { store.envelopeName($0) } ?? String(localized: "Flow")
    }

    /// A plain text cell: the field while it is typed into, its text or its
    /// placeholder otherwise.
    @ViewBuilder
    private func field(
        _ field: RowField,
        _ text: String,
        placeholder: String,
        width: CGFloat?,
        alignment: Alignment = .leading,
        tint: Color = Ink.text
    ) -> some View {
        if isEdited(field) {
            GridCell(width: width, alignment: alignment) {
                CellField(
                    field: field,
                    key: key(field),
                    edited: edited,
                    prompt: placeholder,
                    alignment: alignment == .trailing ? .trailing : .leading,
                    tint: tint
                )
            }
        } else {
            value(field, text, placeholder: placeholder, width: width, alignment: alignment, tint: tint)
        }
    }

    private func value(
        _ field: RowField,
        _ text: String,
        placeholder: String,
        placeholderTint: Color = Ink.text3,
        width: CGFloat?,
        alignment: Alignment = .leading,
        tint: Color = Ink.text
    ) -> some View {
        let empty = text.isEmpty
        return cell(field, width: width, alignment: alignment, spoken: empty ? placeholder : text) {
            Text(empty ? placeholder : text)
                .font(Face.row)
                .foregroundStyle(empty ? placeholderTint : tint)
        }
    }

    /// A cell not being typed into. VoiceOver reads it by its column with
    /// what it says, and pressing it types into it, as a double click does.
    private func cell<Content: View>(
        _ field: RowField,
        width: CGFloat?,
        alignment: Alignment = .leading,
        spoken: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        sheetCell(field, width: width, alignment: alignment, hint: LedgerHint.cell(field), content: content)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(field.label)
            .accessibilityValue(spoken)
            .accessibilityHint(LedgerHint.cell(field))
            .accessibilityAction { edited.editor.edit(key(field)) }
    }
}
