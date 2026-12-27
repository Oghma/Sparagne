import SwiftUI
import SparagneCore

/// Column geometry, shared by the header, the rows and the empty line so the
/// three agree without a layout pass.
///
/// The widths are what a cell's content gets: the canvas's tracks
/// (`# 34 · Data 60 · Busta 84 · Categoria 124 · Descrizione · Wallet 84 ·
/// Persona 84 · Importo 96`) less the padding `GridCell` adds on both sides,
/// then a 28-point track after IMPORTO for the trash icon.
enum GridColumn {
    /// A cell's horizontal padding, on each side (`Metrics.cellPad`).
    static let padding: CGFloat = Metrics.cellPad
    static var ordinal: CGFloat { Metrics.scaled(34) - 2 * padding }
    // The other columns are dragged wider or narrower in the header: their
    // widths are `AppStore.ledgerColumns` (`LedgerColumn`).
    /// The track after IMPORTO for the trash icon of the row under the
    /// pointer (`RowActionTrack`): the whole track, with no cell padding
    /// around it, just wide enough for the 20-point button.
    static let action: CGFloat = 28
}

/// The narrow track at the end of every line of the grid, where the row
/// under the pointer shows its trash icon (`RowDeleteButton`). The header,
/// the due periods and the empty line reserve it too, empty, so the icon
/// coming and going moves no column.
///
/// The width hangs on a clear fill with the content over it: a frame around
/// nothing at all, an empty line's track or a row with no icon showing, is
/// dropped from the layout and would take its 28 points with it.
struct RowActionTrack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Color.clear
            .frame(width: GridColumn.action)
            .overlay { content }
    }
}

extension RowActionTrack where Content == EmptyView {
    init() {
        content = EmptyView()
    }
}

/// One cell: fixed width, one line, the grid's padding. Shared with the
/// statement import's tables (`Views/Import`), ruled as the grid is, and
/// with the Setup tables.
struct GridCell<Content: View>: View {
    var width: CGFloat?
    var alignment: Alignment = .leading
    @ViewBuilder var content: Content

    @ViewBuilder
    var body: some View {
        if width == nil {
            // DESCRIZIONE takes what the other columns leave, and never more:
            // a tag and two buttons that do not fit are cut at the cell's
            // edge rather than pushing the row wider than the sheet, where
            // its columns would no longer line up with the header's.
            cell
                .frame(minWidth: 0, maxWidth: .infinity, alignment: alignment)
                .padding(.horizontal, GridColumn.padding)
                .clipped()
                .contentShape(Rectangle())
        } else {
            cell
                .frame(width: width, alignment: alignment)
                .padding(.horizontal, GridColumn.padding)
                // The whole column is the click target. SwiftUI does not
                // hit-test the transparent part of a frame, so without this a
                // short "Casa" or the "—" of an empty note would leave most of
                // its cell dead and the row would refuse to open.
                .contentShape(Rectangle())
        }
    }

    private var cell: some View {
        content
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
