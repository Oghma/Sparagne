import SwiftUI
import SparagneCore

/// The words the import sheet puts on the core's statement values: every
/// stable code of `StatementRowStatus` translated (the English reason stays
/// as the detail), the kinds, the actions and the date formats.
enum StatementText {
    /// The status badge of a previewed row. The badges speak of one row and
    /// the counts of many, so they never share a key: Italian agrees the
    /// adjective in number ("importata", "importate").
    static func status(_ status: StatementRowStatus) -> String {
        switch status {
        case .new: String(localized: "New")
        case .alreadyImported: String(localized: "Imported before")
        case .possibleDuplicate: String(localized: "Possible duplicate")
        case .matchedTransfer: String(localized: "Transfer already there")
        case .skipped(let code, _): skipped(code)
        case .invalid(let code, _): invalid(code)
        }
    }

    /// The core's English sentence behind a status, for the tooltip.
    static func detail(_ status: StatementRowStatus) -> String? {
        switch status {
        case .new, .alreadyImported, .possibleDuplicate, .matchedTransfer: nil
        case .skipped(_, let reason): reason
        case .invalid(_, let message): message
        }
    }

    static func skipped(_ code: String) -> String {
        switch code {
        case "skipped_by_rule": String(localized: "Skipped by a rule")
        case "skipped_status": String(localized: "Skipped for its status")
        case "needs_wallet": String(localized: "Needs the other wallet")
        case "zero_amount": String(localized: "Zero amount")
        case "skipped_by_you": String(localized: "Skipped by you")
        case "before_start": String(localized: "Before the start day")
        case "skipped_account": String(localized: "Account left out")
        case "internal_transfer": String(localized: "Transfer within one wallet")
        case "transfer_pair": String(localized: "Other half of a transfer")
        default: String(localized: "Not imported")
        }
    }

    static func invalid(_ code: String) -> String {
        switch code {
        case "invalid_row": String(localized: "Malformed row")
        case "invalid_date": String(localized: "Unreadable date")
        case "invalid_amount": String(localized: "Unreadable amount")
        case "currency_mismatch": String(localized: "Another currency")
        default: String(localized: "Invalid row")
        }
    }

    /// The kind column: the same lowercase words the due-recurring sheet
    /// uses.
    static func kind(_ kind: TransactionKind?) -> String {
        kind?.lowercaseTitle ?? TransactionRow.placeholder
    }

    /// The review's KIND cell: what the row is taken for, in the kind
    /// column's lowercase words, a `BySign` as the kind it resolved to and a
    /// transfer with its direction, the other wallet being written beside it.
    static func rowKind(_ action: StatementAction, resolved: TransactionKind?) -> String {
        switch action {
        case .bySign: kind(resolved)
        case .expense: kind(.expense)
        case .income: kind(.income)
        case .refund: kind(.refund)
        case .transferIn: String(localized: "transfer from")
        case .transferOut: String(localized: "transfer to")
        case .skip: String(localized: "skip")
        }
    }

    /// What becomes of a row that matched a transaction already in the
    /// vault, as the review's menu offers it. `skip` keeps the transaction
    /// there as the bank's row, claimed so that no later statement takes it
    /// for one of its own.
    static func matchChoice(_ choice: StatementMatchChoice) -> String {
        switch choice {
        case .skip: String(localized: "Keep the one already there")
        case .moveExisting: String(localized: "Move it here")
        case .importAnyway: String(localized: "Import anyway")
        case .replaceExisting: String(localized: "Replace it with the transfer")
        }
    }

    /// Beside the match of a row imported by default: the match more
    /// likely stands for another export's row, near the file's first or
    /// last days.
    static var importedByDefault: String {
        String(localized: "Maybe another row’s; imported unless you choose Keep")
    }

    /// The status of the money-in half of a move between two accounts, the
    /// transfer being written from the other half's line.
    static func otherHalf(of line: UInt32) -> String {
        String(localized: "Other half of line \(Int(line))")
    }

    /// Under half of a move between two accounts whose other half the file
    /// does not hold: it is imported as what its type says.
    static var unpairedLeg: String {
        String(localized: "Transfer with no other half in this file")
    }

    /// Under a match dated before the start day: an entry typed up to three
    /// days before it may still stand for one of the file's first rows.
    static var typedBeforeStart: String {
        String(localized: "Typed before the start date")
    }

    /// Under the entry a transfer row is imported next to, by default,
    /// since it is not very likely its other side (days apart, typed by
    /// hand).
    static var mayBeOtherSide: String {
        String(localized: "Maybe its other side: if so, choose Replace")
    }

    /// What each choice does, for the menu's tooltip and VoiceOver's hint.
    static func matchChoiceDetail(_ choice: StatementMatchChoice) -> String {
        switch choice {
        case .skip: String(localized: "The transaction already in the vault stands for this row from now on, and this row is not imported.")
        case .moveExisting: String(localized: "The transaction entered by hand moves into this statement’s wallet, and this row is not imported.")
        case .importAnyway: String(localized: "This row is imported as well, beside the transaction already in the vault.")
        case .replaceExisting: String(localized: "This row is imported as the transfer it is, and the income or expense that stood for it is deleted.")
        }
    }

    /// The transaction a flagged row matched, on the dim line under it:
    /// `2026-09-14 · Bar Centrale · Bar · in Cash`, or for a transfer
    /// `2026-09-14 · Ricarica · from ING to Revolut`. An entry a transfer
    /// row may replace says first what it is and where, the thing that
    /// would be deleted, and its note last, which a hint after it may cut:
    /// `2026-10-01 · income in Revolut · BONIFICO DA ING`.
    static func existing(_ view: TransactionView, names: NameBook, replacing: Bool = false) -> String {
        let row = TransactionRow(view: view, names: names)
        var parts = [CoreDate.day(row.occurredAt)]
        if replacing && !row.isTransfer {
            // The kind, then the wallet as an entry's line names it: "entrata
            // in Revolut" reads in Italian as "income in Revolut" does.
            parts.append(kind(view.kind) + " " + String(localized: "in \(row.walletDisplay)"))
            if !row.note.isEmpty { parts.append(row.note) }
            return parts.joined(separator: " \u{00B7} ")
        }
        if !row.note.isEmpty { parts.append(row.note) }
        if row.isTransfer {
            let from = names.wallet(view.fromId) ?? names.flow(view.fromId) ?? TransactionRow.placeholder
            let to = names.wallet(view.toId) ?? names.flow(view.toId) ?? TransactionRow.placeholder
            parts.append(String(localized: "from \(from) to \(to)"))
        } else {
            parts.append(row.category)
            parts.append(String(localized: "in \(row.walletDisplay)"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// `12 rows also look like entries in Cash`. The wallet's name sits
    /// after "in" in both languages, so the sentence is built around it
    /// rather than carry a plural with two arguments.
    static func lookalike(rows: Int, wallet: String) -> String {
        String(localized: "\(rows) rows also look like entries in") + " " + wallet
    }

    static func action(_ choice: StatementActionChoice) -> String {
        switch choice {
        case .expense: String(localized: "As expense")
        case .income: String(localized: "As income")
        case .refund: String(localized: "As refund")
        case .transferIn: String(localized: "Transfer in from…")
        case .transferOut: String(localized: "Transfer out to…")
        case .skip: String(localized: "Skip")
        case .bySign: String(localized: "By sign")
        }
    }

    /// `,` and `;` as themselves, a tab by name.
    static func delimiter(_ delimiter: String) -> String {
        switch delimiter {
        case "\t", "\\t", "tab", "TAB": String(localized: "Tab")
        default: delimiter
        }
    }
}

/// `StatementDateFormat` as one flat choice of a picker, named by an example
/// of the file's own (`StatementDateExample`). Two are patterns the core has
/// no name for; any other pattern is typed beside `custom`.
enum StatementDateChoice: String, CaseIterable, Identifiable {
    case dayMonthYear
    case monthDayYear
    case isoDate
    case isoDateTime
    case dayMonthYearTime
    case compactDate
    case dateTimeUtc
    case custom

    var id: String { rawValue }

    private static let compactPattern = "%Y%m%d"

    init(_ format: StatementDateFormat) {
        switch format {
        case .dateTimeUtc: self = .dateTimeUtc
        case .isoDate: self = .isoDate
        case .isoDateTime: self = .isoDateTime
        case .dayMonthYear: self = .dayMonthYear
        case .monthDayYear: self = .monthDayYear
        case .custom(let pattern):
            if pattern == Self.compactPattern {
                self = .compactDate
            } else {
                self = StatementDateExample.dayMonthTimePatterns.contains(pattern) ? .dayMonthYearTime : .custom
            }
        }
    }

    /// The format for this choice, with the marks `example` writes; a custom
    /// one keeps the pattern already there, or starts from the ISO day.
    func format(keeping current: StatementDateFormat, example: StatementDateExample) -> StatementDateFormat {
        switch self {
        case .dateTimeUtc: .dateTimeUtc
        case .isoDate: .isoDate
        case .isoDateTime: .isoDateTime
        case .dayMonthYear: .dayMonthYear
        case .monthDayYear: .monthDayYear
        case .dayMonthYearTime: .custom(pattern: example.dayMonthTimePattern)
        case .compactDate: .custom(pattern: Self.compactPattern)
        case .custom: .custom(pattern: Self.pattern(of: current) ?? "%Y-%m-%d")
        }
    }

    /// The chrono pattern of a custom format.
    static func pattern(of format: StatementDateFormat) -> String? {
        if case .custom(let pattern) = format { return pattern }
        return nil
    }

    /// An example of the format, which says more than its name.
    var label: String { label(for: .standard) }

    /// `example` as this format writes it. A day-first and a month-first
    /// date that look alike say which they are.
    func label(for example: StatementDateExample) -> String {
        switch self {
        case .dateTimeUtc: "\(example.isoDay) \(example.clock) UTC"
        case .isoDate: example.isoDay
        case .isoDateTime: "\(example.isoDay) \(example.clock)"
        case .dayMonthYear:
            example.isAmbiguous ? String(localized: "\(example.dayFirst) (day first)") : example.dayFirst
        case .monthDayYear:
            example.isAmbiguous ? String(localized: "\(example.monthFirst) (month first)") : example.monthFirst
        case .dayMonthYearTime: "\(example.dayFirst) \(example.hasSeconds ? example.clock : example.shortClock)"
        case .compactDate: example.compactDay
        case .custom: String(localized: "Custom…")
        }
    }
}

/// A date of the file, taken apart so that every format can show how it
/// would write that same date, with the file's own separator and year.
nonisolated struct StatementDateExample: Equatable, Sendable {
    var year = 2026
    var month = 9
    var day = 16
    var hour = 8
    var minute = 54
    var second = 40
    var hasSeconds = true
    /// Between the numbers of a day-first or month-first date.
    var separator = "/"
    /// The year is written with two digits.
    var hasShortYear = false
    /// The file writes two numbers that may each be the day (`03/04/2026`),
    /// so both readings show them as they are.
    var readsBothWays = false

    /// For a file with no date to show.
    static let standard = StatementDateExample()

    /// The most telling of a column's values: one whose day cannot be a
    /// month, else the first that is a date.
    static func among(_ values: [String]) -> StatementDateExample {
        let examples = values.compactMap(StatementDateExample.init(reading:))
        return examples.first { !$0.isAmbiguous } ?? examples.first ?? .standard
    }

    /// The day may be taken for a month.
    var isAmbiguous: Bool { day <= 12 }

    var isoDay: String { "\(Self.padded(year, 4))-\(Self.padded(month))-\(Self.padded(day))" }
    var compactDay: String { Self.padded(year, 4) + Self.padded(month) + Self.padded(day) }
    var clock: String { "\(shortClock):\(Self.padded(second))" }
    var shortClock: String { "\(Self.padded(hour)):\(Self.padded(minute))" }
    var dayFirst: String { numbers(day, month) }
    var monthFirst: String { readsBothWays ? dayFirst : numbers(month, day) }

    /// The pattern of a day-first date with its time, as this one writes it.
    var dayMonthTimePattern: String {
        Self.timePattern(separator: separator, shortYear: hasShortYear, seconds: hasSeconds)
    }

    /// Every pattern `dayMonthTimePattern` may give.
    static let dayMonthTimePatterns: Set<String> = {
        var patterns: Set<String> = []
        for separator in ["/", ".", "-"] {
            for shortYear in [false, true] {
                for seconds in [false, true] {
                    patterns.insert(StatementDateExample.timePattern(separator: separator, shortYear: shortYear, seconds: seconds))
                }
            }
        }
        return patterns
    }()

    private static func timePattern(separator: String, shortYear: Bool, seconds: Bool) -> String {
        "%d\(separator)%m\(separator)\(shortYear ? "%y" : "%Y") %H:%M\(seconds ? ":%S" : "")"
    }

    private func numbers(_ first: Int, _ second: Int) -> String {
        let written = hasShortYear ? Self.padded(year % 100) : Self.padded(year, 4)
        return [Self.padded(first), Self.padded(second), written].joined(separator: separator)
    }

    private static func padded(_ number: Int, _ width: Int = 2) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

nonisolated extension StatementDateExample {
    /// `31/12/2026`, `31.12.26`, `2026-12-31 10:22:03`, `20261231`; `nil`
    /// for anything else.
    init?(reading value: String) {
        let text = value.trimmed
        let groups = text.split(whereSeparator: { !("0"..."9").contains($0) }).map(String.init)
        guard let head = groups.first, text.hasPrefix(head) else { return nil }
        self.init()
        var time = groups.dropFirst(3).compactMap { Int($0) }
        if head.count == 8, let whole = Int(head) {
            (year, month, day) = (whole / 10_000, whole / 100 % 100, whole % 100)
            time = groups.dropFirst().compactMap { Int($0) }
        } else {
            guard groups.count >= 3, let first = Int(head), let second = Int(groups[1]), let third = Int(groups[2]) else {
                return nil
            }
            if head.count == 4 {
                (year, month, day) = (first, second, third)
            } else {
                guard head.count <= 2, groups[2].count == 2 || groups[2].count == 4 else { return nil }
                hasShortYear = groups[2].count == 2
                year = hasShortYear ? 2000 + third : third
                // Only a second number over 12 says the month comes first.
                (day, month) = second > 12 ? (second, first) : (first, second)
                readsBothWays = first <= 12 && second <= 12
                let mark = String(text.dropFirst(head.count).prefix(1))
                if ["/", ".", "-"].contains(mark) { separator = mark }
            }
        }
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        if time.count >= 2, time[0] < 24, time[1] < 60 {
            (hour, minute) = (time[0], time[1])
            second = time.count > 2 && time[2] < 60 ? time[2] : 0
        }
        hasSeconds = time.count > 2
    }
}
