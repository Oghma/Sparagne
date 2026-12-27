import SparagneCore
import SwiftUI

/// The rows a search past the month found, in the grid's columns and under
/// their months, newest first. Only to read: a click on one opens its month
/// in the grid with the row selected (`AppStore.openSearchResult`).
struct SearchResultsView: View {
    let store: AppStore

    @State private var hovered: Uuid?
    // What `LedgerRowView` hands the one cell being typed into; none is here.
    @FocusState private var focus: CellFocus?
    @State private var completion = CategoryCompletionModel()
    @State private var envelopes = EnvelopeChoiceModel()

    var body: some View {
        VStack(spacing: 0) {
            GridHeader(store: store, showsWallet: store.showWalletColumn)
                .overlay(alignment: .bottom) { Rectangle().fill(Ink.line2).frame(height: 1) }
            if store.searchResults == nil {
                // The first page is on its way.
                EmptyRowLines()
            } else if store.searchRows.isEmpty {
                empty
            } else {
                results
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Ink.sheet)
    }

    private var results: some View {
        let rows = store.searchRows
        let last = rows.count - 1
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                ForEach(SearchMonth.groups(rows)) { group in
                    Section {
                        ForEach(group.lines) { line in
                            rowView(line)
                                .onAppear {
                                    if line.index == last { Task { await store.loadMoreSearchResults() } }
                                }
                        }
                    } header: {
                        heading(group.month)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var empty: some View {
        VStack {
            Spacer()
            Text(String(localized: "Nothing found"))
                .font(Face.row)
                .foregroundStyle(Ink.text3)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func heading(_ month: MonthKey) -> some View {
        SectionLabel(text: month.title(), tint: Ink.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.cellPad)
            .frame(height: Metrics.rowHeight)
            .background(Ink.card)
            .rowRule()
            .accessibilityAddTraits(.isHeader)
    }

    private func rowView(_ line: SearchMonth.Line) -> some View {
        let row = line.row
        return LedgerRowView(
            ordinal: line.index + 1,
            row: row,
            store: store,
            showsWallet: store.showWalletColumn,
            cursor: nil,
            edited: EditedCell(
                editor: store.ledgerEditor,
                focus: $focus,
                selection: .constant(nil),
                typed: false,
                keys: { _ in .ignored },
                appeared: { _ in }
            ),
            completion: completion,
            envelopes: envelopes,
            onClick: { _ in store.openSearchResult(row) }
        )
        .rowRule()
        .background(hovered == row.id ? Ink.card : Color.clear)
        .hoverId($hovered, row.id)
        .help(String(localized: "Show in the ledger"))
        .contextMenu {
            Button(String(localized: "Show in the ledger")) { store.openSearchResult(row) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerAccessibility.label(for: row, showsWallet: store.showWalletColumn))
        .accessibilityHint(String(localized: "Show in the ledger"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.openSearchResult(row) }
    }
}
