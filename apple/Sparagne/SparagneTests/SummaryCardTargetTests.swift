import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Where the RIEPILOGO's clickable cards lead.
struct SummaryCardTargetTests {
    private func card(income: Int64, expense: Int64) -> FlowCard {
        FlowCard(id: Uuid(), name: "Viaggi", balance: 0, monthIncome: income, monthExpense: expense, gauge: nil)
    }

    private let month = MonthKey(year: 2026, month: 10)

    @Test("A flow card opens expenses, income only when the month has income and no expense")
    func flowDirection() {
        for (income, expense, direction) in [
            (0, 0, LedgerDirection.expenses), (500, 0, .income), (0, 300, .expenses), (500, 300, .expenses),
        ] as [(Int64, Int64, LedgerDirection)] {
            let flow = card(income: income, expense: expense)
            #expect(SummaryCardTarget.flow(flow, month: month)
                == .ledger(month: month, direction: direction, flow: flow.id, clearPerson: true))
        }
    }

    @Test("The month's income and expense cards keep PERSONA and filter no flow")
    func monthCards() {
        #expect(SummaryCardTarget.income(month: month)
            == .ledger(month: month, direction: .income, flow: nil, clearPerson: false))
        #expect(SummaryCardTarget.expenses(month: month)
            == .ledger(month: month, direction: .expenses, flow: nil, clearPerson: false))
        #expect(SummaryCardTarget.fixedCosts == .recurring)
    }

    @Test("Opening a target moves the store to the Mastro or to the Ricorrenze")
    func opensInTheStore() async throws {
        let (store, _) = try await TestStore.household()
        store.tab = .summary
        store.person = "matteo"
        let target = month.adding(months: -1)

        SummaryCardTarget.expenses(month: target).open(in: store)
        #expect(store.tab == .ledger)
        #expect(store.month == target)
        #expect(store.direction == .expenses)
        #expect(store.flowFilter == nil)
        #expect(store.person == "matteo")

        let viaggi = card(income: 0, expense: 100)
        store.tab = .summary
        SummaryCardTarget.flow(viaggi, month: target).open(in: store)
        #expect(store.tab == .ledger)
        #expect(store.flowFilter == viaggi.id)
        #expect(store.person == nil)

        SummaryCardTarget.fixedCosts.open(in: store)
        #expect(store.tab == .recurring)
        await store.settle()
    }
}
