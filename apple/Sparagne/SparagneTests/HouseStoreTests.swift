import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Homes, owners and payers on the store (`AppStore+Assets.swift`,
/// `AppStore.saveLoan`), against the in-memory core: what each write sends
/// in one batch, what the reload brings back, and every payer's template
/// kept at its part of the installment.
struct HouseStoreTests {
    /// 10.000,00 at 7,5% in 60 months, 1,50 of fee per installment: 201,88
    /// each with the fee.
    private static func kitchen(firstDue: NaiveDate) -> LoanTerms {
        LoanTerms(
            principal: 1_000_000,
            annualRatePpm: 75_000,
            months: 60,
            firstDue: firstDue,
            installment: .computed,
            upfrontFees: 0,
            installmentFee: 150
        )
    }

    /// The kitchen loan's form, due in ten days.
    private static func draft(name: String = "Cucina") throws -> LoanDraft {
        var draft = LoanDraft(firstDue: try #require(CoreDate.localDay(try TestDay.fromToday(10))))
        draft.name = name
        draft.principal = "10.000,00"
        draft.rate = "7,5"
        draft.duration = "60"
        draft.durationUnit = .months
        draft.installmentFee = "1,50"
        draft.payment = .none
        draft.owners = OwnersDraft(person: "matteo")
        return draft
    }

    /// A monthly expense of `amount` on `start`'s day, open-ended, for
    /// `owner`.
    private static func template(_ store: AppStore, _ note: String, amount: Int64, from start: NaiveDate, owner: String) async throws -> RecurringView {
        let day = try #require(NaiveDay.components(start)).day
        let id = await store.createRecurring(
            kind: .expense,
            amount: amount,
            walletId: nil,
            flowId: nil,
            category: "Mutuo",
            note: note,
            schedule: Schedule(frequency: .monthly(day: UInt8(day)), interval: 1, startDate: start, endDate: nil),
            owner: owner
        )
        #expect(store.presentedError == nil)
        return try #require(store.recurringTemplates.first { $0.id == id })
    }

    private static func loan(_ store: AppStore, _ name: String) throws -> LoanView {
        try #require(store.loans.first { $0.name == name })
    }

    private static func amount(_ store: AppStore, _ id: Uuid) throws -> Int64 {
        try #require(store.recurringTemplates.first { $0.id == id }).amount
    }

    private static func halves() -> OwnersDraft {
        OwnersDraft(owners: [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)])
    }

    // MARK: - Loading

    @Test("Every reload brings the homes and the core's net-worth summary")
    func loadsWealth() async throws {
        let store = try await TestStore.make()
        #expect(store.assets.isEmpty)
        let summary = try #require(store.wealthSummary)
        #expect(summary.household.liquidity == 100_000)
        #expect(summary.household.netWorth == 100_000)
        #expect(summary.people.map(\.person) == ["matteo"])
    }

    // MARK: - Homes

    @Test("A new home with its mortgage is one batch: the home, then the loan put on it, which takes its owners")
    func createHome() async throws {
        let store = try await TestStore.make()
        #expect(await store.saveLoan(try Self.draft(name: "Mutuo"), editing: nil, initial: try Self.draft(name: "Mutuo")))
        let mortgage = try Self.loan(store, "Mutuo")
        let before = try await TestStore.outbox(store)

        var home = AssetDraft(today: try #require(CoreDate.localDay("2024-02-14")), owner: "matteo")
        home.value = "250.000,00"
        home.owners = Self.halves()
        home.loanId = mortgage.id
        #expect(await store.createAsset(home))

        #expect(store.presentedError == nil)
        #expect(try await TestStore.outbox(store) == before + 2)
        let asset = try #require(store.assets.first)
        #expect(asset.name == String(localized: "Home"))
        #expect(asset.value == 25_000_000)
        #expect(asset.acquiredOn == "2024-02-14")
        #expect(asset.owners == [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)])
        let onHome = try Self.loan(store, "Mutuo")
        #expect(onHome.assetId == asset.id)
        #expect(onHome.owners == asset.owners)
        #expect(onHome.ownersSet)
        #expect(store.mortgage(of: asset) == mortgage.id)
        let summary = try #require(store.wealthSummary)
        #expect(summary.household.assetsValue == 25_000_000)
        #expect(summary.houses.map(\.assetId) == [asset.id])
        #expect(Set(summary.people.map(\.person)) == ["matteo", "elisa"])
    }

    @Test("Editing a home sends what changed and moves the mortgage; nothing changed writes nothing; archiving and restoring")
    func editHome() async throws {
        let store = try await TestStore.make()
        #expect(await store.saveLoan(try Self.draft(name: "Mutuo"), editing: nil, initial: try Self.draft(name: "Mutuo")))
        let mortgage = try Self.loan(store, "Mutuo")
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        home.loanId = mortgage.id
        #expect(await store.createAsset(home))
        let asset = try #require(store.assets.first)

        var same = AssetDraft(asset: asset)
        same.loanId = store.mortgage(of: asset)
        let before = try await TestStore.outbox(store)
        #expect(await store.updateAsset(asset, draft: same))
        #expect(try await TestStore.outbox(store) == before)

        var edit = same
        edit.name = "Casa al mare"
        edit.loanId = nil
        #expect(await store.updateAsset(asset, draft: edit))
        #expect(store.presentedError == nil)
        #expect(try await TestStore.outbox(store) == before + 2)
        #expect(store.assets.first?.name == "Casa al mare")
        #expect(try Self.loan(store, "Mutuo").assetId == nil)

        let renamed = try #require(store.assets.first)
        #expect(await store.setAssetArchived(renamed, true))
        #expect(store.assets.first?.archived == true)
        #expect(store.wealthSummary?.household.assetsValue == 0)
        #expect(await store.setAssetArchived(try #require(store.assets.first), false))
        #expect(store.assets.first?.archived == false)
    }

    @Test("A draft that does not read writes nothing")
    func badHomeWritesNothing() async throws {
        let store = try await TestStore.make()
        let before = try await TestStore.outbox(store)
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "0"
        #expect(!(await store.createAsset(home)))
        #expect(try await TestStore.outbox(store) == before)
        #expect(store.assets.isEmpty)
    }

    // MARK: - A loan's save

    @Test("A new loan paid by two templates is one batch: the loan, its owners, its payers and each template at its part")
    func newLoanWithTwoPayers() async throws {
        let store = try await TestStore.make()
        let start = try TestDay.fromToday(10)
        let elisa = try await Self.template(store, "Rata Elisa", amount: 20_188, from: start, owner: "elisa")
        let matteo = try await Self.template(store, "Rata Matteo", amount: 15_000, from: try TestDay.fromToday(16), owner: "matteo")
        var draft = try Self.draft()
        draft.payment = .link
        draft.owners = Self.halves()
        draft.payers.rows = [
            PayersDraft.Row(recurringId: elisa.id, kind: .rest),
            PayersDraft.Row(recurringId: matteo.id, kind: .fixed, text: "150,00"),
        ]
        let before = try await TestStore.outbox(store)

        #expect(await store.saveLoan(draft, editing: nil, initial: draft))

        #expect(store.presentedError == nil)
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.payers == [
            LoanPayer(recurringId: elisa.id, part: .rest),
            LoanPayer(recurringId: matteo.id, part: .fixed(amount: 15_000)),
        ])
        #expect(loan.owners == [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)])
        #expect(loan.ownersSet)
        // CreateLoan, SetLoanOwners, SetLoanPayers, and both templates
        // brought to the loan's end (Elisa's also to her part).
        #expect(try await TestStore.outbox(store) == before + 5)
        #expect(try Self.amount(store, elisa.id) == 5_188)
        #expect(try Self.amount(store, matteo.id) == 15_000)
        #expect(store.installmentAmount(recurringId: elisa.id, periodDate: start) == 5_188)
        #expect(store.installmentAmount(recurringId: matteo.id, periodDate: try TestDay.fromToday(16)) == 15_000)
        #expect(store.linkableRecurring(for: nil).allSatisfy { $0.id != elisa.id && $0.id != matteo.id })
    }

    @Test("Adding a payer to a saved loan sends only the payers and the templates in line; nothing changed writes nothing")
    func editPayers() async throws {
        let store = try await TestStore.make()
        let start = try TestDay.fromToday(10)
        let elisa = try await Self.template(store, "Rata Elisa", amount: 20_188, from: start, owner: "elisa")
        let matteo = try await Self.template(store, "Rata Matteo", amount: 15_000, from: start, owner: "matteo")
        var new = try Self.draft()
        new.payment = .link
        new.payers.rows = [PayersDraft.Row(recurringId: elisa.id)]
        #expect(await store.saveLoan(new, editing: nil, initial: new))
        #expect(try Self.amount(store, elisa.id) == 20_188)

        let loan = try Self.loan(store, "Cucina")
        let initial = LoanDraft(loan: loan)
        var before = try await TestStore.outbox(store)
        #expect(await store.saveLoan(initial, editing: loan, initial: initial))
        #expect(try await TestStore.outbox(store) == before)

        var edit = initial
        edit.payers.rows.append(PayersDraft.Row(recurringId: matteo.id, kind: .fixed, text: "150,00"))
        #expect(await store.saveLoan(edit, editing: loan, initial: initial))
        #expect(store.presentedError == nil)
        // SetLoanPayers, Elisa's amount, Matteo's end.
        #expect(try await TestStore.outbox(store) == before + 3)
        #expect(try Self.loan(store, "Cucina").payers.count == 2)
        #expect(try Self.amount(store, elisa.id) == 5_188)

        // A rate change moves only the rest.
        let saved = try Self.loan(store, "Cucina")
        var rate = LoanDraft(loan: saved)
        rate.rate = "9"
        before = try await TestStore.outbox(store)
        #expect(await store.saveLoan(rate, editing: saved, initial: LoanDraft(loan: saved)))
        #expect(try await TestStore.outbox(store) == before + 2)
        #expect(try Self.amount(store, matteo.id) == 15_000)
        #expect(try Self.amount(store, elisa.id) > 5_188)

        #expect(await store.linkLoan(try Self.loan(store, "Cucina"), to: nil))
        #expect(try Self.loan(store, "Cucina").payers.isEmpty)
    }

    @Test("A loan's home and owners: on a home it takes the home's owners; off it, the owners shown are saved")
    func loanHomeAndOwners() async throws {
        let store = try await TestStore.make()
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        home.owners = Self.halves()
        #expect(await store.createAsset(home))
        let asset = try #require(store.assets.first)

        var new = try Self.draft()
        new.assetId = asset.id
        let before = try await TestStore.outbox(store)
        #expect(await store.saveLoan(new, editing: nil, initial: new))
        // CreateLoan and SetLoanAsset: no owners on a home.
        #expect(try await TestStore.outbox(store) == before + 2)
        let loan = try Self.loan(store, "Cucina")
        #expect(loan.assetId == asset.id)
        #expect(loan.owners == asset.owners)

        let initial = LoanDraft(loan: loan)
        var off = initial
        off.assetId = nil
        #expect(await store.saveLoan(off, editing: loan, initial: initial))
        let alone = try Self.loan(store, "Cucina")
        #expect(alone.assetId == nil)
        #expect(alone.owners == asset.owners)
        #expect(alone.ownersSet)
    }

    @Test("Owners to confirm: Save with them as shown confirms them, and so does «Confirm»")
    func confirmOwners() async throws {
        let store = try await TestStore.make()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .none))
        #expect(await store.createLoan(name: "Auto", note: nil, terms: terms, payment: .none))
        let kitchen = try Self.loan(store, "Cucina")
        #expect(!kitchen.ownersSet)

        let initial = LoanDraft(loan: kitchen)
        let before = try await TestStore.outbox(store)
        #expect(await store.saveLoan(initial, editing: kitchen, initial: initial))
        #expect(store.presentedError == nil)
        #expect(try await TestStore.outbox(store) == before + 1)
        let confirmed = try Self.loan(store, "Cucina")
        #expect(confirmed.ownersSet)
        #expect(confirmed.owners == kitchen.owners)

        let car = try Self.loan(store, "Auto")
        #expect(await store.setLoanOwners(car, owners: car.owners))
        #expect(try Self.loan(store, "Auto").ownersSet)
        #expect(try Self.loan(store, "Auto").owners == car.owners)
    }

    @Test("A payer whose part is zero has nothing due, Registra tutte goes through, and its amount is out of the monthly totals")
    func zeroPart() async throws {
        let store = try await TestStore.make()
        let start = try TestDay.fromToday(-40)
        let matteo = try await Self.template(store, "Matteo", amount: 50_000, from: start, owner: "matteo")
        let elisa = try await Self.template(store, "Elisa", amount: 10_000, from: start, owner: "elisa")
        // Matteo's fixed part takes the whole installment: Elisa's is zero.
        #expect(await store.createLoan(
            name: "Cucina",
            note: nil,
            terms: Self.kitchen(firstDue: start),
            payment: .link([
                LoanPayer(recurringId: matteo.id, part: .fixed(amount: 50_000)),
                LoanPayer(recurringId: elisa.id, part: .rest),
            ])
        ))
        #expect(store.presentedError == nil)

        #expect(store.duePeriods.contains { $0.template.id == matteo.id })
        #expect(!store.duePeriods.contains { $0.template.id == elisa.id })
        #expect(store.idlePayers() == [elisa.id])
        let all = RecurringMonthly.totals(store.recurringTemplates).expenses
        let counted = RecurringMonthly.totals(LinkedInstallment.counted(store.recurringTemplates, idle: store.idlePayers())).expenses
        #expect(all - counted == 10_000)

        await store.executeAllDueRecurring()
        #expect(store.presentedError == nil)
        #expect(store.duePeriods.isEmpty)
    }

    // MARK: - Undo

    @Test("A home's edit is one step: ⌘Z puts back its name, its price, its owners and its mortgage, and redo changes them again")
    func undoHomeEdit() async throws {
        let store = try await TestStore.make()
        #expect(await store.saveLoan(try Self.draft(name: "Mutuo"), editing: nil, initial: try Self.draft(name: "Mutuo")))
        let mortgage = try Self.loan(store, "Mutuo")
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        home.loanId = mortgage.id
        #expect(await store.createAsset(home))
        let before = try #require(store.assets.first)
        let loanBefore = try Self.loan(store, "Mutuo")
        let manager = try LedgerHistoryTests.attachManager(to: store)

        var edit = AssetDraft(asset: before)
        edit.name = "Casa al mare"
        edit.value = "120.000,00"
        edit.owners = Self.halves()
        edit.loanId = nil
        #expect(await store.updateAsset(before, draft: edit))
        let after = try #require(store.assets.first)
        #expect(after != before)
        #expect(manager.undoActionName == String(localized: "Home Change"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.first == before)
        #expect(try Self.loan(store, "Mutuo") == loanBefore)
        #expect(!manager.canUndo)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.first == after)
        #expect(try Self.loan(store, "Mutuo").assetId == nil)
    }

    @Test("Archiving and restoring a home are undone by each other")
    func undoHomeArchive() async throws {
        let store = try await TestStore.make()
        let manager = try LedgerHistoryTests.attachManager(to: store)
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        #expect(await store.createAsset(home))

        #expect(await store.setAssetArchived(try #require(store.assets.first), true))
        #expect(manager.undoActionName == String(localized: "Home Archiving"))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.first?.archived == false)
        manager.redo()
        await store.settle()
        #expect(store.assets.first?.archived == true)

        #expect(await store.setAssetArchived(try #require(store.assets.first), false))
        #expect(manager.undoActionName == String(localized: "Home Restoring"))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.first?.archived == true)
    }

    @Test("A loan's payers come back as they were, each template with the amount and the end it had")
    func undoPayers() async throws {
        let store = try await TestStore.make()
        let start = try TestDay.fromToday(10)
        let elisa = try await Self.template(store, "Rata Elisa", amount: 20_188, from: start, owner: "elisa")
        let matteo = try await Self.template(store, "Rata Matteo", amount: 14_000, from: start, owner: "matteo")
        var new = try Self.draft()
        new.payment = .link
        new.payers.rows = [PayersDraft.Row(recurringId: elisa.id)]
        #expect(await store.saveLoan(new, editing: nil, initial: new))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let loan = try Self.loan(store, "Cucina")
        let templates = store.recurringTemplates

        let initial = LoanDraft(loan: loan)
        var edit = initial
        edit.payers.rows.append(PayersDraft.Row(recurringId: matteo.id, kind: .fixed, text: "150,00"))
        #expect(await store.saveLoan(edit, editing: loan, initial: initial))
        #expect(try Self.amount(store, elisa.id) == 5_188)
        #expect(try Self.amount(store, matteo.id) == 15_000)

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina") == loan)
        #expect(store.recurringTemplates == templates)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").payers.count == 2)
        #expect(try Self.amount(store, elisa.id) == 5_188)
    }

    @Test("⌘Z on a new home deletes it and puts its loan back where it was; redo makes it again, and the steps after it follow")
    func undoNewHome() async throws {
        let store = try await TestStore.make()
        #expect(await store.saveLoan(try Self.draft(name: "Mutuo"), editing: nil, initial: try Self.draft(name: "Mutuo")))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let loan = try Self.loan(store, "Mutuo")
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        home.owners = Self.halves()
        home.loanId = loan.id
        #expect(await store.createAsset(home))
        #expect(manager.undoActionName == String(localized: "Add Home"))
        let made = try #require(store.assets.first)
        var edit = AssetDraft(asset: made)
        edit.loanId = loan.id
        edit.name = "Casa al mare"
        #expect(await store.updateAsset(made, draft: edit))

        manager.undo()
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.isEmpty)
        #expect(try Self.loan(store, "Mutuo") == loan)

        manager.redo()
        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        let again = try #require(store.assets.first)
        #expect(again.id != made.id)
        #expect(again.name == "Casa al mare")
        #expect(again.owners == made.owners)
        #expect(try Self.loan(store, "Mutuo").assetId == again.id)

        manager.undo()
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(store.assets.isEmpty)
    }

    @Test("A new home another loan was put on since stays: the core refuses, nothing changes and the step goes")
    func undoNewHomeInUse() async throws {
        let store = try await TestStore.make()
        #expect(await store.saveLoan(try Self.draft(name: "Mutuo"), editing: nil, initial: try Self.draft(name: "Mutuo")))
        let manager = try LedgerHistoryTests.attachManager(to: store)
        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        #expect(await store.createAsset(home))
        let made = try #require(store.assets.first)
        let vault = try #require(store.currentVault)
        // As another Mac's change comes in: with no step here.
        #expect(await store.apply([.setLoanAsset(loanId: try Self.loan(store, "Mutuo").id, assetId: made.id)], in: vault.id))

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        #expect(store.assets == [made])
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
    }

    @Test("Owners set for the first time are taken back; a loan taken off its home with owners of its own leaves no step")
    func undoOwners() async throws {
        let store = try await TestStore.make()
        let terms = Self.kitchen(firstDue: try TestDay.fromToday(10))
        #expect(await store.createLoan(name: "Cucina", note: nil, terms: terms, payment: .none))
        let manager = try LedgerHistoryTests.attachManager(to: store)

        #expect(!(try Self.loan(store, "Cucina").ownersSet))
        let unset = try Self.loan(store, "Cucina")
        #expect(await store.setLoanOwners(unset, owners: unset.owners))
        #expect(try Self.loan(store, "Cucina").ownersSet)
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina") == unset)
        manager.redo()
        await store.settle()

        // Set once, a change of theirs can be put back.
        let confirmed = try Self.loan(store, "Cucina")
        let both = [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)]
        #expect(await store.setLoanOwners(confirmed, owners: both))
        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.loan(store, "Cucina").owners == confirmed.owners)

        var home = AssetDraft(today: Date(), owner: "matteo")
        home.value = "100.000,00"
        home.owners = Self.halves()
        home.loanId = confirmed.id
        #expect(await store.createAsset(home))
        let onHome = try Self.loan(store, "Cucina")
        let initial = LoanDraft(loan: onHome)
        var off = initial
        off.assetId = nil
        #expect(await store.saveLoan(off, editing: onHome, initial: initial))
        #expect(!manager.canUndo)
    }
}
