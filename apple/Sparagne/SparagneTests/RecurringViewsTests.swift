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

    @Test("A due period shows the part it records, not the template's amount")
    func dueAmountIsThePeriods() {
        #expect(RecurringAmount.text(template(.expense), amount: 22_020) == LedgerMoney.bare(22_020))
        #expect(RecurringAmount.text(template(.refund), amount: 5_000) == "+" + LedgerMoney.bare(5_000))
    }

    @Test("The kinds a template can change into are the three others")
    func kindTargets() {
        for kind in RecurringKinds.all {
            let targets = RecurringKinds.targets(from: kind)
            #expect(targets.count == 3)
            #expect(!targets.contains(kind))
        }
        #expect(!RecurringKinds.all.contains(.transferFlow))
    }

    @Test("A transfer draft needs two different wallets; an entry needs none")
    func draftIsFilledIn() {
        let currency = Currency.eur
        let a: Uuid = "wallet-a"
        let b: Uuid = "wallet-b"
        var draft = RecurringDraft(today: "2026-12-10")
        draft.amountText = "10,00"
        #expect(draft.isFilledIn(currency: currency))
        draft.kind = .refund
        #expect(draft.isFilledIn(currency: currency))
        draft.kind = .transferWallet
        #expect(!draft.isFilledIn(currency: currency))
        draft.walletId = a
        draft.toWalletId = a
        #expect(!draft.isFilledIn(currency: currency))
        draft.toWalletId = b
        #expect(draft.isFilledIn(currency: currency))
        draft.amountText = "0"
        #expect(!draft.isFilledIn(currency: currency))
    }

    @Test("The Spese fisse tooltip says what the figure counts")
    func fixedCostsHelp() {
        #expect(SummaryText.fixedCostsHelp(person: nil) != SummaryText.fixedCostsHelp(person: "elisa"))
    }
}
