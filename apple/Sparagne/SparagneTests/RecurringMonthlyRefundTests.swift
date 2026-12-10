import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The monthly figures with refund and transfer templates among the others.
struct RecurringMonthlyRefundTests {
    private static let templates = [
        RecurringFixture.template(amount: 100_000),
        RecurringFixture.template(kind: .refund, amount: 30_000),
        RecurringFixture.template(kind: .income, amount: 200_000),
        RecurringFixture.template(
            kind: .transferWallet, amount: 50_000, walletId: "wallet-conto", toWalletId: "wallet-risparmio"
        ),
    ]

    @Test("A refund template comes off the monthly expenses and a transfer is in neither figure")
    func totals() {
        let totals = RecurringMonthly.totals(Self.templates)
        #expect(totals.expenses == 70_000)
        #expect(totals.income == 200_000)
    }

    @Test("A paused or archived refund counts for nothing, like any template")
    func pausedRefund() {
        let templates = [
            RecurringFixture.template(amount: 100_000),
            RecurringFixture.template(kind: .refund, amount: 30_000, enabled: false),
            RecurringFixture.template(kind: .refund, amount: 30_000, archived: true),
        ]
        #expect(RecurringMonthly.totals(templates).expenses == 100_000)
    }

    @Test("The fixed costs are net of refunds, and say nothing once the refunds cancel them")
    func fixedCosts() throws {
        let year = YearSummary.build(
            year: 2026,
            upTo: MonthKey(year: 2026, month: 4),
            rows: [BucketPersonTotals(bucket: 1, person: "matteo", income: 400_000, opening: 0, expense: 0)],
            today: MonthKey(year: 2026, month: 4)
        )
        let costs = try #require(FixedCosts.build(templates: Self.templates, year: year))
        #expect(costs.monthly == 70_000)

        let cancelled = [
            RecurringFixture.template(amount: 30_000),
            RecurringFixture.template(kind: .refund, amount: 30_000),
        ]
        #expect(FixedCosts.build(templates: cancelled, year: year) == nil)
    }
}
