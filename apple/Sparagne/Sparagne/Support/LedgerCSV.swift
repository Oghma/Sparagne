import Foundation
import SparagneCore

/// The ledger's CSV export (⌥⌘E) of the rows on screen, quoted as RFC 4180 says, with CRLF lines.
nonisolated enum LedgerCSV {
    static let header = "date,kind,envelope,category,description,person,amount,voided"
    /// With the optional WALLET column on, the file carries it in the same
    /// place the grid does: after the description.
    static let headerWithWallet = "date,kind,envelope,category,description,wallet,person,amount,voided"

    static func header(wallet: Bool) -> String { wallet ? headerWithWallet : header }

    /// The full file text, header included. An empty `rows` still yields the
    /// header line, so a filtered month with nothing in it still exports a
    /// file a spreadsheet can open.
    ///
    /// `wallet` is the visibility of the column in the window: the export is
    /// what is on screen, columns included.
    static func render(_ rows: [TransactionRow], wallet: Bool = false) -> String {
        var text = header(wallet: wallet) + "\r\n"
        for row in rows {
            text += line(for: row, wallet: wallet) + "\r\n"
        }
        return text
    }

    /// `<vault>-<yyyy>-<mm>-<direction>.csv`, e.g. `main-2026-08-expenses.csv`,
    /// and `-<flow>` after it while the Mastro is filtered to one flow:
    /// `casa-2026-10-expenses-vacanze.csv`. A search over the year or the whole
    /// vault has `<yyyy>` or `all` in the month's place. Uses `LedgerDirection`'s raw
    /// value rather than its localized label, so the file name stays stable
    /// across locales.
    static func fileName(
        vault: String,
        month: MonthKey,
        scope: SearchScope = .month,
        direction: LedgerDirection,
        flow: String? = nil
    ) -> String {
        let period: String = switch scope {
        case .month: String(format: "%04d-%02d", month.year, month.month)
        case .year: String(format: "%04d", month.year)
        case .all: "all"
        }
        let name = "\(slug(vault))-\(period)-\(direction.rawValue)"
        guard let flow else { return name + ".csv" }
        return name + "-" + slug(flow) + ".csv"
    }

    private static func slug(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    // MARK: - Every transaction (File > Export All Transactions…)

    /// The full export (`Support/VaultExporter.swift`): every transaction of
    /// the vault, whatever the window shows. Wallet and envelope both have a
    /// column, so a transfer writes `from → to` in the one it moves and the
    /// placeholder in the other; the note keeps the core's name. `person` is
    /// who the row is for and `author` who recorded it, the same name unless
    /// one member recorded it for another.
    static let allHeader = "date,kind,amount,wallet,envelope,category,note,person,author,voided"

    /// The full file text, header included, with the conventions of
    /// `render(_:wallet:)`: CRLF, RFC 4180 quoting, amounts signed by kind.
    static func renderAll(_ rows: [TransactionRow]) -> String {
        var text = allHeader + "\r\n"
        for row in rows {
            text += allLine(for: row) + "\r\n"
        }
        return text
    }

    /// `Sparagne Casa all 2026-09-23.csv`: the vault's name as it is, less
    /// the two characters a macOS file name cannot hold, and today's date in
    /// the local calendar.
    static func allFileName(vault: String, date: Date = Date()) -> String {
        let name = vault
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        let parts = ["Sparagne", name, "all", CoreDate.day(date)].filter { !$0.isEmpty }
        return parts.joined(separator: " ") + ".csv"
    }

    private static func allLine(for row: TransactionRow) -> String {
        [
            CoreDate.day(row.occurredAt),
            row.kind.csvName,
            amountText(row),
            row.walletDisplay,
            row.envelopeDisplay,
            row.category,
            row.note,
            row.person,
            row.recordedBy,
            row.voided ? "true" : "false",
        ]
        .map(quoted)
        .joined(separator: ",")
    }

    // MARK: - The ledger's lines, and the fields both exports share

    private static func line(for row: TransactionRow, wallet: Bool) -> String {
        // A wallet transfer's `envelopeDisplay` is only the placeholder
        // (`TransactionRow`), so the export falls back to the wallet arrow
        // for that one kind; every other row already carries what it needs
        // in `envelopeDisplay`.
        let envelope = row.isTransfer && row.kind == .transferWallet ? row.walletDisplay : row.envelopeDisplay
        var fields = [
            CoreDate.day(row.occurredAt),
            row.kind.csvName,
            envelope,
            row.category,
            row.note,
        ]
        if wallet { fields.append(row.walletDisplay) }
        fields.append(contentsOf: [
            row.person,
            amountText(row),
            row.voided ? "true" : "false",
        ])
        return fields.map(quoted).joined(separator: ",")
    }

    /// Signed major units with a `.` decimal point (`LedgerMoney.editable`).
    /// Expenses export negative; income, refunds and transfers positive, the
    /// same sign convention the ledger's totals use (`SheetStats`).
    private static func amountText(_ row: TransactionRow) -> String {
        let text = LedgerMoney.editable(row.absoluteAmount)
        return row.kind == .expense ? "-\(text)" : text
    }

    private static func quoted(_ field: String) -> String {
        guard field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") else {
            return field
        }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
