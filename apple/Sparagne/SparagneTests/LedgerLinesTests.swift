import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Where the due recurring periods sit among the grid's rows
/// (`LedgerLines.interleave`).
struct LedgerLinesTests {
    private static let zone = TimeZone(identifier: "Europe/Rome") ?? .gmt
    private static let october = MonthKey(year: 2026, month: 10)

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// An expense on `day` of October 2026 at `hour`, Rome time.
    private static func row(day: Int, hour: Int = 12, note: String) -> TransactionRow {
        let date = calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour)) ?? Date()
        return TestRow.make("row-\(note)", note: note, occurredAt: date)
    }

    private static func due(
        _ date: NaiveDate,
        kind: TransactionKind = .expense,
        note: String,
        category: String? = "Casa",
        owner: String = "matteo",
        flowId: Uuid? = nil
    ) -> DuePeriod {
        let template = RecurringFixture.template(
            "tpl-\(note)", kind: kind, amount: 78_000, flowId: flowId, category: category, note: note, owner: owner
        )
        return DuePeriod(template: template, date: date)
    }

    /// `"r:coop"` for a row, `"p:mutuo"` for a pending period: the order in
    /// one line of text.
    private static func names(_ lines: [LedgerLine]) -> [String] {
        lines.map { line in
            switch line {
            case .row(let row): "r:\(row.note)"
            case .pending(let period): "p:\(period.template.note ?? "")"
            }
        }
    }

    private static func interleave(
        _ rows: [TransactionRow],
        _ due: [DuePeriod],
        direction: LedgerDirection = .expenses,
        person: String? = nil,
        flow: Uuid? = nil,
        unallocatedId: Uuid? = nil,
        search: String = "",
        hasMoreRows: Bool = false,
        showTransfers: Bool = false
    ) -> [String] {
        names(
            LedgerLines.interleave(
                rows: rows,
                due: due,
                month: october,
                direction: direction,
                person: person,
                flow: flow,
                unallocatedId: unallocatedId,
                search: search,
                hasMoreRows: hasMoreRows,
                showTransfers: showTransfers,
                timeZone: zone
            )
        )
    }

    @Test("A due period sits at its date among the rows, in ascending order")
    func order() {
        let rows = [Self.row(day: 2, note: "coop"), Self.row(day: 5, note: "bar"), Self.row(day: 20, note: "cinema")]
        let due = [Self.due("2026-10-15", note: "luce"), Self.due("2026-10-03", note: "mutuo")]
        #expect(Self.interleave(rows, due) == ["r:coop", "p:mutuo", "r:bar", "p:luce", "r:cinema"])
    }

    @Test("Periods before the first row lead, periods after the last row trail, and none needs rows to show")
    func edges() {
        let rows = [Self.row(day: 10, note: "coop")]
        let due = [Self.due("2026-10-31", note: "affitto"), Self.due("2026-10-01", note: "mutuo")]
        #expect(Self.interleave(rows, due) == ["p:mutuo", "r:coop", "p:affitto"])
        #expect(Self.interleave([], due) == ["p:mutuo", "p:affitto"])
    }

    @Test("With another page to come, the periods past the last row loaded wait for it")
    func morePages() {
        let firstPage = [Self.row(day: 2, note: "coop"), Self.row(day: 10, note: "bar")]
        let due = [
            Self.due("2026-10-05", note: "mutuo"),
            Self.due("2026-10-10", note: "luce"),
            Self.due("2026-10-25", note: "affitto"),
        ]
        // The next page may still hold rows of the 10th, and the 25th's
        // period would sit above every one of them.
        #expect(Self.interleave(firstPage, due, hasMoreRows: true) == ["r:coop", "p:mutuo", "r:bar"])
        let lastPage = firstPage + [Self.row(day: 10, hour: 20, note: "cena"), Self.row(day: 28, note: "cinema")]
        #expect(
            Self.interleave(lastPage, due)
                == ["r:coop", "p:mutuo", "r:bar", "r:cena", "p:luce", "p:affitto", "r:cinema"]
        )
    }

    @Test("The grid's cache hands the lines back as they were, and works them out again when their input changes")
    func cache() {
        let cache = LedgerLines.Cache(timeZone: Self.zone)
        var input = LedgerLines.Input(
            rows: [Self.row(day: 2, note: "coop"), Self.row(day: 10, note: "bar")],
            due: [Self.due("2026-10-25", note: "affitto")],
            month: Self.october,
            direction: .expenses,
            search: "",
            hasMoreRows: true
        )
        cache.update(input)
        #expect(Self.names(cache.lines) == ["r:coop", "r:bar"])
        #expect(cache.ordinals == ["row-coop": 0, "row-bar": 1])

        cache.update(input)
        #expect(Self.names(cache.lines) == ["r:coop", "r:bar"])

        // The last page landed with one more row: the period shows after it.
        input.rows.append(Self.row(day: 20, note: "cinema"))
        input.hasMoreRows = false
        cache.update(input)
        #expect(Self.names(cache.lines) == ["r:coop", "r:bar", "r:cinema", "p:affitto"])
        #expect(cache.ordinals["row-cinema"] == 2)

        input.direction = .income
        cache.update(input)
        #expect(Self.names(cache.lines) == ["r:coop", "r:bar", "r:cinema"])
    }

    @Test("Only the month on screen: a period of September or November stays off October's sheet")
    func monthBounds() {
        let due = [
            Self.due("2026-09-30", note: "settembre"),
            Self.due("2026-10-01", note: "primo"),
            Self.due("2026-10-31", note: "ultimo"),
            Self.due("2026-11-01", note: "novembre"),
        ]
        #expect(Self.interleave([], due) == ["p:primo", "p:ultimo"])
    }

    @Test("An income template shows under ENTRATE only, an expense template under USCITE only")
    func direction() {
        let due = [Self.due("2026-10-01", kind: .income, note: "stipendio"), Self.due("2026-10-01", note: "mutuo")]
        #expect(Self.interleave([], due, direction: .income) == ["p:stipendio"])
        #expect(Self.interleave([], due, direction: .expenses) == ["p:mutuo"])
    }

    @Test("A refund template's period sits under USCITE with the expenses")
    func refundUnderExpenses() {
        let due = [Self.due("2026-10-03", kind: .refund, note: "rimborso")]
        #expect(Self.interleave([], due, direction: .expenses) == ["p:rimborso"])
        #expect(Self.interleave([], due, direction: .income).isEmpty)
    }

    @Test("A transfer template's period shows only with the transfers on, under either direction")
    func transferPeriods() {
        let due = [
            Self.due("2026-10-05", kind: .transferWallet, note: "risparmio", category: nil),
            Self.due("2026-10-01", note: "mutuo"),
        ]
        #expect(Self.interleave([], due) == ["p:mutuo"])
        #expect(Self.interleave([], due, direction: .income).isEmpty)
        #expect(Self.interleave([], due, showTransfers: true) == ["p:mutuo", "p:risparmio"])
        #expect(Self.interleave([], due, direction: .income, showTransfers: true) == ["p:risparmio"])
    }

    @Test("Under the PERSONA filter a period shows for its template's owner only, the person it will be for")
    func person() {
        let due = [
            Self.due("2026-10-01", note: "mutuo", owner: "matteo"),
            Self.due("2026-10-02", note: "palestra", owner: "elisa"),
        ]
        #expect(Self.interleave([], due) == ["p:mutuo", "p:palestra"])
        #expect(Self.interleave([], due, person: "elisa") == ["p:palestra"])
        #expect(Self.interleave([], due, person: "matteo") == ["p:mutuo"])
        #expect(Self.interleave([], due, person: "bob").isEmpty)
    }

    @Test("Under the flow filter a period shows for its template's flow only, a template with no flow being on Unallocated")
    func flow() {
        let due = [
            Self.due("2026-10-01", note: "mutuo", flowId: "casa"),
            Self.due("2026-10-02", note: "palestra"),
            Self.due("2026-10-03", note: "treno", flowId: "viaggi"),
        ]
        #expect(Self.interleave([], due, unallocatedId: "unalloc") == ["p:mutuo", "p:palestra", "p:treno"])
        #expect(Self.interleave([], due, flow: "casa", unallocatedId: "unalloc") == ["p:mutuo"])
        #expect(Self.interleave([], due, flow: "unalloc", unallocatedId: "unalloc") == ["p:palestra"])
        #expect(Self.interleave([], due, flow: "altro", unallocatedId: "unalloc").isEmpty)
    }

    @Test("On a day that already has rows, the period comes after them, before the next day's")
    func sameDay() {
        let rows = [
            Self.row(day: 1, hour: 8, note: "colazione"),
            Self.row(day: 1, hour: 23, note: "cena"),
            Self.row(day: 2, hour: 0, note: "benzina"),
        ]
        let due = [Self.due("2026-10-01", note: "mutuo")]
        #expect(Self.interleave(rows, due) == ["r:colazione", "r:cena", "p:mutuo", "r:benzina"])
    }

    @Test("A search narrows the periods as it does the rows, by note or category, ignoring case and accents")
    func search() {
        let due = [
            Self.due("2026-10-01", note: "mutuo", category: "Casa"),
            Self.due("2026-10-02", note: "palestra", category: "Salute"),
        ]
        #expect(Self.interleave([], due, search: "MUT") == ["p:mutuo"])
        #expect(Self.interleave([], due, search: "salute") == ["p:palestra"])
        #expect(Self.interleave([], due, search: "   ") == ["p:mutuo", "p:palestra"])
    }

    @Test("The DATA column writes the day in two digits and the weekday in the locale's short form")
    func dayAndWeekday() throws {
        let thursday = try #require(Self.calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12)))
        #expect(LedgerDate.dayNumber(thursday, calendar: Self.calendar) == "01")
        #expect(LedgerDate.weekday(thursday, calendar: Self.calendar, locale: Locale(identifier: "it_IT")) == "gio")
        #expect(LedgerDate.weekday(thursday, calendar: Self.calendar, locale: Locale(identifier: "en_US")) == "Thu")
    }
}
