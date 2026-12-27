import SwiftUI
import SparagneCore

/// The column headings: small, medium weight, `text3`, on the sheet's own
/// ground (`.r.hd`). The grid draws the stronger rule under them.
struct GridHeader: View {
    let store: AppStore
    /// The optional WALLET column, off by default.
    var showsWallet = false

    private var columns: LedgerColumnWidths { store.ledgerColumns }

    var body: some View {
        HStack(spacing: 0) {
            GridCell(width: GridColumn.ordinal, alignment: .trailing) {
                heading("#", spoken: String(localized: "Number"))
            }
            GridCell(width: columns[.date]) { heading(RowField.date.label) }
            if showsWallet {
                GridCell(width: columns[.wallet]) { heading(RowField.wallet.label) }
            }
            GridCell(width: columns[.flow]) { heading(RowField.flow.label) }
            GridCell(width: columns[.category]) { heading(RowField.category.label) }
            GridCell { heading(RowField.note.label) }
            GridCell(width: columns[.amount], alignment: .trailing) { heading(RowField.amount.label) }
            GridCell(width: columns[.person]) { heading(RowField.person.label) }
            RowActionTrack()
        }
        .frame(height: Metrics.headerHeight)
        .background(Ink.sheet)
        .overlay { ColumnResizeHandles(store: store, showsWallet: showsWallet) }
    }

    /// A column heading, announced as one, and `#` as a word.
    private func heading(_ text: String, spoken: String? = nil) -> some View {
        SectionLabel(text: text)
            .accessibilityLabel(spoken ?? text)
            .accessibilityAddTraits(.isHeader)
    }
}
