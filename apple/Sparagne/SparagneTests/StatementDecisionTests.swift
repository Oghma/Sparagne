import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Which rows the review opens on, the counts of the others, and the words
/// that say why a row is what it is. Over an in-memory core and synthetic
/// statements.
struct StatementDecisionTests {
    /// Vault `Main` with `Card`, where the quick-add lines `typed` go, and
    /// `Bank`.
    private static func vault(typed: [String] = []) async throws -> (store: AppStore, card: Uuid, bank: Uuid) {
        let store = try await StatementFixture.vault(typed: typed, wallets: ["Bank": 100_000])
        return (store, try StatementFixture.wallet("Card", in: store), try StatementFixture.wallet("Bank", in: store))
    }

    @Test("The review opens on the rows that need a decision, counts the others and shows them all on demand")
    func opensOnDecisions() async throws {
        let (store, card, _) = try await Self.vault()
        let model = try await StatementFixture.cardModel(store, wallet: card)

        // The top-up waits for its wallet; three spends are new, none with
        // a category; the pending one is skipped.
        #expect(!model.showsEveryRow)
        #expect(model.reviewRows.map(\.line) == [4])
        #expect(model.reviewSplit == .init(toDecide: 1, ready: 3, uncategorized: 3, leftOut: 1))

        model.setCategory("Trasporti", for: 3)
        model.setIncluded(false, line: 5)
        #expect(model.reviewSplit == .init(toDecide: 1, ready: 2, uncategorized: 1, leftOut: 2))

        model.showsEveryRow = true
        #expect(model.reviewRows.map(\.line) == [2, 3, 4, 5, 6])

        // Another file starts folded again.
        await model.load(data: Data(StatementFixture.card.utf8), fileName: "card.csv")
        #expect(!model.showsEveryRow)
    }

    @Test("A row settled in the review stays listed, whatever its new kind makes of it, and so does one a rule was made from")
    func settledRowsStay() async throws {
        let (store, card, bank) = try await Self.vault()
        let model = try await StatementFixture.cardModel(store, wallet: card)

        model.setAction(.transferIn(fromWalletId: bank), for: try StatementFixture.row(model, line: 4))
        await model.refreshPreview()
        #expect(try StatementFixture.row(model, line: 4).status == .new)
        #expect(model.reviewRows.map(\.line) == [4])

        model.makeRule(from: try StatementFixture.row(model, line: 4))
        await model.refreshPreview()
        #expect(model.editedActions.isEmpty)
        #expect(model.reviewRows.map(\.line) == [4])
    }

    @Test("A matched row and an unreadable one need a decision; one already imported or half of a paired move does not")
    func whichRowsNeedOne() async throws {
        let (store, card, _) = try await Self.vault(typed: ["-14.75 green grocer #Spesa 2026-09-11"])
        let model = try await StatementFixture.cardModel(store, wallet: card)
        let grocer = try StatementFixture.row(model, line: 5)
        #expect(grocer.status == .possibleDuplicate)
        #expect(model.needsDecision(grocer))

        var row = try StatementFixture.row(model, line: 2)
        #expect(!model.needsDecision(row))
        // Imported beside its match by default: still the user's to check.
        var beside = row
        beside.existing = grocer.existing
        #expect(model.needsDecision(beside))
        row.status = .invalid(code: "invalid_amount", message: "")
        #expect(model.needsDecision(row))
        row.status = .alreadyImported
        #expect(!model.needsDecision(row))
        row.status = .skipped(code: "skipped_status", reason: "")
        #expect(!model.needsDecision(row))

        row.status = .new
        row.transferLeg = true
        #expect(model.needsDecision(row))
        row.pairedLine = 3
        #expect(!model.needsDecision(row))
    }

    // MARK: - Wallets advised

    @Test("Ticking the wallets advised, as the question before the import offers, matches their entries and leaves nothing to ask")
    func tickLookalikes() async throws {
        let (store, card, bank) = try await Self.vault()
        await store.submit(quickAdd: "-14.75 green grocer #Spesa @bank 2026-09-11")
        let model = try await StatementFixture.cardModel(store, wallet: card)
        #expect(!model.lookalikes.isEmpty)

        model.tickLookalikes()
        #expect(model.isAlsoChecked(bank))
        #expect(model.lookalikes.isEmpty)
        await model.refreshPreview()
        #expect(model.reviewRows.map(\.line) == [4, 5])
    }

    // MARK: - Why

    @Test("A matched row says what it matched, how far apart and what becomes of it; a new one where nothing was found")
    func whyMatchedOrNew() async throws {
        let (store, card, bank) = try await Self.vault(typed: ["-14.75 green grocer #Spesa 2026-09-12"])
        let model = try await StatementFixture.cardModel(store, wallet: card)
        let grocer = try StatementFixture.row(model, line: 5)
        let existing = try #require(grocer.existing)

        let reasons = StatementText.why(grocer, in: model)
        #expect(reasons.contains(StatementText.existing(existing, names: store.names)))
        #expect(reasons.contains { $0.contains(String(localized: "The two are dated \(1) days apart.")) })
        #expect(reasons.last == StatementText.matchChoiceDetail(.skip))

        // Left out, what would have become of the match no longer matters.
        model.setIncluded(false, line: 5)
        #expect(!StatementText.why(grocer, in: model).contains(StatementText.matchChoiceDetail(.skip)))

        // A new row names every wallet searched.
        model.setAlsoChecked(true, wallet: bank)
        let new = StatementText.why(try StatementFixture.row(model, line: 2), in: model)
        #expect(new.count == 1)
        #expect(new.first?.contains("Card") == true)
        #expect(new.first?.contains("Bank") == true)
    }

    @Test("Every status has a reason to give, and the days apart are those of the calendar dates")
    func whyEveryStatus() async throws {
        let (store, card, _) = try await Self.vault()
        let model = try await StatementFixture.cardModel(store, wallet: card)
        var row = try StatementFixture.row(model, line: 2)
        let skipped = [
            "skipped_by_rule", "skipped_status", "needs_wallet", "zero_amount", "skipped_by_you", "before_start",
            "skipped_account", "internal_transfer", "transfer_pair",
        ].map { StatementRowStatus.skipped(code: $0, reason: "") }
        let invalid = ["invalid_row", "invalid_date", "invalid_amount", "currency_mismatch"]
            .map { StatementRowStatus.invalid(code: $0, message: "") }
        var reasons: Set<String> = []
        for status in [.new, .alreadyImported] + skipped + invalid {
            row.status = status
            let why = StatementText.why(row, in: model)
            #expect(why.count == 1 && why.first?.isEmpty == false, "\(status)")
            reasons.formUnion(why)
        }
        #expect(reasons.count == 2 + skipped.count + invalid.count)

        #expect(StatementText.daysApart("2026-09-16T23:30:00+02:00", "2026-09-17T00:10:00+02:00") == 1)
        #expect(StatementText.daysApart("2026-09-16T23:30:00+02:00", "2026-09-16T00:10:00Z") == 0)
    }
}
