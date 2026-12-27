import SwiftUI
import SparagneCore

/// Why the review marks a row as it does, in plain words: what it matched,
/// how far apart the two are and where it was found, or what keeps the row
/// out. Said from what the preview already knows; the rules themselves are
/// the core's (`docs/STATEMENTS.md`).
extension StatementText {
    static func why(_ row: StatementRow, in model: StatementImportModel) -> [String] {
        let leftOut = StatementImportModel.takesTick(row) && !model.isIncluded(row.line)
        var lines: [String] = []
        switch row.status {
        case .new, .possibleDuplicate, .matchedTransfer:
            if let existing = row.existing {
                lines = matched(row, with: existing, in: model)
            } else {
                lines = [unmatched(row, in: model)]
            }
            if StatementImportModel.isUnpairedHalf(row) {
                lines.append(String(localized: "The file marks it as half of a transfer between your accounts, but the other half is not in it: it is imported as what its type says."))
            }
            if !leftOut, StatementImportModel.isFlagged(row) {
                lines.append(matchChoiceDetail(model.matchChoice(for: row) ?? model.defaultChoice(for: row)))
            }
        case .alreadyImported:
            lines = [String(localized: "An earlier import already wrote this row, or found the transaction that stands for it. It is never imported twice.")]
        case .skipped(let code, let reason):
            lines = [whySkipped(code, reason: reason, row: row)]
        case .invalid(let code, let message):
            lines = [whyInvalid(code, in: model), message].filter { !$0.isEmpty }
        }
        if StatementImportModel.takesAction(row), let rule = decidingRule(of: row, in: model) {
            lines.append(String(localized: "The description rule “\(rule)” decides this row."))
        }
        if leftOut { lines.append(leftOutByYou) }
        return lines
    }

    /// The days between the calendar dates of two transactions, each in its
    /// own offset, as the core counts them.
    static func daysApart(_ one: OffsetDateTime, _ other: OffsetDateTime) -> Int? {
        func day(_ stamp: OffsetDateTime) -> Date? {
            CoreDate.localDay(String(stamp.prefix(10)), timeZone: CoreDate.utc)
        }
        guard let first = day(one), let second = day(other) else { return nil }
        return Int((abs(first.timeIntervalSince(second)) / 86_400).rounded())
    }

    // MARK: - Pieces

    private static func matched(
        _ row: StatementRow, with existing: TransactionView, in model: StatementImportModel
    ) -> [String] {
        let names = model.store.names
        let replaces = StatementImportModel.isReplace(row)
        let transfer = existing.kind == .transferWallet
        var lines: [String] = []
        if replaces {
            lines.append(String(localized: "This row is a transfer, and the vault holds an entry of the same amount that may be its other side:"))
        } else if transfer {
            lines.append(String(localized: "The vault already holds a transfer of the same amount between your wallets, going the same way as this row:"))
        } else {
            lines.append(String(localized: "The vault already holds a transaction of the same amount, moving the money the same way as this row:"))
        }
        lines.append(StatementText.existing(existing, names: names, replacing: replaces))
        if let days = row.occurredAt.flatMap({ daysApart($0, existing.occurredAt) }) {
            let gap = days == 0
                ? String(localized: "The two are dated the same day.")
                : String(localized: "The two are dated \(days) days apart.")
            let limit = replaces || transfer
                ? String(localized: "Transfers are matched up to 4 days apart.")
                : String(localized: "Entries are matched up to 3 days apart.")
            lines.append(gap + " " + limit)
        }
        if model.canMove(row), let wallet = names.wallet(existing.walletId) {
            lines.append(String(localized: "It was found in \(wallet), ticked under Duplicates also in."))
        }
        if model.matchPredatesStart(row) {
            lines.append(String(localized: "It is dated before the start day, but close enough to be one of the file’s first rows."))
        }
        if model.importsByDefault(row) {
            lines.append(String(localized: "The row is near the file’s first or last day and the match already stands for a row of another statement: it is more likely that row’s neighbour."))
        }
        if model.mayReplace(row) {
            lines.append(String(localized: "It is not certain that it is the other side. If it is, choose Replace, or the money is counted twice."))
        }
        return lines
    }

    /// A new row: half of a move the file holds whole, or one nothing in the
    /// wallets searched stands for.
    private static func unmatched(_ row: StatementRow, in model: StatementImportModel) -> String {
        if let line = row.pairedLine {
            return String(localized: "The file holds both halves of this move between your accounts, the other on line \(Int(line)): they become one transfer.")
        }
        let names = model.store.names
        let transfer = row.kind == .transferWallet
        let also = model.counterWallets.filter { model.isAlsoChecked($0.id) }.map(\.name)
        let own = names.wallet(row.walletId ?? model.walletId)
        let other = transfer ? names.wallet(row.counterWalletId) : nil
        var searched: [String] = []
        for name in [own, other].compactMap(\.self) + also where !searched.contains(name) { searched.append(name) }
        let wallets = searched.formatted(.list(type: .and))
        return transfer
            ? String(localized: "Nothing in \(wallets) may stand for this transfer: same amount, same way, at most 4 days apart, and not already taken by another row.")
            : String(localized: "Nothing in \(wallets) may stand for this row: same amount, same way, at most 3 days apart, and not already taken by another row.")
    }

    private static func whySkipped(_ code: String, reason: String, row: StatementRow) -> String {
        switch code {
        case "needs_wallet":
            String(localized: "It is a transfer whose other wallet is not chosen, or cannot be used. Pick it in the Category column, or change the row’s kind.")
        case "skipped_by_you": leftOutByYou
        case "before_start": String(localized: "Rows dated before the start day are left out.")
        case "skipped_account": String(localized: "Its account is left out on the Columns page.")
        case "skipped_status": String(localized: "Its status is one of those to skip on the Columns page.")
        case "skipped_by_rule": String(localized: "The rules of the Columns page say to skip rows like this one.")
        case "zero_amount": String(localized: "Its amount is zero, so it moves no money.")
        case "internal_transfer":
            String(localized: "It is a move between two accounts that go to the same wallet, where it changes nothing.")
        case "transfer_pair":
            String(localized: "The file holds both halves of this move between your accounts. The other half’s line writes the transfer for both.")
        default: reason
        }
    }

    private static func whyInvalid(_ code: String, in model: StatementImportModel) -> String {
        switch code {
        case "invalid_row": String(localized: "It does not have the same columns as the file’s header.")
        case "invalid_date": String(localized: "Its date does not read in the format chosen on the Columns page.")
        case "invalid_amount" where model.mapping.splitsAmount:
            String(localized: "Its amount does not read: check the money out and money in columns and the decimal comma on the Columns page. A row holds an amount in one of the two, with the other empty or zero.")
        case "invalid_amount":
            String(localized: "Its amount does not read: check the amount column and the decimal comma on the Columns page.")
        case "currency_mismatch": String(localized: "It is in a currency other than the vault’s.")
        default: ""
        }
    }

    private static var leftOutByYou: String {
        String(localized: "You left it out: nothing is written for it, and the next import of the file shows it again.")
    }

    /// The text of the description rule that says what the row is.
    private static func decidingRule(of row: StatementRow, in model: StatementImportModel) -> String? {
        guard let index = row.descriptionRule.map(Int.init), model.mapping.descriptionRules.indices.contains(index) else {
            return nil
        }
        return model.mapping.descriptionRules[index].contains
    }
}

/// The "?" beside a row's status, which opens the reasons under it.
struct StatementWhyButton: View {
    let model: StatementImportModel
    let row: StatementRow
    /// The row's status as its tag says it.
    let status: String

    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(isOpen ? Ink.text : Ink.text3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Why?"))
        .accessibilityLabel(String(localized: "Why “\(status)”?"))
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: status)
                ForEach(Array(StatementText.why(row, in: model).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line)
                        .font(Face.ui(12))
                        .foregroundStyle(Ink.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 320, alignment: .leading)
            .padding(14)
            .background(Ink.card)
            .preferredColorScheme(.dark)
        }
    }
}
