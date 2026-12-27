import Foundation
import SparagneCore

/// How far the Mastro's search looks.
enum SearchScope: String, CaseIterable, Sendable {
    /// The month on screen, narrowed in the grid itself.
    case month
    /// The year of the month on screen.
    case year
    /// The whole vault.
    case all

    var label: String {
        switch self {
        case .month: String(localized: "Month")
        case .year: String(localized: "Year")
        case .all: String(localized: "All")
        }
    }

    /// What the empty search field says.
    var prompt: String {
        switch self {
        case .month: String(localized: "Search the month")
        case .year: String(localized: "Search the year")
        case .all: String(localized: "Search every month")
        }
    }
}

/// The rows a search past the month has found so far, newest first.
struct SearchResults: Equatable, Sendable {
    var rows: [TransactionRow]
    /// The next page, while there is one.
    var nextCursor: String?
    /// What they were found with: the next page continues this query, not
    /// whatever the search field says by then.
    let filter: TransactionFilter
}

/// One month of a search's results.
struct SearchMonth: Identifiable, Equatable, Sendable {
    /// A row and its place among all the results, the # column's number.
    struct Line: Identifiable, Equatable, Sendable {
        let index: Int
        let row: TransactionRow

        var id: Uuid { row.id }
    }

    let month: MonthKey
    var lines: [Line]

    var id: String { month.id }

    /// `rows`, newest first, cut where the month changes.
    static func groups(_ rows: [TransactionRow], calendar: Calendar = .current) -> [SearchMonth] {
        var groups: [SearchMonth] = []
        for (index, row) in rows.enumerated() {
            let month = MonthKey(row.occurredAt, calendar: calendar)
            let line = Line(index: index, row: row)
            if groups.last?.month == month {
                groups[groups.count - 1].lines.append(line)
            } else {
                groups.append(SearchMonth(month: month, lines: [line]))
            }
        }
        return groups
    }
}

/// The Mastro's search over a year or the whole vault.
extension AppStore {
    // The grid is about one month: its new line, its due periods, its cursor. A wider search
    // shows its rows in a list of their own, only to read (`SearchResultsView`), and a click
    // on one goes to its month. Every other filter over the grid holds there too.

    /// A text is searched past the month on screen.
    var isSearchingWide: Bool {
        searchScope != .month && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The results are on screen in place of the grid. They stay until the
    /// reload that follows them has brought the month's rows, so the grid
    /// never comes back on a month still narrowed by the search.
    var showsSearchResults: Bool { isSearchingWide || searchResults != nil }

    /// The rows found, less those waiting on the undo toast.
    var searchRows: [TransactionRow] { withoutPendingVoid(searchResults?.rows ?? []) }

    /// Runs the search again, or drops its results when there is none: the
    /// last thing every `reload()` does, so a sync or a write shows here too.
    func loadSearchResults() async {
        searchGeneration += 1
        let generation = searchGeneration
        guard let vault = currentVault, isSearchingWide else {
            searchResults = nil
            return
        }
        let filter = searchFilter
        guard let page = await searchPage(filter, in: vault.id, after: nil), generation == searchGeneration else { return }
        searchResults = SearchResults(rows: page.rows, nextCursor: page.next, filter: filter)
    }

    /// Appends the next page: the list asks when its last row comes into view.
    func loadMoreSearchResults() async {
        guard let vault = currentVault, let found = searchResults, let cursor = found.nextCursor else { return }
        let generation = searchGeneration
        guard let page = await searchPage(found.filter, in: vault.id, after: cursor),
              // Another search landed meanwhile, or another caller got this page.
              generation == searchGeneration, searchResults?.nextCursor == cursor
        else { return }
        searchResults?.rows.append(contentsOf: page.rows)
        searchResults?.nextCursor = page.next
    }

    /// Every remaining page, for the ⌘E export.
    func loadAllSearchResults() async {
        while let cursor = searchResults?.nextCursor {
            await loadMoreSearchResults()
            // A refused page, with the alert up: stop rather than ask for ever.
            if searchResults?.nextCursor == cursor { return }
        }
    }

    /// A result was clicked: the Mastro on its month with nothing searched,
    /// the row selected and scrolled to (`reveal`). A transfer is in the list
    /// only with the Transfers chip on, which a flow filter, dropped on the
    /// way, may have stood in for.
    func openSearchResult(_ row: TransactionRow) {
        if row.isTransfer { showTransfers = true }
        let list: LedgerDirection = switch row.kind {
        case .income: .income
        case .expense, .refund: .expenses
        case .transferWallet, .transferFlow: direction
        }
        reveal(transactionId: row.id, occurredAt: CoreDate.offset(row.occurredAt), direction: list)
    }

    /// The grid's filter over the scope's dates, newest first.
    private var searchFilter: TransactionFilter {
        switch searchScope {
        case .month:
            let bounds = month.bounds()
            return listFilter(from: bounds.from, to: bounds.to, ascending: false)
        case .year:
            let bounds = MonthKey.yearBounds(month.year)
            return listFilter(from: bounds.first, to: bounds.last, ascending: false)
        case .all:
            return listFilter(from: nil, to: nil, ascending: false)
        }
    }

    /// One page of `filter`, or `nil` with the core's refusal on the alert.
    private func searchPage(
        _ filter: TransactionFilter,
        in vaultId: Uuid,
        after cursor: String?
    ) async -> (rows: [TransactionRow], next: String?)? {
        do {
            let page = try await core.read { [limit = Self.pageSize] in
                try $0.listTransactions(vaultId: vaultId, filter: filter, limit: limit, cursor: cursor)
            }
            return (page.items.map { TransactionRow(view: $0, names: names) }, page.nextCursor)
        } catch {
            report(error)
            return nil
        }
    }
}
