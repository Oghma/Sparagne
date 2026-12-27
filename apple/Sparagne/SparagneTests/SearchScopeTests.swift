import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The Mastro's search over a year and over the whole vault
/// (`AppStore+Search.swift`), against the in-memory core.
struct SearchScopeTests {
    private static let june = MonthKey(year: 2026, month: 6)

    private static func day(_ text: NaiveDate) throws -> Date { try TestDay.local(text) }

    /// Vault `Casa`, the Mastro on June 2026 in USCITE, and `coop` in
    /// December 2025, March 2026 and twice in June 2026, with a `pizza` in March.
    private static func ledger() async throws -> AppStore {
        let store = try await TestStore.make()
        store.tab = .ledger
        store.month = Self.june
        await store.settle()
        for (day, note) in [
            ("2025-12-10", "coop"), ("2026-03-05", "coop"), ("2026-03-06", "pizza"),
            ("2026-06-01", "coop"), ("2026-06-20", "coop"),
        ] {
            await store.addRow(day: try Self.day(day), flowId: nil, category: "Spesa", note: note, amount: 100)
        }
        #expect(store.presentedError == nil)
        return store
    }

    private static func search(_ text: String, _ scope: SearchScope, in store: AppStore) async {
        store.searchText = text
        store.searchScope = scope
        await store.reload()
        await store.settle()
    }

    private static func days(_ store: AppStore) -> [NaiveDate] {
        store.searchRows.map { CoreDate.day($0.occurredAt) }
    }

    @Test("The month narrows the grid; the year and the whole vault list what they find, newest first")
    func scopes() async throws {
        let store = try await Self.ledger()
        await Self.search("coop", .month, in: store)
        #expect(!store.showsSearchResults)
        #expect(store.searchResults == nil)
        #expect(store.rows.count == 2)

        await Self.search("coop", .year, in: store)
        #expect(store.showsSearchResults)
        #expect(Self.days(store) == ["2026-06-20", "2026-06-01", "2026-03-05"])

        await Self.search("coop", .all, in: store)
        #expect(Self.days(store) == ["2026-06-20", "2026-06-01", "2026-03-05", "2025-12-10"])
        #expect(SearchMonth.groups(store.searchRows).map(\.month) == [
            Self.june, MonthKey(year: 2026, month: 3), MonthKey(year: 2025, month: 12),
        ])
        #expect(SearchMonth.groups(store.searchRows).flatMap(\.lines).map(\.index) == [0, 1, 2, 3])

        // Nothing searched, whatever the scope: the grid.
        await Self.search("  ", .all, in: store)
        #expect(!store.showsSearchResults)
        #expect(store.rows.count == 2)
    }

    @Test("The filters over the grid hold: the direction, and the deleted rows only when shown")
    func filters() async throws {
        let store = try await Self.ledger()
        await Self.search("coop", .all, in: store)
        store.direction = .income
        await store.settle()
        #expect(store.searchResults?.rows.isEmpty == true)
        store.direction = .expenses
        await store.settle()

        let march = try #require(store.searchRows.first { CoreDate.day($0.occurredAt) == "2026-03-05" })
        let vault = try #require(store.currentVault)
        #expect(await store.apply([.voidTransaction(transactionId: march.id)], in: vault.id))
        #expect(store.searchRows.count == 3)
        store.showVoided = true
        await store.settle()
        #expect(store.searchRows.count == 4)
        #expect(store.searchRows.first { $0.id == march.id }?.voided == true)
    }

    @Test("A click on a result goes to its month with nothing searched, the row selected")
    func opensAResult() async throws {
        let store = try await Self.ledger()
        await Self.search("coop", .all, in: store)
        let old = try #require(store.searchRows.last)

        store.openSearchResult(old)
        // The results hold the screen until the month is there.
        #expect(store.showsSearchResults)
        await store.settle()
        #expect(!store.showsSearchResults)
        #expect(store.month == MonthKey(year: 2025, month: 12))
        #expect(store.searchText.isEmpty)
        #expect(store.rows.contains { $0.id == old.id })
        #expect(store.selection.ids == [old.id])
        #expect(store.presentedError == nil)
    }

    @Test("A result of the month on screen brings the whole month back")
    func opensAResultOfThisMonth() async throws {
        let store = try await Self.ledger()
        await store.addRow(day: try Self.day("2026-06-10"), flowId: nil, category: "Spesa", note: "pane", amount: 100)
        await Self.search("coop", .year, in: store)
        let first = try #require(store.searchRows.first)

        store.openSearchResult(first)
        await store.settle()
        #expect(!store.showsSearchResults)
        #expect(store.month == Self.june)
        #expect(store.rows.count == 3)
        #expect(store.selection.ids == [first.id])
    }

    @Test("Switching vault drops what was found in the one left")
    func switchingVault() async throws {
        let store = try await Self.ledger()
        await Self.search("coop", .all, in: store)
        await store.createVault(name: "Mare", walletName: "Cassa", openingBalance: 0)
        #expect(store.searchRows.isEmpty)
    }
}
