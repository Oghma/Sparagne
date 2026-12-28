import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// After a write only the parts of a load it can change are read again
/// (`VaultChanges`): what is on screen must be what a full load would show.
struct VaultChangesTests {
    /// A vault whose every command is followed by a load that keeps what it
    /// can of the one before, held against one that keeps nothing.
    private final class Checked {
        let core: CoreActor
        let vaultId: Uuid
        let requests: [VaultLoadRequest]
        var loads: [VaultLoad] = []
        /// The kinds written so far, as `Command::kind_name()` calls them.
        var kinds: Set<String> = []

        init() async throws {
            core = try CoreActor.inMemory(author: "matteo")
            vaultId = try #require(try await core.createVault(name: "Casa").resultId)
            let month = MonthKey(Date())
            // The whole month, and one person's search in the income list.
            let (id, bounds) = (vaultId, month.bounds())
            requests = [
                VaultLoadRequest(
                    vaultId: id,
                    month: month,
                    filter: TransactionFilter(from: bounds.from, to: bounds.to, includeVoided: true, includeTransfers: true),
                    limit: 1000,
                    person: nil
                ),
                VaultLoadRequest(
                    vaultId: id,
                    month: month,
                    filter: TransactionFilter(from: bounds.from, to: bounds.to, text: "spesa", person: "elisa", ascending: true),
                    limit: 1000,
                    person: "elisa"
                ),
            ]
            for request in requests { loads.append(try await core.load(request)) }
        }

        @discardableResult
        func run(_ command: Command, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Uuid {
            let receipt = try await core.execute(vaultId: vaultId, command)
            let kind = Self.kind(of: command)
            kinds.insert(kind)
            var changed = false
            for (index, request) in requests.enumerated() {
                let kept = try await core.load(request, keeping: loads[index])
                let whole = try await core.load(request)
                #expect(kept == whole, "after \(kind)", sourceLocation: sourceLocation)
                changed = changed || !Self.showTheSame(whole, loads[index])
                loads[index] = kept
            }
            // One that changes nothing would prove nothing.
            #expect(changed, "\(kind) changed nothing", sourceLocation: sourceLocation)
            return receipt.resultId ?? receipt.commandId
        }

        private static func showTheSame(_ one: VaultLoad, _ other: VaultLoad) -> Bool {
            one.snapshot == other.snapshot && one.categories == other.categories && one.rows == other.rows
                && one.figures == other.figures && one.recurring == other.recurring
                && one.allocation == other.allocation && one.wealth == other.wealth
        }

        /// `.renameWallet(…)` → `rename_wallet`.
        private static func kind(of command: Command) -> String {
            String(describing: command).prefix { $0.isLetter }
                .reduce(into: "") { $0 += $1.isUppercase ? "_\($1.lowercased())" : String($1) }
        }
    }

    private static func entry(
        _ amount: Int64,
        wallet: Uuid,
        flow: Uuid? = nil,
        category: String? = nil,
        note: String? = nil,
        person: String? = nil,
        at: Date = Date()
    ) -> Entry {
        Entry(
            amount: amount,
            walletId: wallet,
            flowId: flow,
            category: category,
            note: note,
            occurredAt: CoreDate.offset(at),
            person: person
        )
    }

    @Test("After a command of any kind, what a load keeps is what a full one reads")
    func everyKind() async throws {
        let vault = try await Checked()
        let now = CoreDate.offset(Date())
        let today = TestDay.today
        let daily = Schedule(frequency: .daily, interval: 1, startDate: try TestDay.fromToday(-3), endDate: nil)

        // Wallets and flows.
        let bank = try await vault.run(.createWallet(name: "Conto", openingBalance: 500_000, occurredAt: now))
        let cash = try await vault.run(.createWallet(name: "Contanti", openingBalance: 0, occurredAt: now))
        let old = try await vault.run(.createWallet(name: "Vecchio", openingBalance: 0, occurredAt: now))
        try await vault.run(.renameWallet(walletId: bank, name: "Conto corrente"))
        try await vault.run(.archiveWallet(walletId: old))
        try await vault.run(.restoreWallet(walletId: old))
        let home = try await vault.run(
            .createFlow(name: "Casa", mode: .unlimited, allowNegative: true, openingAllocation: 10_000, occurredAt: now)
        )
        let trips = try await vault.run(
            .createFlow(name: "Viaggi", mode: .unlimited, allowNegative: true, openingAllocation: 0, occurredAt: now)
        )
        try await vault.run(.updateFlow(flowId: trips, name: "Vacanze", mode: .netCapped(cap: 90_000), allowNegative: nil))
        try await vault.run(.archiveFlow(flowId: trips))
        try await vault.run(.restoreFlow(flowId: trips))

        // Rows, one of which makes its category.
        try await vault.run(.income(Self.entry(200_000, wallet: bank, category: "Stipendio")))
        let shopping = try await vault.run(
            .expense(Self.entry(4_000, wallet: bank, flow: home, category: "Spesa", note: "coop", person: "elisa"))
        )
        try await vault.run(.refund(Self.entry(1_000, wallet: bank, flow: home, category: "Spesa", person: "elisa")))
        try await vault.run(.transferWallet(amount: 2_000, fromWalletId: bank, toWalletId: cash, note: nil, occurredAt: now))
        try await vault.run(.transferFlow(amount: 3_000, fromFlowId: home, toFlowId: trips, note: nil, occurredAt: now))
        try await vault.run(.updateTransaction(transactionId: shopping, patch: TransactionPatch(note: "la spesa grande")))
        try await vault.run(.updateTransaction(transactionId: shopping, patch: TransactionPatch(note: "")))
        try await vault.run(.updateTransaction(transactionId: shopping, patch: TransactionPatch(amount: 4_500)))
        try await vault.run(
            .updateTransaction(transactionId: shopping, patch: TransactionPatch(category: "Alimentari", note: "di nuovo"))
        )
        try await vault.run(.updateTransaction(transactionId: shopping, patch: TransactionPatch(person: "matteo")))
        try await vault.run(.updateTransaction(transactionId: shopping, patch: TransactionPatch(category: "Spesa", person: "elisa")))
        // Last year's: the year before and the balances carried read it.
        let past = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        let voided = try await vault.run(.expense(Self.entry(700, wallet: cash, flow: home, category: "Bar", at: past)))
        try await vault.run(.voidTransaction(transactionId: voided))

        // Categories.
        let gifts = try await vault.run(.createCategory(name: "Regali"))
        let spesa = try #require(vault.loads[0].categories.categories.first { $0.name == "Spesa" }).id
        try await vault.run(.addAlias(categoryId: spesa, alias: "supermercato"))
        try await vault.run(.renameCategory(categoryId: spesa, name: "Supermercato"))
        try await vault.run(.addAlias(categoryId: spesa, alias: "mercato"))
        try await vault.run(.removeAlias(categoryId: spesa, alias: "mercato"))
        try await vault.run(.archiveCategory(categoryId: gifts))
        try await vault.run(.restoreCategory(categoryId: gifts))
        try await vault.run(.mergeCategory(sourceId: spesa, targetId: gifts))

        // The allocation plan, over the salary above and one after it.
        let plan = try await vault.run(
            .createAllocationPlan(schedule: daily, lines: [AllocationLine(flowId: home, rule: .percent(basisPoints: 1_000))])
        )
        try await vault.run(.income(Self.entry(50_000, wallet: bank, category: "Stipendio", note: "premio")))
        let bonus = try #require(vault.loads[0].allocation.base.incomes.first { $0.note == "Premio" }).id
        try await vault.run(.updateTransaction(transactionId: bonus, patch: TransactionPatch(note: "premio di dicembre")))
        try await vault.run(
            .updateAllocationPlan(
                planId: plan,
                patch: AllocationPlanPatch(lines: [AllocationLine(flowId: home, rule: .fixed(amount: 5_000))])
            )
        )
        try await vault.run(
            .executeAllocation(
                planId: plan,
                periodDate: today,
                occurredAt: now,
                total: 50_000,
                moves: [AllocationMove(flowId: home, amount: 5_000)],
                note: nil
            )
        )
        try await vault.run(.reopenAllocation(planId: plan, periodDate: today))
        try await vault.run(.skipAllocation(planId: plan, periodDate: today))

        // Recurring templates.
        let gym = try await vault.run(
            .createRecurring(
                transactionKind: .expense, amount: 900, walletId: bank, flowId: home, category: "Palestra", note: nil, schedule: daily
            )
        )
        try await vault.run(.updateRecurring(recurringId: gym, patch: RecurringPatch(amount: 950)))
        try await vault.run(.archiveRecurring(recurringId: gym))
        try await vault.run(.restoreRecurring(recurringId: gym))
        try await vault.run(
            .executeRecurring(recurringId: gym, periodDate: today, occurredAt: now, person: "elisa", amount: nil)
        )
        try await vault.run(.skipRecurring(recurringId: gym, periodDate: try TestDay.fromToday(-1)))

        // Loans, their payer and their home.
        let monthDay = try #require(Calendar.current.dateComponents([.day], from: Date()).day)
        let monthly = Schedule(frequency: .monthly(day: UInt8(monthDay)), interval: 1, startDate: today, endDate: nil)
        let installment = try await vault.run(
            .createRecurring(
                transactionKind: .expense, amount: 10_000, walletId: bank, flowId: home, category: nil, note: "rata", schedule: monthly
            )
        )
        let loan = try await vault.run(
            .createLoan(
                name: "Mutuo",
                terms: LoanTerms(
                    principal: 1_000_000, annualRatePpm: 30_000, months: 120, firstDue: today,
                    installment: .computed, upfrontFees: 0, installmentFee: 0
                )
            )
        )
        try await vault.run(.updateLoan(loanId: loan, patch: LoanPatch(name: "Mutuo casa")))
        try await vault.run(.setLoanRecurring(loanId: loan, recurringId: installment))
        try await vault.run(.executeRecurring(recurringId: installment, periodDate: today, occurredAt: now, person: nil, amount: 9_656))
        let recorded = try #require(vault.loads[0].rows.page.items.first { $0.note == "Rata" }).id
        #expect(vault.loads[0].wealth.overview.first?.registeredAmount == 9_656)
        try await vault.run(.updateTransaction(transactionId: recorded, patch: TransactionPatch(amount: 9_700)))
        #expect(vault.loads[0].wealth.overview.first?.registeredAmount == 9_700)
        try await vault.run(.voidTransaction(transactionId: recorded))
        #expect(vault.loads[0].wealth.overview.first?.registeredAmount == 0)
        try await vault.run(.restoreTransaction(transactionId: recorded))
        #expect(vault.loads[0].wealth.overview.first?.registeredAmount == 9_700)
        try await vault.run(.voidTransaction(transactionId: recorded))
        try await vault.run(.setLoanPayers(loanId: loan, payers: []))
        try await vault.run(
            .setLoanPayers(loanId: loan, payers: [LoanPayer(recurringId: installment, part: .share(bp: 10_000))])
        )
        try await vault.run(.updateRecurring(recurringId: installment, patch: RecurringPatch(amount: 11_000)))
        try await vault.run(
            .setLoanOwners(
                loanId: loan,
                owners: [OwnerShare(person: "matteo", shareBp: 4_000), OwnerShare(person: "elisa", shareBp: 6_000)]
            )
        )
        let rise = try await vault.run(
            .addLoanEvent(
                loanId: loan,
                event: .rateChange(date: try TestDay.fromToday(200), annualRatePpm: 40_000, installment: .computed)
            )
        )
        try await vault.run(.removeLoanEvent(loanId: loan, eventId: rise))
        let house = try await vault.run(
            .createAsset(
                assetKind: .home, name: "Casa", value: 20_000_000, acquiredOn: today,
                owners: [OwnerShare(person: "elisa", shareBp: 10_000)]
            )
        )
        try await vault.run(.setLoanAsset(loanId: loan, assetId: house))
        try await vault.run(.updateAsset(assetId: house, patch: AssetPatch(value: 21_000_000)))
        try await vault.run(.archiveAsset(assetId: house))
        try await vault.run(.restoreAsset(assetId: house))
        try await vault.run(.archiveLoan(loanId: loan))
        try await vault.run(.restoreLoan(loanId: loan))
        try await vault.run(.setLoanAsset(loanId: loan, assetId: nil))
        try await vault.run(.deleteAsset(assetId: house))
        try await vault.run(.clearLoanOwners(loanId: loan))
        try await vault.run(.setLoanPayers(loanId: loan, payers: []))
        try await vault.run(.deleteLoan(loanId: loan))

        // An investment and its price.
        let coin = try await vault.run(
            .createHolding(
                details: HoldingDetails(holdingKind: .crypto, name: "Bitcoin", symbol: "BTC", quantity: "0.5"),
                owners: [OwnerShare(person: "elisa", shareBp: 10_000)]
            )
        )
        try await vault.run(
            .setHoldingPrice(holdingId: coin, price: HoldingPrice(date: today, price: "80000", source: .manual))
        )
        #expect(vault.loads[0].wealth.summary?.household.investments == 4_000_000)
        try await vault.run(.updateHolding(holdingId: coin, patch: HoldingPatch(quantity: "0.25")))
        #expect(vault.loads[0].wealth.summary?.household.investments == 2_000_000)
        try await vault.run(.removeHoldingPrice(holdingId: coin, date: today))

        // What was bought and sold of it, and its savings plan.
        let bought = HoldingOperation(operationKind: .buy, date: today, quantity: "0.5", money: .total(amount: 3_000_000), fee: 0)
        let operation = try await vault.run(.addHoldingOperation(holdingId: coin, operation: bought, planDate: nil))
        #expect(vault.loads[0].wealth.holdings.first?.quantity == "0.75")
        var sold = bought
        sold.operationKind = .sell
        sold.quantity = "0.1"
        try await vault.run(.updateHoldingOperation(holdingId: coin, operationId: operation, operation: sold))
        #expect(vault.loads[0].wealth.holdings.first?.quantity == "0.15")
        try await vault.run(.removeHoldingOperation(holdingId: coin, operationId: operation))
        try await vault.run(.restoreHoldingOperation(holdingId: coin, operationId: operation))
        try await vault.run(.setHoldingPlan(holdingId: coin, plan: HoldingPlan(amount: 5_000, day: 1, startDate: today)))
        let later = try TestDay.fromToday(40)
        let plans = try await vault.core.read { [id = vault.vaultId] in try $0.holdingInstallments(vaultId: id, today: later) }
        let planned = try #require(plans.first?.due.first)
        try await vault.run(.skipHoldingInstallment(holdingId: coin, date: planned))
        try await vault.run(.reopenHoldingInstallment(holdingId: coin, date: planned))
        try await vault.run(.archiveHolding(holdingId: coin))
        try await vault.run(.restoreHolding(holdingId: coin))
        try await vault.run(.deleteHolding(holdingId: coin))

        // The three left change the vault list, which reloads everything.
        let vaultKinds: Set = ["create_vault", "rename_vault", "delete_vault"]
        #expect(Set(CommandKindNamesTests.kinds).subtracting(vault.kinds) == vaultKinds)
        for command: Command in [.createVault(name: "Casa", currency: .eur), .renameVault(name: "Casa"), .deleteVault] {
            #expect(command.changes == .everything)
        }
    }

    /// The sections `command` has read again.
    private static func sections(_ command: Command) -> Set<VaultSection> {
        Set(VaultSection.allCases.filter { !$0.reads.isDisjoint(with: command.changes) })
    }

    @Test("A write local to one part of the window has only that part read again")
    func localWrites() {
        #expect(Self.sections(.renameWallet(walletId: "w", name: "Conto")) == [.accounts])
        #expect(Self.sections(.updateFlow(flowId: "f", name: "Casa", mode: nil, allowNegative: nil)) == [.accounts])
        #expect(Self.sections(.createCategory(name: "Bar")) == [.categories])
        #expect(Self.sections(.addAlias(categoryId: "c", alias: "caffè")) == [.categories])
        #expect(Self.sections(.updateRecurring(recurringId: "r", patch: RecurringPatch(enabled: false))) == [.recurring])
        #expect(Self.sections(.archiveLoan(loanId: "l")) == [.wealth])
        #expect(Self.sections(.archiveAsset(assetId: "a")) == [.wealth])
        #expect(Self.sections(.skipAllocation(planId: "p", periodDate: "2026-01-01")) == [.allocation])
        // The incomes of the plan show their notes.
        let note = Command.updateTransaction(transactionId: "t", patch: TransactionPatch(note: "bar"))
        #expect(Self.sections(note) == [.rows, .allocation])
        // Anything else about a row moves balances and sums.
        let amount = Command.updateTransaction(transactionId: "t", patch: TransactionPatch(amount: 1, note: "bar"))
        #expect(Self.sections(amount) == Set(VaultSection.allCases).subtracting([.recurring]))
    }

    @Test("Everything is read again for another month, and after a sync or an import")
    func nothingKept() async throws {
        let vault = try await Checked()
        let wallet = try await vault.run(.createWallet(name: "Conto", openingBalance: 1_000, occurredAt: CoreDate.offset(Date())))
        let id = vault.vaultId
        let earlier = vault.loads[0]

        let previous = VaultLoadRequest(
            vaultId: id, month: earlier.request.month.adding(months: -1), filter: earlier.request.filter, limit: 1000, person: nil
        )
        #expect(try await vault.core.load(previous, keeping: earlier) == (try await vault.core.load(previous)))

        // A row that comes with a page of the server's log, not from a write
        // of this Mac's.
        let entry = Self.entry(500, wallet: wallet, category: "Bar")
        let pulled = SyncReport(confirmed: 0, received: 1, rebased: false, rejected: [], serverLastSeq: 1, hasMore: false)
        _ = try await vault.core.integrate(vaultId: id) { handle in
            _ = try handle.execute(envelope: newEnvelope(vaultId: id, author: "elisa", command: .expense(entry)))
            return pulled
        }
        let synced = try await vault.core.load(earlier.request, keeping: earlier)
        #expect(synced == (try await vault.core.load(earlier.request)))
        #expect(synced.figures.people == ["elisa", "matteo"])
    }

    @Test("Nothing is kept of rows signed again, as after a login or a restored backup, or of a vault forgotten")
    func signedAgainAndForgotten() async throws {
        let vault = try await Checked()
        let wallet = try await vault.run(.createWallet(name: "Conto", openingBalance: 1_000, occurredAt: CoreDate.offset(Date())))
        try await vault.run(.expense(Self.entry(500, wallet: wallet, category: "Bar")))
        let earlier = vault.loads[0]
        #expect(earlier.figures.people == ["matteo"])

        try await vault.core.relabelEveryOutbox(author: "alice")
        let signed = try await vault.core.load(earlier.request, keeping: earlier)
        #expect(signed == (try await vault.core.load(earlier.request)))
        #expect(signed.figures.people == ["alice"])

        try await vault.core.forget(vaultId: vault.vaultId)
        await #expect(throws: DomainError.self) {
            try await vault.core.load(signed.request, keeping: signed)
        }
    }

    @Test("A load that never reached the screen is made up for by the next one")
    func missedLoad() async throws {
        let vault = try await Checked()
        let wallet = try await vault.run(.createWallet(name: "Conto", openingBalance: 1_000, occurredAt: CoreDate.offset(Date())))
        let shown = vault.loads[0]
        try await vault.core.execute(vaultId: vault.vaultId, .expense(Self.entry(500, wallet: wallet, category: "Bar")))
        // Dropped: a newer one was asked for meanwhile.
        _ = try await vault.core.load(shown.request, keeping: shown)
        try await vault.core.execute(vaultId: vault.vaultId, .renameWallet(walletId: wallet, name: "Banca"))

        let kept = try await vault.core.load(shown.request, keeping: shown)
        #expect(kept == (try await vault.core.load(shown.request)))
        #expect(kept.snapshot.wallets.first?.balance == 500)
    }

    // MARK: - On a store

    private static func shown(_ store: AppStore) -> VaultData {
        VaultData(
            accounts: store.accounts, categories: store.categoryData, ledger: store.ledger, figures: store.figures,
            recurring: store.recurring, allocation: store.allocation, wealth: store.wealth
        )
    }

    @Test("What a store shows after its writes is what it shows after a reload")
    func storeAfterWrites() async throws {
        let (store, flow) = try await TestStore.household()
        func check(_ what: String, sourceLocation: SourceLocation = #_sourceLocation) async {
            #expect(store.presentedError == nil, sourceLocation: sourceLocation)
            let after = Self.shown(store)
            await store.reload()
            #expect(after == Self.shown(store), "after \(what)", sourceLocation: sourceLocation)
        }

        let row = try #require(store.rows.first)
        await store.update(transactionId: row.id, patch: TransactionPatch(note: "rata"))
        #expect(store.rows.first?.note == "Rata")
        await check("a note")
        await store.perform(.updateFlow(flowId: flow.id, name: "Casa", mode: nil, allowNegative: nil))
        // Named in the rows and on the cards, which no query read again.
        #expect(store.rows.first?.envelopeDisplay == "Casa")
        #expect(store.flowCards.contains { $0.name == "Casa" })
        await check("a flow's name")
        await store.perform(.renameWallet(walletId: try TestStore.wallet("Conto", in: store).id, name: "Banca"))
        #expect(store.rows.first?.walletDisplay == "Banca")
        await check("a wallet's name")
        try await RecurringFixture.dailyExpense(store)
        #expect(store.fixedCosts != nil)
        await check("a template")
        await store.executeAllDueRecurring()
        await check("the periods recorded")
        await store.void(transactionId: row.id)
        await store.flushPendingUndo()
        await check("a delete")
    }

    @Test("The pages scrolled to stay when a write leaves the rows alone, and the next one continues them")
    func pagesStay() async throws {
        let (store, flow) = try await TestStore.household()
        let vaultId = try #require(store.currentVault).id
        let entry = Self.entry(100, wallet: try TestStore.wallet("Conto", in: store).id, flow: flow.id, category: "Bar")
        for _ in 0..<3 {
            try await store.core.executeBatch(vaultId: vaultId, Array(repeating: .expense(entry), count: 700))
        }
        await store.reload()
        #expect(store.rows.count == 1000)
        await store.loadMore()
        #expect(store.rows.count == 2000)

        await store.perform(.updateFlow(flowId: flow.id, name: "Casa", mode: nil, allowNegative: nil))
        #expect(store.rows.count == 2000)
        #expect(store.rows.allSatisfy { $0.envelopeDisplay == "Casa" })
        await store.loadMore()
        #expect(store.nextCursor == nil)
        #expect(Set(store.rows.map(\.id)).count == 2102)
    }
}
