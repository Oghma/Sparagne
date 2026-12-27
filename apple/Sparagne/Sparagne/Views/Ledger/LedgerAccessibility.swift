import SwiftUI
import SparagneCore

/// What VoiceOver reads for a row of the grid: its cells as one sentence, in
/// the order the eye scans them, so the grid is walked a row at a time rather
/// than a cell at a time. The amount says its kind, which the grid shows only
/// by color.
enum LedgerAccessibility {
    static func label(for row: TransactionRow, showsWallet: Bool = false, locale: Locale = .autoupdatingCurrent) -> String {
        var parts = [
            row.occurredAt.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale)),
            amount(row),
            row.category,
        ]
        if !row.note.isEmpty { parts.append(row.note) }
        if row.envelopeDisplay != TransactionRow.placeholder {
            parts.append(String(localized: "flow \(row.envelopeDisplay)"))
        }
        // A wallet transfer's route is on screen whatever the column, in
        // the description's tag (`TransactionRow.transferRoute`).
        if showsWallet || row.kind == .transferWallet, row.walletDisplay != TransactionRow.placeholder {
            parts.append(String(localized: "wallet \(row.walletDisplay)"))
        }
        parts.append(person(row.person))
        if row.isOnBehalf { parts.append(recordedBy(row.recordedBy)) }
        if row.voided { parts.append(String(localized: "deleted")) }
        return parts.joined(separator: ", ")
    }

    /// "Persona, Elisa": the column's name before the value, as the open
    /// row's cells are read.
    static func person(_ name: String) -> String {
        String(localized: "Person, \(name)")
    }

    /// "registrata da Matteo": who typed a row that is for someone else, the
    /// same words the PERSONA cell shows on hover.
    static func recordedBy(_ name: String) -> String {
        String(localized: "recorded by \(name)")
    }

    /// A due period as one sentence: what it is, how much, when; the two
    /// buttons are the row's actions (`PendingRowView`). `amount` is what
    /// Registra records (`AppStore.amount(of:)`), the template's by default.
    static func label(for period: DuePeriod, amount: Int64? = nil, locale: Locale = .autoupdatingCurrent) -> String {
        let template = period.template
        var parts: [String] = []
        if let note = template.note, !note.isEmpty { parts.append(note) }
        if let category = template.category, !category.isEmpty { parts.append(category) }
        parts.append(LedgerMoney.amount(amount ?? template.amount))
        if let day = CoreDate.localDay(period.date) {
            parts.append(day.formatted(Date.FormatStyle(locale: locale).day().month(.wide)))
        }
        parts.append(person(template.owner))
        return String(localized: "Recurring entry to confirm: \(parts.joined(separator: ", "))")
    }

    private static func amount(_ row: TransactionRow) -> String {
        let value = LedgerMoney.amount(row.absoluteAmount)
        return switch row.kind {
        case .expense: String(localized: "expense \(value)")
        case .income: String(localized: "income \(value)")
        case .refund: String(localized: "refund \(value)")
        case .transferWallet, .transferFlow: String(localized: "transfer \(value)")
        }
    }
}
