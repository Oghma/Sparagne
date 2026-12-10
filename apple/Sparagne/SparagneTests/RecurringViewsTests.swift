import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// How the Ricorrenze views write refunds and transfers.
struct RecurringViewsTests {
    private func template(_ kind: TransactionKind, amount: Int64 = 12_000) -> RecurringView {
        RecurringFixture.template(kind: kind, amount: amount)
    }

    @Test("A refund reads like an income: a plus and the green; a transfer is bare and quiet")
    func amountText() {
        #expect(RecurringAmount.text(template(.expense)) == LedgerMoney.bare(12_000))
        #expect(RecurringAmount.text(template(.income)) == "+" + LedgerMoney.bare(12_000))
        #expect(RecurringAmount.text(template(.refund)) == "+" + LedgerMoney.bare(12_000))
        #expect(RecurringAmount.text(template(.transferWallet)) == LedgerMoney.bare(12_000))
        #expect(RecurringAmount.signed(template(.refund)).hasPrefix("+"))
        #expect(RecurringAmount.signed(template(.expense)).hasPrefix("\u{2212}"))
        #expect(RecurringAmount.signed(template(.transferWallet)) == LedgerMoney.bare(12_000))
        #expect(RecurringAmount.color(template(.refund)) == RecurringAmount.color(template(.income)))
        #expect(RecurringAmount.color(template(.transferWallet)) != RecurringAmount.color(template(.expense)))
    }

    @Test("A payer whose part is zero reads «0 per ora» whatever its template amount; the others keep theirs")
    func idlePayerAmount() {
        let payer = template(.expense, amount: 22_020)
        #expect(RecurringAmount.text(payer, idle: [payer.id]) == RecurringAmount.zeroForNow)
        #expect(RecurringAmount.text(payer, idle: [payer.id]) != RecurringAmount.text(payer))
        #expect(RecurringAmount.text(payer, idle: []) == LedgerMoney.bare(22_020))
        #expect(RecurringAmount.text(payer, idle: ["someone-else"]) == LedgerMoney.bare(22_020))
        #expect(!RecurringAmount.zeroForNowHelp.isEmpty)
    }

    @Test("A due period shows the part it records, not the template's amount")
    func dueAmountIsThePeriods() {
        #expect(RecurringAmount.text(template(.expense), amount: 22_020) == LedgerMoney.bare(22_020))
        #expect(RecurringAmount.text(template(.refund), amount: 5_000) == "+" + LedgerMoney.bare(5_000))
    }

    @Test("The Spese fisse tooltip says what the figure counts")
    func fixedCostsHelp() {
        #expect(SummaryText.fixedCostsHelp(person: nil) != SummaryText.fixedCostsHelp(person: "elisa"))
    }
}
