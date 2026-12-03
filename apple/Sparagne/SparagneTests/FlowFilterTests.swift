import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The Mastro's flow filter (`AppStore.flowFilter`) and the RIEPILOGO's way
/// into a list of the Mastro (`openLedger`).
struct FlowFilterTests {
    /// `TestStore.household` on the Mastro, with the flow `Viaggi` beside
    /// Cash: `treno` 20.00 spent on it, 10.00 moved in from Cash and 5.00
    /// moved back out, transfers hidden.
    private static func household() async throws -> (store: AppStore, cash: FlowView, viaggi: FlowView) {
        let (store, cash) = try await TestStore.household()
        store.tab = .ledger
        await store.createEnvelope(name: "Viaggi", mode: .unlimited, allowNegative: true, openingAllocation: 0)
        let viaggi = try TestStore.flow("Viaggi", in: store)
        await store.addRow(day: Date(), flowId: viaggi.id, category: "Trasporti", note: "treno", amount: 2_000)
        #expect(await store.submit(quickAdd: "tf> 10.00 >cash >viaggi"))
        #expect(await store.submit(quickAdd: "tf> 5.00 >viaggi >cash"))
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(!store.showTransfers)
        return (store, cash, viaggi)
    }

    private static func notes(_ store: AppStore) -> [String] {
        store.rows.filter { !$0.isTransfer }.map(\.note)
    }

    @Test("A flow picked lists only its rows, with the moves in and out of it in either direction")
    func listsTheFlowAndItsMoves() async throws {
        let (store, cash, viaggi) = try await Self.household()
        #expect(Self.notes(store) == ["Mutuo", "Coop", "Treno"])
        #expect(!store.rows.contains { $0.isTransfer })

        store.flowFilter = viaggi.id
        await store.settle()
        #expect(Self.notes(store) == ["Treno"])
        let moves = store.rows.filter(\.isTransfer)
        #expect(moves.count == 2)
        #expect(Set(moves.compactMap(\.fromId)) == [cash.id, viaggi.id])

        // No income on Viaggi: ENTRATE still shows both of its moves.
        store.direction = .income
        await store.settle()
        #expect(Self.notes(store).isEmpty)
        #expect(store.rows.filter(\.isTransfer).count == 2)

        store.direction = .expenses
        store.flowFilter = cash.id
        await store.settle()
        #expect(Self.notes(store) == ["Mutuo", "Coop"])
        #expect(store.rows.filter(\.isTransfer).count == 2)

        store.flowFilter = nil
        await store.settle()
        #expect(Self.notes(store) == ["Mutuo", "Coop", "Treno"])
        #expect(!store.rows.contains { $0.isTransfer })
    }

    @Test("The new line starts on the flow picked, and goes back to the sticky one without the filter")
    func newLineDefaultsToTheFlow() async throws {
        let (store, cash, viaggi) = try await Self.household()
        // Treno was the last row written: Viaggi is the sticky flow.
        #expect(store.defaultFlowId == viaggi.id)

        store.flowFilter = cash.id
        await store.settle()
        #expect(store.ledgerEditor.newLine.flowId == cash.id)
        await store.addRow(day: Date(), flowId: store.ledgerEditor.newLine.flowId, category: "Spesa", note: "pane", amount: 300)
        #expect(Self.notes(store) == ["Mutuo", "Coop", "Pane"])

        store.flowFilter = nil
        await store.settle()
        #expect(store.ledgerEditor.newLine.flowId == store.defaultFlowId)
    }

    @Test("Another vault starts on every flow")
    func vaultSwitchClears() async throws {
        let (store, _, viaggi) = try await Self.household()
        let casa = try #require(store.currentVault)
        store.flowFilter = viaggi.id
        await store.settle()

        await store.createVault(name: "Ufficio", walletName: "Cassa", openingBalance: 0)
        await store.settle()
        #expect(store.currentVault?.id != casa.id)
        #expect(store.flowFilter == nil)

        await store.select(casa)
        await store.settle()
        #expect(store.flowFilter == nil)
        #expect(Self.notes(store) == ["Mutuo", "Coop", "Treno"])
    }

    @Test("A flow archived elsewhere drops out of the filter without ending the cell being typed into")
    func staleFlowIsCleared() async throws {
        let (store, _) = try await TestStore.household()
        store.tab = .ledger
        let vault = try #require(store.currentVault)
        await store.createEnvelope(name: "Vuota", mode: .unlimited, allowNegative: false, openingAllocation: 0)
        let empty = try TestStore.flow("Vuota", in: store)
        store.flowFilter = empty.id
        await store.settle()
        #expect(store.rows.isEmpty)

        let editor = store.ledgerEditor
        editor.select(CellFocus(row: nil, field: .note))
        editor.type("pane")
        editor.select(CellFocus(row: nil, field: .amount))
        editor.type("2")

        // Archived on another device, then a sync's reload.
        try await store.core.execute(vaultId: vault.id, .archiveFlow(flowId: empty.id))
        await store.reload()
        await store.settle()
        #expect(store.flowFilter == nil)
        #expect(Self.notes(store) == ["Mutuo", "Coop"])
        #expect(editor.cursor == CellFocus(row: nil, field: .amount))
        #expect(editor.isEditing)
        #expect(editor.text == "2")
        #expect(editor.newLine.note == "pane")
    }

    @Test("A reveal drops the flow filter, so a row on another flow is found and selected")
    func revealClearsTheFilter() async throws {
        let (store, _, viaggi) = try await Self.household()
        let coop = try #require(store.transactions.first { $0.note == "Coop" })
        store.flowFilter = viaggi.id
        await store.settle()
        #expect(!store.rows.contains { $0.id == coop.id })

        store.reveal(transactionId: coop.id, occurredAt: coop.occurredAt)
        #expect(store.flowFilter == nil)
        await store.settle()
        #expect(store.rows.contains { $0.id == coop.id })
        #expect(store.selection.contains(coop.id))
    }

    @Test("openLedger sets the month, the direction and the flow, clears the search, and PERSONA when asked")
    func openLedgerSetsTheList() async throws {
        let (store, _, viaggi) = try await Self.household()
        let current = store.month
        store.tab = .summary
        store.person = "matteo"
        store.month = current.adding(months: -1)
        store.searchText = "coop"
        await store.settle()

        store.openLedger(month: current, direction: .expenses, flow: viaggi.id)
        #expect(store.tab == .ledger)
        #expect(store.month == current)
        #expect(store.direction == .expenses)
        #expect(store.flowFilter == viaggi.id)
        #expect(store.searchText.isEmpty)
        #expect(store.person == "matteo")
        #expect(store.revealedRow == nil)
        await store.settle()
        #expect(Self.notes(store) == ["Treno"])

        store.openLedger(month: current, direction: .income, clearPerson: true)
        #expect(store.person == nil)
        #expect(store.flowFilter == nil)
        await store.settle()
        // The wallet's opening, an income on Unallocated; no transfers.
        #expect(!store.rows.isEmpty)
        #expect(store.rows.allSatisfy { $0.kind == .income })
    }

    @Test("openLedger on the list already on screen, only searched, brings the whole list back")
    func openLedgerAfterASearch() async throws {
        let (store, _, _) = try await Self.household()
        store.searchText = "coop"
        await store.reload()
        #expect(Self.notes(store) == ["Coop"])

        store.openLedger(month: store.month, direction: .expenses)
        await store.settle()
        #expect(Self.notes(store) == ["Mutuo", "Coop", "Treno"])
    }
}
