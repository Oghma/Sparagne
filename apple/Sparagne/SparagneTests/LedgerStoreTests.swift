import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The ledger's own state on `AppStore`: the month window, the direction and
/// person filters, the aggregates behind the summary panel, and the writes the
/// grid makes.
struct LedgerStoreTests {
    /// `TestStore.household`, its flow `Cash`, and matteo's salary of
    /// 3,000.00 today on Cash too.
    private static func household() async throws -> (store: AppStore, envelope: FlowView) {
        let (store, envelope) = try await TestStore.household()
        store.direction = .income
        await store.settle()
        await store.addRow(day: Date(), flowId: envelope.id, category: "Stipendio", note: "stipendio", amount: 300_000)
        store.direction = .expenses
        await store.settle()
        #expect(store.presentedError == nil)
        return (store, envelope)
    }

    // MARK: - The month window

    @Test("The ledger shows one month, and stepping to an empty one empties the rows")
    func monthWindow() async throws {
        let (store, _) = try await Self.household()
        #expect(store.rows.count == 2)

        store.month = store.month.adding(months: -1)
        await store.settle()
        #expect(store.rows.isEmpty)
        #expect(store.summary?.totals.income == 0)

        store.month = store.month.adding(months: 1)
        await store.settle()
        #expect(store.rows.count == 2)
    }

    @Test("The menu and the palette step the month either way, and come back to the month of today")
    func monthSteps() async throws {
        let (store, _) = try await Self.household()
        let current = store.month

        store.stepMonth(by: -1)
        #expect(store.month == current.adding(months: -1))
        store.stepMonth(by: 13)
        #expect(store.month == current.adding(months: 12))

        let march = try #require(Calendar.current.date(from: DateComponents(year: 2025, month: 3, day: 15)))
        store.showCurrentMonth(today: march)
        #expect(store.month == MonthKey(year: 2025, month: 3))

        store.showCurrentMonth()
        await store.settle()
        #expect(store.month == current)
        #expect(store.rows.count == 2)
    }

    @Test("Nuova ricorrenza… opens the Ricorrenze tab with a request the tab takes")
    func newRecurringRequest() async throws {
        let (store, _) = try await Self.household()
        #expect(store.tab == .summary)
        #expect(!store.newRecurringRequested)

        store.requestNewRecurring()
        #expect(store.tab == .recurring)
        #expect(store.newRecurringRequested)
    }

    @Test("Rows come back oldest first, the reading order of a ledger")
    func rowsAreAscending() async throws {
        let store = try await TestStore.make(opening: 0)
        let calendar = Calendar.current
        let month = store.month
        for day in [12, 3, 27] {
            let date = try #require(calendar.date(from: DateComponents(year: month.year, month: month.month, day: day)))
            await store.addRow(day: date, flowId: nil, category: "Spesa", note: "day \(day)", amount: 1_000)
        }
        #expect(store.presentedError == nil)

        let days = store.rows.map { calendar.component(.day, from: $0.occurredAt) }
        #expect(days == [3, 12, 27])
    }

    @Test("A month longer than a page is loaded page by page, and loadAll reads every one")
    func loadAllReadsEveryPage() async throws {
        let store = try await TestStore.make()
        let vault = try #require(store.currentVault)
        // 1100 expenses of a cent each, written in one visit.
        let now = CoreDate.offset(Date())
        let entries: [Command] = (1...1100).map { index in
            .expense(Entry(amount: 1, walletId: nil, flowId: nil, category: "Spesa", note: "row \(index)", occurredAt: now))
        }
        try await store.core.executeBatch(vaultId: vault.id, entries)
        await store.reload()

        #expect(store.rows.count == Int(AppStore.pageSize))
        #expect(store.nextCursor != nil)

        await store.loadAll()

        #expect(store.presentedError == nil)
        #expect(store.nextCursor == nil)
        #expect(store.rows.count == 1100)
        #expect(Set(store.rows.map(\.id)).count == 1100)
    }

    // MARK: - Filters

    @Test("The direction switch shows expenses or income, never both")
    func directionFilter() async throws {
        let (store, _) = try await Self.household()
        #expect(store.rows.allSatisfy { $0.kind == .expense })

        store.direction = .income
        await store.settle()
        // The opening balance is income too, so both rows show.
        #expect(store.rows.count == 2)
        #expect(store.rows.allSatisfy { $0.kind == .income })
    }

    @Test("The person filter narrows the rows and the aggregates, but not the person columns")
    func personFilter() async throws {
        let (store, envelope) = try await Self.household()
        // A second author writes a row of her own.
        await store.setAuthor("elisa")
        await store.addRow(day: Date(), flowId: envelope.id, category: "Spesa", note: "verdura", amount: 2_000)
        await store.setAuthor("matteo")
        await store.reload()

        #expect(store.peopleInRows == ["elisa", "matteo"])
        #expect(store.rows.count == 3)

        store.person = "elisa"
        await store.settle()
        #expect(store.rows.count == 1)
        #expect(store.rows.first?.note == "Verdura")

        let summary = try #require(store.summary)
        // The month totals follow the filter...
        #expect(summary.totals.netExpense == 2_000)
        // ...but the matrix keeps both columns, or the panel would blank out.
        #expect(summary.people.sorted() == ["elisa", "matteo"])
        #expect(summary.totals(for: "elisa").netExpense == 2_000)
        #expect(summary.totals(for: "matteo").netExpense == 100_000)
    }

    @Test("A person who no longer appears in the vault is dropped from the filter")
    func stalePersonIsCleared() async throws {
        let (store, _) = try await Self.household()
        store.person = "nobody"
        await store.settle()
        // `nobody` never wrote anything, so reload must not leave the ledger
        // stuck on an empty month with no way back.
        #expect(store.person == nil)
    }

    // MARK: - Aggregates

    @Test("The summary describes the month the rows are in")
    func summaryMatchesTheMonth() async throws {
        let (store, envelope) = try await Self.household()
        let summary = try #require(store.summary)

        // 3000.00 salary in, 950.00 + 50.00 out: the 100.00 opening balance
        // is neither earned nor spent, so it feeds the cash fund alone.
        #expect(summary.totals.income == 300_000)
        #expect(summary.totals.netExpense == 100_000)
        #expect(summary.savings == 200_000)
        #expect(summary.netExpense(flow: envelope.id) == 100_000)

        // Heaviest category first.
        #expect(summary.categories.first?.name == "Casa")
        #expect(summary.categories.first?.netExpense == 95_000)

        // Twelve buckets ending with this month.
        #expect(summary.trailing.count == 12)
        #expect(summary.trailingMonths.last == store.month)
        #expect(summary.trailing.last?.income == 300_000)
    }

    // MARK: - Writes from the grid

    @Test("A new row lands on the sticky envelope and moves the balances")
    func newRowUsesTheStickyEnvelope() async throws {
        let (store, envelope) = try await Self.household()
        #expect(store.defaultFlowId == envelope.id)

        await store.addRow(day: Date(), flowId: nil, category: "Auto", note: "benzina", amount: 6_000)
        #expect(store.presentedError == nil)

        let row = try #require(store.rows.first { $0.note == "Benzina" })
        #expect(row.flowId == store.defaultFlowId)
        #expect(row.person == "matteo")
        #expect(store.savedAt != nil)
    }

    @Test("A duplicated refund is saved as a refund, not as an expense")
    func duplicateKeepsTheKind() async throws {
        let (store, _) = try await Self.household()
        await store.submit(quickAdd: "r 20.00 rimborso #Spesa >Cash")
        let refund = try #require(store.rows.first { $0.note == "Rimborso" })
        #expect(refund.kind == .refund)

        let copy = try #require(RowDraft.duplicate(of: refund, store: store))
        #expect(copy.kind == .refund)
        let entry = try #require(try copy.entry(store: store))
        await store.addRow(
            day: entry.day,
            flowId: entry.flowId,
            category: entry.category,
            note: entry.note,
            amount: entry.amount,
            walletId: entry.walletId,
            kind: entry.kind
        )

        #expect(store.presentedError == nil)
        let copies = store.rows.filter { $0.note == "Rimborso" }
        #expect(copies.count == 2)
        #expect(copies.allSatisfy { $0.kind == .refund })
    }

    @Test("A transfer is not copied into the new line, and ⌘D passes over it")
    func transfersAreNotDuplicated() async throws {
        let (store, _) = try await Self.household()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        await store.submit(quickAdd: "tw> 10.00 @conto @contanti")
        store.showTransfers = true
        await store.settle()
        #expect(store.presentedError == nil)

        // The transfer is the newest row of the month, so the last on screen.
        let transfer = try #require(store.rows.last)
        #expect(transfer.isTransfer)
        #expect(RowDraft.duplicate(of: transfer, store: store) == nil)
        #expect(store.lastRow?.note == "Coop")
    }

    @Test("Its menu copies a transfer at once, dated today at its time, with its ends, amount and note; ⌘Z deletes the copy")
    func duplicateTransfer() async throws {
        let (store, envelope) = try await Self.household()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let vault = try #require(store.currentVault)
        let unallocated = try TestStore.unallocated(in: store)
        // Another day of the month on screen, at half past nine.
        let calendar = Calendar.current
        let today = calendar.dateComponents([.year, .month, .day], from: Date())
        let then = try #require(calendar.date(from: DateComponents(
            year: today.year, month: today.month, day: today.day == 1 ? 2 : 1, hour: 9, minute: 30
        )))
        #expect(await store.apply(
            [.transferFlow(amount: 2_000, fromFlowId: unallocated.id, toFlowId: envelope.id, note: "giro", occurredAt: CoreDate.offset(then))],
            in: vault.id
        ))
        store.showTransfers = true
        await store.settle()
        let transfer = try #require(store.rows.first { $0.isTransfer })

        let copyId = try #require(await store.duplicateTransfer(transfer.id))
        #expect(store.presentedError == nil)
        let copy = try #require(store.rows.first { $0.id == copyId })
        #expect(copy.kind == .transferFlow)
        #expect(copy.fromId == unallocated.id && copy.toId == envelope.id)
        #expect(copy.absoluteAmount == 2_000)
        #expect(copy.note == "Giro")
        #expect(calendar.isDateInToday(copy.occurredAt))
        #expect(calendar.component(.hour, from: copy.occurredAt) == 9)
        #expect(calendar.component(.minute, from: copy.occurredAt) == 30)
        #expect(manager.undoActionName == String(localized: "Add Row"))
        // An entry has no transfer to copy.
        let coop = try #require(store.rows.first { $0.note == "Coop" })
        #expect(await store.duplicateTransfer(coop.id) == nil)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(!store.rows.contains { $0.id == copyId })
        #expect(store.rows.contains { $0.id == transfer.id })
    }

    @Test("A row typed with no amount is not a row")
    func zeroAmountIsIgnored() async throws {
        let (store, _) = try await Self.household()
        let before = store.rows.count
        await store.addRow(day: Date(), flowId: nil, category: "Auto", note: "niente", amount: 0)
        #expect(store.rows.count == before)
        #expect(store.presentedError == nil)
    }

    // MARK: - The draft behind a row being edited

    @Test("A committed row sends the cells that changed and nothing else")
    func draftPatchesOnlyWhatChanged() async throws {
        let (store, _) = try await Self.household()
        let row = try #require(store.rows.first { $0.note == "Mutuo" })

        var draft = RowDraft(row: row, store: store)
        // Untouched: the same values the cells were filled with.
        let untouched = try draft.patch(against: row, store: store)
        #expect(untouched.isEmpty)

        draft.note = "mutuo agosto"
        // An emptied amount cell is not a way to say zero, so it is left alone.
        draft.amount = "  "
        let patch = try draft.patch(against: row, store: store)

        #expect(patch.note == "mutuo agosto")
        #expect(patch.amount == nil)
        #expect(patch.category == nil)
        #expect(patch.flowId == nil)
        #expect(patch.occurredAt == nil)
    }

    @Test("IMPORTO reads an amount as the window writes it, on a stored row and on the new line")
    func draftReadsThousands() async throws {
        let (store, _) = try await Self.household()
        let row = try #require(store.rows.first { $0.note == "Coop" })
        let amounts: [(String, Int64)] = [
            ("2.448,53", 244_853), ("1.400", 140_000), ("4.250,00", 425_000), ("12,50", 1_250), ("12.50", 1_250),
        ]
        for (text, amount) in amounts {
            var draft = RowDraft(row: row, store: store)
            draft.amount = text
            #expect(try draft.patch(against: row, store: store).amount == amount, "\(text)")

            var line = RowDraft.blank(in: store)
            line.amount = text
            #expect(try line.entry(store: store)?.amount == amount, "\(text)")
        }

        var wrong = RowDraft(row: row, store: store)
        wrong.amount = "1,234"
        #expect(throws: RowDraftError.self) { try wrong.patch(against: row, store: store) }
    }

    @Test("Moving a row to another day keeps its time of day")
    func draftKeepsTheTimeOfDay() async throws {
        let (store, _) = try await Self.household()
        let row = try #require(store.rows.first { $0.note == "Coop" })
        let calendar = Calendar.current
        let moved = try #require(calendar.date(byAdding: .day, value: 1, to: row.occurredAt))

        var draft = RowDraft(row: row, store: store)
        // The DATA cell hands over a bare calendar day, at midnight.
        draft.day = try #require(calendar.date(from: calendar.dateComponents([.year, .month, .day], from: moved)))

        let patch = try draft.patch(against: row, store: store)
        // Rows entered on the same day keep their typing order, so a row must
        // not fall back to midnight when it changes day.
        #expect(patch.occurredAt == AppStore.stamp(day: draft.day, likeTimeOf: row.occurredAt))
        #expect(patch.amount == nil)
    }

    @Test("The empty line starts on the month it is shown in, with the sticky envelope")
    func blankDraftFollowsTheMonth() async throws {
        let (store, envelope) = try await Self.household()
        let calendar = Calendar.current

        // The current month: the line is ready for a row entered today.
        let today = RowDraft.blank(in: store)
        #expect(calendar.isDateInToday(today.day))
        #expect(today.flowId == envelope.id)

        // Any other month has no "today", so the line starts on its first day.
        store.month = store.month.adding(months: -3)
        await store.settle()
        let past = RowDraft.blank(in: store)
        #expect(past.day == store.month.start())
        #expect(calendar.component(.day, from: past.day) == 1)
        #expect(past.flowId == envelope.id)
    }

    // MARK: - A category suggested by the note

    @Test("The empty line shows the category its note was filed under, and saves it while the cell stays empty")
    func noteSuggestsACategory() async throws {
        let (store, _) = try await Self.household()
        #expect(await store.suggestedCategory(forNote: "ferramenta") == nil)
        let suggested = try #require(await store.suggestedCategory(forNote: "coop"))
        #expect(suggested == "Spesa")

        var draft = RowDraft.blank(in: store)
        draft.note = "coop"
        draft.amount = "4"
        draft.suggestion = NoteSuggestion(note: "coop", category: suggested)
        #expect(draft.suggestedCategory == "Spesa")
        #expect(try draft.entry(store: store)?.category == "Spesa")

        // Typed over, the cell wins.
        draft.category = "Casa"
        #expect(try draft.entry(store: store)?.category == "Casa")

        // Another note: the suggestion was about the old one.
        draft.category = ""
        draft.note = "coop e forno"
        #expect(draft.suggestedCategory == nil)
        #expect(try draft.entry(store: store)?.category == nil)
    }

    @Test("The quick-add hint changes nothing until ⇥ writes it into the line")
    func quickAddHintIsNeverSilent() async throws {
        let (store, _) = try await Self.household()
        guard case .success(let parsed) = store.preview(quickAdd: "-4.00 coop") else {
            Issue.record("expected the line to parse")
            return
        }
        let note = try #require(QuickAddSummary.noteWithoutCategory(parsed))
        let hint = try #require(await store.suggestedCategory(forNote: note))
        #expect(hint == "Spesa")

        // Sent as typed: no category, whatever the hint said.
        await store.submit(quickAdd: "-4.00 coop")
        #expect(store.presentedError == nil)
        #expect(store.rows.first { $0.absoluteAmount == 400 }?.category == String(localized: "Uncategorized"))

        // Accepted: the line says it, and the row is filed there.
        let accepted = QuickAddLine("-3.00 coop #").setting(.category, to: QuickAddLine.categoryWord(for: hint))
        #expect(accepted == "-3.00 coop #Spesa ")
        await store.submit(quickAdd: accepted)
        #expect(store.rows.first { $0.absoluteAmount == 300 }?.category == "Spesa")

        // A line that names its category asks for nothing, and one that has
        // only typed its symbol still does.
        guard case .success(let named) = store.preview(quickAdd: "-4.00 coop #Casa") else {
            Issue.record("expected the line to parse")
            return
        }
        #expect(QuickAddSummary.noteWithoutCategory(named) == nil)
        guard case .success(let started) = store.preview(quickAdd: "-4.00 coop #") else {
            Issue.record("expected the line to parse")
            return
        }
        #expect(QuickAddSummary.noteWithoutCategory(started) == "coop")
    }

    // MARK: - VoiceOver

    @Test("VoiceOver reads a row as one sentence: the amount with its kind, the category, the note, the envelope, who, and deleted")
    func rowReadsAsOneSentence() async throws {
        let (store, envelope) = try await Self.household()
        let row = try #require(store.rows.first { $0.note == "Mutuo" })

        let label = LedgerAccessibility.label(for: row)
        #expect(label.hasPrefix(row.occurredAt.formatted(date: .long, time: .omitted)))
        #expect(label.contains(String(localized: "expense \(LedgerMoney.amount(95_000))")))
        #expect(label.contains("Casa, Mutuo"))
        #expect(label.contains(String(localized: "flow \(envelope.name)")))
        // matteo's own row: who it is for, and nobody else who recorded it.
        #expect(label.hasSuffix(LedgerAccessibility.person("matteo")))

        try await store.core.execute(vaultId: try #require(store.currentVault).id, .voidTransaction(transactionId: row.id))
        store.showVoided = true
        await store.settle()
        let voided = try #require(store.rows.first { $0.id == row.id })
        #expect(LedgerAccessibility.label(for: voided).hasSuffix(String(localized: "deleted")))
    }

    // MARK: - The View menu's toggles and the optional WALLET column

    @Test("Show deleted, show transfers and the wallet column are off until asked for, and a later launch reads them back under the menus' keys")
    func viewTogglesAreRemembered() async throws {
        let defaults = try TestStore.defaults()
        let store = try TestStore.fresh(defaults: defaults)
        #expect(!store.showVoided && !store.showTransfers && !store.showWalletColumn)

        store.showVoided = true
        store.showTransfers = true
        store.showWalletColumn = true
        await store.settle()

        let relaunched = try TestStore.fresh(defaults: defaults)
        #expect(relaunched.showVoided && relaunched.showTransfers && relaunched.showWalletColumn)
        for key in [AppStore.showVoidedKey, AppStore.showTransfersKey, AppStore.walletColumnKey] {
            #expect(defaults.bool(forKey: key), "\(key)")
        }
    }

    @Test("A row carries the name of its wallet, and the empty line offers the sticky default")
    func rowShowsItsWallet() async throws {
        let (store, envelope) = try await Self.household()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let cash = try TestStore.wallet("Contanti", in: store)

        let row = try #require(store.rows.first)
        #expect(row.walletDisplay == "Conto")

        // The empty line fills the cell only when the column is on screen.
        store.showWalletColumn = false
        #expect(RowDraft.blank(in: store).wallet == "")
        store.showWalletColumn = true
        #expect(RowDraft.blank(in: store).wallet == store.defaultWalletName)

        // A row written against another wallet lands there, and the cell says so.
        await store.addRow(
            day: Date(),
            flowId: envelope.id,
            category: "Spesa",
            note: "contanti",
            amount: 1_000,
            walletId: cash.id
        )
        #expect(store.presentedError == nil)
        let written = try #require(store.rows.first { $0.note == "Contanti" })
        #expect(written.walletDisplay == "Contanti")
    }

    @Test("A wallet picked as the default takes every new entry, whatever wallet was used last, and is each vault's own")
    func pickedDefaultWallet() async throws {
        let defaults = try TestStore.defaults()
        let store = try await TestStore.make(defaults: defaults)
        await store.createWallet(name: "Contanti", openingBalance: 0)
        await store.createWallet(name: "Carta", openingBalance: 0)
        let cash = try TestStore.wallet("Contanti", in: store)
        let card = try TestStore.wallet("Carta", in: store)
        store.showWalletColumn = true

        #expect(store.chosenWalletId == nil)
        store.chosenWalletId = cash.id
        #expect(store.defaultWalletId == cash.id)
        // The line already open follows, and so does the quick-add panel.
        #expect(store.ledgerEditor.newLine.wallet == "Contanti")
        #expect(QuickAddVault(store).wallet == "Contanti")

        // The last one used does not take its place.
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "carta", amount: 1_000, walletId: card.id)
        #expect(store.lastWalletId == card.id)
        #expect(RowDraft.blank(in: store).wallet == "Contanti")
        #expect(await store.submit(quickAdd: "5 caffe"))
        #expect(store.rows.first { $0.note == "Caffe" }?.walletDisplay == "Contanti")

        // Kept between launches, for this vault alone.
        let casa = try #require(store.currentVault)
        await store.createVault(name: "Barca", walletName: "Cassa", openingBalance: 0)
        #expect(store.chosenWalletId == nil)
        let relaunched = try TestStore.fresh(on: store.core, defaults: defaults)
        await relaunched.bootstrap()
        await relaunched.select(casa)
        #expect(relaunched.chosenWalletId == cash.id)
    }

    @Test("Archived, the default wallet gives way to the last one used; restored, it is the default again")
    func archivedDefaultWallet() async throws {
        let store = try await TestStore.make()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let account = try TestStore.wallet("Conto", in: store)
        let cash = try TestStore.wallet("Contanti", in: store)
        await store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "conto", amount: 1_000, walletId: account.id)
        store.chosenWalletId = cash.id
        await store.perform(.archiveWallet(walletId: cash.id))
        #expect(store.chosenWalletId == nil)
        #expect(store.defaultWalletId == account.id)
        await store.perform(.restoreWallet(walletId: cash.id))
        #expect(store.defaultWalletId == cash.id)

        store.chosenWalletId = nil
        #expect(store.defaultWalletId == account.id)
    }

    @Test("The WALLET cell is editable: the diff carries the new wallet and the core moves the row")
    func walletCellEdits() async throws {
        let (store, _) = try await Self.household()
        store.showWalletColumn = true
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let cash = try TestStore.wallet("Contanti", in: store)

        let row = try #require(store.rows.first { $0.note == "Mutuo" })
        var draft = RowDraft(row: row, store: store)
        #expect(draft.wallet == "Conto")

        // Typed into the cell: exact, then unique prefix, then unique substring.
        draft.wallet = "conta"
        let patch = try draft.patch(against: row, store: store)
        #expect(patch.walletId == cash.id)

        await store.update(transactionId: row.id, patch: patch)
        #expect(store.presentedError == nil)
        let moved = try #require(store.rows.first { $0.id == row.id })
        #expect(moved.walletDisplay == "Contanti")
    }

    @Test("A wallet name that matches nothing, or two wallets, keeps the row open")
    func walletCellRefusesBadNames() async throws {
        let (store, _) = try await Self.household()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        await store.createWallet(name: "Contanti extra", openingBalance: 0)

        #expect(throws: DomainError.self) { try store.resolveWallet(named: "banca") }
        #expect(throws: DomainError.self) { try store.resolveWallet(named: "cont") }
        // Blank means "leave the default", not an error.
        #expect(try store.resolveWallet(named: "  ") == nil)
    }
}
