import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The note after a restored row a loan had counted as an installment
/// (`RestoredInstallment.swift`), against the in-memory core.
struct RestoredInstallmentTests {
    /// The loan «Cucina» paid by the template «Cucina», one installment due
    /// and recorded, the deleted rows shown; with the recorded row.
    private static func recorded() async throws -> (store: AppStore, manager: UndoManager, row: TransactionView) {
        let store = try await TestStore.make(undoWindow: .seconds(60))
        store.showVoided = true
        let start = try TestDay.fromToday(0)
        let day = try #require(NaiveDay.components(start)).day
        let template = try #require(await store.createRecurring(
            kind: .expense,
            amount: 20_000,
            walletId: nil,
            flowId: nil,
            category: "Prestito",
            note: "Cucina",
            schedule: Schedule(frequency: .monthly(day: UInt8(day)), interval: 1, startDate: start, endDate: nil),
            owner: "matteo"
        ))
        let terms = LoanTerms(
            principal: 1_000_000, annualRatePpm: 75_000, months: 60, firstDue: start,
            installment: .computed, upfrontFees: 0, installmentFee: 0
        )
        #expect(await store.createLoan(
            name: "Cucina", note: nil, terms: terms,
            payment: .link([LoanPayer(recurringId: template, part: .rest)])
        ))
        await store.executeRecurring(template, periodDate: start)
        await store.settle()
        #expect(store.presentedError == nil)
        let row = try #require(store.transactions.first { $0.note == "Cucina" && !$0.voided })
        return (store, try LedgerHistoryTests.attachManager(to: store), row)
    }

    private static func delete(_ id: Uuid, in store: AppStore) async {
        await store.void(transactionIds: [id])
        await store.flushPendingUndo()
        await store.settle()
    }

    private static func counted(_ store: AppStore) -> UInt32? {
        store.loanOverview.first?.payers.first?.registeredCount
    }

    @Test("A restored installment is not counted, its period does not fall due again, and the note names the loan")
    func restore() async throws {
        let (store, manager, row) = try await Self.recorded()
        #expect(Self.counted(store) == 1)
        let debt = store.loanOverview.first?.residual

        await Self.delete(row.id, in: store)
        #expect(Self.counted(store) == 0)
        // What the note says: a decided period stays decided.
        #expect(store.duePeriods.isEmpty)

        let created = try #require(await store.restoreRow(row.id))
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.counted(store) == 0)
        #expect(store.duePeriods.isEmpty)
        #expect(store.loanOverview.first?.residual == debt)
        let notice = try #require(store.restoredInstallment)
        #expect(notice.rows == [created])
        #expect(notice.loans == ["Cucina"])
        #expect(notice.text.contains("\u{00AB}Cucina\u{00BB}"))

        // Taking the restore back takes the note with it.
        manager.undo()
        await store.settle()
        #expect(store.restoredInstallment == nil)
    }

    @Test("⌘Z after the delete was written says the same, and redo takes the note away")
    func undoOfTheDelete() async throws {
        let (store, manager, row) = try await Self.recorded()
        await Self.delete(row.id, in: store)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(Self.counted(store) == 0)
        let notice = try #require(store.restoredInstallment)
        #expect(notice.loans == ["Cucina"])

        manager.redo()
        await store.settle()
        #expect(store.restoredInstallment == nil)
    }

    @Test("Another row restored in a vault with a loan has no note, whatever its category")
    func anotherRow() async throws {
        let (store, _, _) = try await Self.recorded()
        await store.addRow(day: Date(), flowId: nil, category: "Prestito", note: "coop", amount: 5_000)
        let row = try #require(store.transactions.first { $0.note == "Coop" })
        await Self.delete(row.id, in: store)

        #expect(await store.restoreRow(row.id) != nil)
        #expect(store.restoredInstallment == nil)
    }

    @Test("Closing the note closes that one only")
    func dismiss() async throws {
        let (store, _, row) = try await Self.recorded()
        await Self.delete(row.id, in: store)
        await store.restoreRow(row.id)
        let notice = try #require(store.restoredInstallment)

        store.dismissRestoredInstallment(UUID())
        #expect(store.restoredInstallment == notice)
        store.dismissRestoredInstallment(notice.id)
        #expect(store.restoredInstallment == nil)
    }
}
