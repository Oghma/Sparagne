import SwiftUI

/// "Per persona": income, expenses, savings, rate and growth of the year so
/// far, one column per person. Not drawn with one person, nor under the
/// PERSONA filter (`SummaryView`).
///
/// The figures are the table's: expenses are USCITE, every envelope's, so
/// a person's column and the month table never disagree.
struct PersonYearCard: View {
    let year: YearSummary

    private static var labelWidth: CGFloat { Metrics.scaled(92) }
    private static var figureWidth: CGFloat { Metrics.scaled(92) }

    /// One line of the card: its name, and how one person's figure is
    /// written and tinted.
    private struct Line: Identifiable {
        let id: String
        let name: String
        let text: (PersonYear) -> String
        let tint: (PersonYear) -> Color
        /// What VoiceOver reads for one person: an amount with its symbol.
        let spoken: (PersonYear) -> String
        /// What the figure is, when its name does not say it.
        var help: String?
    }

    private var lines: [Line] {
        [
            Line(
                id: "income", name: String(localized: "Income"),
                text: { LedgerMoney.bare($0.income) }, tint: { _ in Ink.text },
                spoken: { LedgerMoney.amount($0.income) }
            ),
            Line(
                id: "expenses", name: String(localized: "Expenses"),
                text: { LedgerMoney.bare($0.expenses) }, tint: { _ in Ink.text },
                spoken: { LedgerMoney.amount($0.expenses) }
            ),
            // Tinted as the savings card is: the one verdict of the card.
            Line(
                id: "savings", name: String(localized: "Savings"),
                text: { LedgerMoney.bare($0.savings) }, tint: { $0.savings >= 0 ? Ink.positive : Ink.negative },
                spoken: { LedgerMoney.amount($0.savings) },
                help: ControlHint.savings
            ),
            Line(
                id: "rate", name: String(localized: "Rate"),
                text: { LedgerMoney.savingsRate($0.savings, of: $0.income) ?? TransactionRow.placeholder },
                tint: { $0.income > 0 ? Ink.text2 : Ink.text3 },
                spoken: { LedgerMoney.savingsRate($0.savings, of: $0.income) ?? TransactionRow.placeholder },
                help: ControlHint.savingsRate
            ),
            Line(
                id: "growth", name: String(localized: "Growth"),
                text: { SummaryText.signed(LedgerMoney.bare($0.growth), positive: $0.growth >= 0) },
                tint: { _ in Ink.text },
                spoken: { SummaryText.signed(LedgerMoney.amount($0.growth), positive: $0.growth >= 0) },
                help: String(localized: "How much their part of the total has changed since the start of the year")
            ),
        ]
    }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: String(localized: "By person"), tint: Ink.text2)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    header
                    ForEach(lines) { line in
                        row(line)
                    }
                }
            }
            // As tall as the envelope table beside it, so the two cards end
            // on the same line.
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var header: some View {
        SetupHeaderRow {
            Text(verbatim: "")
                .frame(width: Self.labelWidth, alignment: .leading)
                .padding(.horizontal, Metrics.cellPad)
            ForEach(year.personFigures, id: \.person) { figures in
                Text(figures.person)
                    .tableCell(minWidth: Self.figureWidth, alignment: .trailing)
            }
        }
        .accessibilityHidden(true)
    }

    private func row(_ line: Line) -> some View {
        HStack(spacing: 0) {
            Text(line.name)
                .foregroundStyle(Ink.text2)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .leading)
                .padding(.horizontal, Metrics.cellPad)
            ForEach(year.personFigures, id: \.person) { figures in
                Text(line.text(figures))
                    .foregroundStyle(line.tint(figures))
                    .tableCell(minWidth: Self.figureWidth, alignment: .trailing)
            }
        }
        .font(Face.row)
        .frame(height: Metrics.rowHeight)
        .overlay(alignment: .bottom) {
            if line.id != lines.last?.id {
                Rectangle().fill(Ink.rowLine).frame(height: 1)
            }
        }
        // One row, one stop: "Income, elisa €9,200.00, matteo €7,400.00".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            AccessibilityText.monthRow(
                month: line.name,
                figures: year.personFigures.map { ($0.person, line.spoken($0)) }
            )
        )
        .explained(ifAny: line.help)
    }
}
