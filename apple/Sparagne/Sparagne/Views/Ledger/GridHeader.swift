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
            cell(.date, width: columns[.date])
            if showsWallet {
                cell(.wallet, width: columns[.wallet])
            }
            cell(.flow, width: columns[.flow])
            cell(.category, width: columns[.category])
            cell(.note, width: nil)
            cell(.amount, width: columns[.amount], alignment: .trailing)
            cell(.person, width: columns[.person])
            RowActionTrack()
        }
        .frame(height: Metrics.headerHeight)
        .background(Ink.sheet)
        .overlay { ColumnResizeHandles(store: store, showsWallet: showsWallet) }
    }

    /// `field`'s heading, with what the column takes on hover.
    private func cell(_ field: RowField, width: CGFloat?, alignment: Alignment = .leading) -> some View {
        let hint = LedgerHint.heading(field, editable: store.canWrite)
        return GridCell(width: width, alignment: alignment) {
            heading(field.label).accessibilityHint(hint)
        }
        .help(hint)
    }

    /// A column heading, announced as one, and `#` as a word.
    private func heading(_ text: String, spoken: String? = nil) -> some View {
        SectionLabel(text: text)
            .accessibilityLabel(spoken ?? text)
            .accessibilityAddTraits(.isHeader)
    }
}
