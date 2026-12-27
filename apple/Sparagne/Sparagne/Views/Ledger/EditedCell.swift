import SwiftUI
import SparagneCore

/// What the one cell being typed into needs from the grid: the editor its
/// text lives in (`LedgerEditor.text`, and `flowId` for ENVELOPE), the
/// grid's focus and the caret, and the grid's handler for the keys the cell
/// does not take for itself: ⇥ ⇧⇥ ↑ ↓ esc, and the keys typed while the
/// caret was still on its way into the field (`LedgerGrid.fieldKey`).
///
/// One value for the whole grid, handed to every line: only the line the
/// cursor is on reads it, in the one cell that is a field.
struct EditedCell {
    let editor: LedgerEditor
    let focus: FocusState<CellFocus?>.Binding
    let selection: Binding<TextSelection?>
    /// Typing started from a key pressed on the selected cell, rather than
    /// from ↩, F2 or a double click: the CATEGORY cell opens its list on
    /// what was typed.
    let typed: Bool
    let keys: (KeyPress) -> KeyPress.Result
    /// The field came into sight (`LedgerGrid.fieldAppeared`).
    let appeared: (CellFocus) -> Void

    var text: Binding<String> { Bindable(editor).text }
    var flowId: Binding<Uuid?> { Bindable(editor).flowId }
}

extension View {
    /// The keys every cell being typed into shares: ↩ saves it and keeps it
    /// selected, and what the cell leaves goes to the grid
    /// (`EditedCell.keys`). The field also tells the grid as it comes into
    /// sight, which gives it the keyboard back after a scroll took it away.
    ///
    /// SwiftUI gives a key to the handler applied last first, the one
    /// furthest from the field: the CATEGORY and ENVELOPE cells apply their
    /// lists' keys after these, so that a list, while open, takes ↑ ↓ ↩ ⇥
    /// and esc before the grid does.
    func cellKeys(_ edited: EditedCell, key: CellFocus) -> some View {
        onSubmit { edited.editor.confirm() }
            .onKeyPress(phases: [.down, .repeat], action: edited.keys)
            .onAppear { edited.appeared(key) }
    }
}

/// The cell being typed into, for the columns that are plain text:
/// DESCRIZIONE, WALLET, PERSONA, IMPORTO, and DATA, typed into from the
/// bare day number and saved as `29`, `29/8` or `29/8/2026`; a day alone
/// stays inside the month on screen, and text that means no date leaves the
/// day alone (`LedgerDate.parseDay`). Not typed into, DATA is `DayLabel`,
/// which a text field cannot draw.
///
/// `prompt` is what an empty cell says: the empty line's placeholders.
struct CellField: View {
    let field: RowField
    let key: CellFocus
    let edited: EditedCell
    var prompt = ""
    var alignment: TextAlignment = .leading
    var tint: Color = Ink.text
    /// What VoiceOver adds after the field's name and value, before what the
    /// cell takes (`LedgerHint.cell`).
    var hint = ""
    /// The stored row's kind; `nil` on the empty line.
    var kind: TransactionKind?

    var body: some View {
        let takes = LedgerHint.cell(field, of: kind)
        textField
            .textFieldStyle(.plain)
            .font(Face.row)
            .multilineTextAlignment(alignment)
            .foregroundStyle(tint)
            .accessibilityLabel(field.label)
            .help(takes)
            .accessibilityHint(hint.isEmpty ? takes : "\(hint). \(takes)")
            .focused(edited.focus, equals: key)
            .cellFocusRing(true)
            .cellKeys(edited, key: key)
    }

    @ViewBuilder
    private var textField: some View {
        if alignment == .trailing {
            // A title, not a prompt: a prompt ignores the trailing alignment
            // and would sit at the cell's left edge. Passed as a string so it
            // is shown as is and not looked up in the catalog.
            TextField(prompt, text: edited.text, selection: edited.selection)
        } else {
            TextField("", text: edited.text, selection: edited.selection, prompt: Text(prompt).foregroundStyle(Ink.text3))
        }
    }
}
