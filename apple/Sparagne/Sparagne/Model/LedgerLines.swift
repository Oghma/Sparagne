import Foundation
import SparagneCore

/// One line of the Mastro's grid: a stored transaction, or a due recurring period.
enum LedgerLine: Identifiable, Hashable, Sendable {
    case row(TransactionRow)
    case pending(DuePeriod)

    var id: String {
        switch self {
        case .row(let row): "row/\(row.id)"
        case .pending(let period): "due/\(period.id)"
        }
    }
}

/// The grid's lines in reading order, each due period among the rows of its day.
enum LedgerLines {
    /// `rows` as the store loaded them (ascending date), with the periods of
    /// `due` that belong on this sheet slotted in.
    ///
    /// A period belongs when its date is in `month` and its template's kind
    /// is in `direction`: an income template under ENTRATE, an expense or a
    /// refund one under USCITE. A wallet transfer's belongs to neither, as
    /// its row does: it shows only with `showTransfers`, under either
    /// direction, the View menu's Show Transfers. It is for the template's owner, the person the row will
    /// be for once recorded, so the PERSONA filter (`person`, `nil` for
    /// everybody) keeps only the owner's. The flow filter (`flow`) keeps the
    /// templates on that flow, a template with no flow being on Unallocated
    /// (`unallocatedId`). A search narrows the periods as it narrows the
    /// rows, by note and category.
    ///
    /// Same day as stored rows: the period goes after them. It is not written
    /// yet, so it comes last among the day's entries, where the next row
    /// typed that day would land.
    ///
    /// `hasMoreRows` says the month goes on past `rows` (the store has a next
    /// page). A period dated after the last row loaded then waits for the
    /// page that reaches its date: shown now, at the bottom, it would sit
    /// above rows of its own month that only arrive with that page.
    static func interleave(
        rows: [TransactionRow],
        due: [DuePeriod],
        month: MonthKey,
        direction: LedgerDirection,
        person: String? = nil,
        flow: Uuid? = nil,
        unallocatedId: Uuid? = nil,
        search: String = "",
        hasMoreRows: Bool = false,
        showTransfers: Bool = false,
        timeZone: TimeZone = .current
    ) -> [LedgerLine] {
        let prefix = String(format: "%04d-%02d-", month.year, month.month)
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = due
            .filter { period in
                period.date.hasPrefix(prefix)
                    && (direction.kinds.contains(period.template.kind)
                        || (showTransfers && period.template.kind == .transferWallet))
                    && (person.map { $0 == period.template.owner } ?? true)
                    && (flow.map { $0 == (period.template.flowId ?? unallocatedId) } ?? true)
                    && matches(period.template, needle)
            }
            // `NaiveDate` is `yyyy-MM-dd`, so the strings sort as the days do;
            // the template id keeps two periods of one day in a fixed order.
            .sorted { ($0.date, $0.template.id) < ($1.date, $1.template.id) }

        var lines: [LedgerLine] = []
        lines.reserveCapacity(rows.count + pending.count)
        var next = 0
        for row in rows {
            let day = CoreDate.day(row.occurredAt, timeZone: timeZone)
            while next < pending.count, pending[next].date < day {
                lines.append(.pending(pending[next]))
                next += 1
            }
            lines.append(.row(row))
        }
        if !hasMoreRows {
            lines.append(contentsOf: pending[next...].map(LedgerLine.pending))
        }
        return lines
    }

    private static func matches(_ template: RecurringView, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        return [template.note, template.category]
            .compactMap { $0 }
            .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

extension LedgerLines {
    /// What `interleave` takes and nothing else: cheap to compare where `interleave` is not.
    struct Input: Equatable {
        var rows: [TransactionRow]
        var due: [DuePeriod]
        var month: MonthKey
        var direction: LedgerDirection
        var person: String?
        var flow: Uuid?
        var unallocatedId: Uuid?
        var search: String
        var hasMoreRows: Bool
        var showTransfers = false
    }

    /// The lines and the # numbers, redone only when `Input` changes; a reference, so no redraw.
    final class Cache {
        private var input: Input?
        private let timeZone: TimeZone
        private(set) var lines: [LedgerLine] = []
        /// Each stored row's place among the rows, from 0: the # column
        /// numbers the stored rows only, since a due period is not one yet.
        private(set) var ordinals: [Uuid: Int] = [:]

        init(timeZone: TimeZone = .current) {
            self.timeZone = timeZone
        }

        func update(_ input: Input) {
            guard input != self.input else { return }
            self.input = input
            lines = interleave(
                rows: input.rows,
                due: input.due,
                month: input.month,
                direction: input.direction,
                person: input.person,
                flow: input.flow,
                unallocatedId: input.unallocatedId,
                search: input.search,
                hasMoreRows: input.hasMoreRows,
                showTransfers: input.showTransfers,
                timeZone: timeZone
            )
            ordinals = Dictionary(
                input.rows.enumerated().map { ($1.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }
}

extension LedgerDate {
    /// `"01"`: the DATA column's day, two digits so the column lines up.
    static func dayNumber(_ date: Date, calendar: Calendar = .current) -> String {
        String(format: "%02d", calendar.component(.day, from: date))
    }

    /// `"gio"` in Italian, `"Thu"` in English: the weekday after the day
    /// number in the DATA column, in the locale's own case and without the
    /// trailing dot some locales add, as `shortMonth` does.
    static func weekday(_ date: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        weekdayName(calendar.component(.weekday, from: date), style: .shortStandalone, locale: locale)
            .replacingOccurrences(of: ".", with: "")
    }
}
