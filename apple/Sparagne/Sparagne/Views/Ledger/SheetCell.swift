import SwiftUI
import SparagneCore

/// Where the grid's cursor is on a line, for the line it is on: the cell
/// selected, and whether it is being typed into. Every other line gets `nil`
/// and draws no ring.
struct LineCursor: Equatable {
    let field: RowField
    let editing: Bool
}

/// A cell as the sheet draws it while it is not being typed into, which is
/// every cell but one: its text, the whole column wide, with the cursor's
/// ring when it is the selected cell (`cellSelectionRing`). A click selects
/// it and a second one types into it (`LedgerGrid.click`).
struct SheetCell<Content: View>: View {
    var width: CGFloat?
    var alignment: Alignment = .leading
    let selected: Bool
    let onClick: () -> Void
    /// What can be typed here, on hover.
    var hint: String?
    @ViewBuilder var content: Content

    var body: some View {
        GridCell(width: width, alignment: alignment) {
            content
                .frame(maxWidth: .infinity, alignment: alignment)
                .cellSelectionRing(selected)
                .help(ifAny: hint)
        }
        .onTapGesture(perform: onClick)
    }
}

/// What the lines whose cells the cursor moves over share, a stored row and
/// the empty line: a field's identity, whether the cursor is on it, and its
/// cell while it is not being typed into.
protocol SheetLine {
    /// The row's id; `nil` for the empty line.
    var rowId: Uuid? { get }
    /// The cursor, while it is on this line.
    var cursor: LineCursor? { get }
    /// A click on a cell of the line.
    var onClick: (RowField) -> Void { get }
}

extension SheetLine {
    func key(_ field: RowField) -> CellFocus { CellFocus(row: rowId, field: field) }

    /// The editor only ever types into a cell that can be typed into
    /// (`LedgerCursor.isEditable`), so a field here is always one.
    func isEdited(_ field: RowField) -> Bool { cursor == LineCursor(field: field, editing: true) }

    func isSelected(_ field: RowField) -> Bool { cursor == LineCursor(field: field, editing: false) }

    func sheetCell<Content: View>(
        _ field: RowField,
        width: CGFloat?,
        alignment: Alignment = .leading,
        hint: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        SheetCell(
            width: width,
            alignment: alignment,
            selected: isSelected(field),
            onClick: { onClick(field) },
            hint: hint,
            content: content
        )
    }
}
