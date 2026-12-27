import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// A template turned into the other kind, and a template without a wallet in
/// a vault of several, against the real core. Every assertion reads what
/// the core holds after the command.
struct RecurringKindStoreTests {
    private static func template(_ store: AppStore, _ id: Uuid) throws -> RecurringView {
        try #require(store.recurringTemplates.first { $0.id == id })
    }

    /// Every period of `template` still due, recorded or skipped one by one.
    private static func decideAll(_ store: AppStore, _ template: RecurringView) async {
        for (index, date) in store.dueDates(of: template.id).enumerated() {
            if index == 0 {
                await store.executeRecurring(template.id, periodDate: date)
            } else {
                await store.perform(.skipRecurring(recurringId: template.id, periodDate: date))
            }
        }
        #expect(store.dueDates(of: template.id).isEmpty)
    }

    // MARK: - The change

    @Test("The template is archived and its copy of the other kind, for the same owner, starts after the last period decided")
    func expenseBecomesIncome() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store, until: try TestDay.fromToday(30), owner: "elisa")
        await Self.decideAll(store, gym)
        #expect(await store.recurringKindStart(gym.id) == .success(try TestDay.fromToday(1)))
        let before = try await TestStore.outbox(store)

        let id = try #require(await store.changeRecurringKind(gym.id))

        #expect(store.presentedError == nil)
        #expect(try Self.template(store, gym.id).archived)
        let copy = try Self.template(store, id)
        #expect(copy.kind == .income)
        #expect(copy.owner == "elisa")
        #expect(copy.enabled)
        #expect(!copy.archived)
        #expect(copy.schedule == Schedule(frequency: .daily, interval: 1, startDate: try TestDay.fromToday(1), endDate: try TestDay.fromToday(30)))
        // No period comes due twice: the copy's first is tomorrow.
        #expect(store.pendingRecurringItems.isEmpty)
        // One batch: the archive and the copy, each its own command.
        #expect(try await TestStore.outbox(store) == before + 2)
    }

    @Test("An income with nothing decided becomes an expense from the schedule's first period")
    func incomeBecomesExpense() async throws {
        let store = try await RecurringFixture.store()
        let start = try TestDay.fromToday(10)
        let salary = try #require(await store.createRecurring(
            kind: .income,
            amount: 240_000,
            walletId: nil,
            flowId: nil,
            category: "Salary",
            note: "Payroll",
            schedule: Schedule(frequency: .monthly(day: 27), interval: 1, startDate: start, endDate: nil)
        ))
        let first = try #require(try RecurringFixture.core(Self.template(store, salary).schedule, start, 1).first)

        let id = try #require(await store.changeRecurringKind(salary))

        let copy = try Self.template(store, id)
        #expect(copy.kind == .expense)
        #expect(copy.walletId == nil)
        #expect(copy.owner == "tester")
        #expect(copy.schedule == Schedule(frequency: .monthly(day: 27), interval: 1, startDate: first, endDate: nil))
    }

    @Test("A paused template's copy is paused too, and takes over the periods it never decided")
    func pausedStaysPaused() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        await store.executeRecurring(gym.id, periodDate: try TestDay.fromToday(-2))
        await store.setRecurringEnabled(gym.id, false)
        // Paused, nothing is due: yesterday and today wait for it to run.
        #expect(store.pendingRecurringItems.isEmpty)
        let before = try await TestStore.outbox(store)

        let id = try #require(await store.changeRecurringKind(gym.id))

        #expect(store.presentedError == nil)
        let copy = try Self.template(store, id)
        let yesterday = try TestDay.fromToday(-1)
        #expect(!copy.enabled)
        #expect(copy.schedule.startDate == yesterday)
        #expect(try await TestStore.outbox(store) == before + 3)

        // Resumed, the copy has the two periods the template had left.
        await store.setRecurringEnabled(id, true)
        #expect(store.dueDates(of: id) == [yesterday, TestDay.today])
    }

    @Test("A paused template with a period never decided before its last one decided keeps the kind until it is resumed and decided")
    func pausedWithAnEarlierPeriodLeft() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        // Today recorded from the due sheet, the two days before left, then
        // paused: a copy from tomorrow would never bring those two back.
        await store.executeRecurring(gym.id, periodDate: TestDay.today)
        await store.setRecurringEnabled(gym.id, false)
        #expect(await store.recurringKindStart(gym.id) == .failure(.periodsBehindPaused))
        let before = try await TestStore.outbox(store)

        #expect(await store.changeRecurringKind(gym.id) == nil)

        #expect(store.presentedError?.message == RecurringKindChange.Refusal.periodsBehindPaused.reason)
        #expect(!(try Self.template(store, gym.id).archived))
        #expect(store.recurringTemplates.count == 1)
        #expect(try await TestStore.outbox(store) == before)
        store.presentedError = nil

        // Resumed, they are waiting like any period; decided, the kind changes.
        await store.setRecurringEnabled(gym.id, true)
        #expect(await store.recurringKindStart(gym.id) == .failure(.pendingPeriods))
        await store.perform(.skipRecurring(recurringId: gym.id, periodDate: try TestDay.fromToday(-2)))
        await store.perform(.skipRecurring(recurringId: gym.id, periodDate: try TestDay.fromToday(-1)))
        #expect(await store.recurringKindStart(gym.id) == .success(try TestDay.fromToday(1)))
    }

    // MARK: - Refused

    @Test("Periods waiting keep the kind, and nothing is written")
    func refusedWhilePending() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        #expect(await store.recurringKindStart(gym.id) == .failure(.pendingPeriods))
        let before = try await TestStore.outbox(store)

        #expect(await store.changeRecurringKind(gym.id) == nil)

        #expect(store.presentedError?.message == RecurringKindChange.Refusal.pendingPeriods.reason)
        #expect(!(try Self.template(store, gym.id).archived))
        #expect(store.recurringTemplates.count == 1)
        #expect(try await TestStore.outbox(store) == before)
        // One period left waiting is enough.
        store.presentedError = nil
        await store.perform(.skipRecurring(recurringId: gym.id, periodDate: try TestDay.fromToday(-2)))
        await store.perform(.skipRecurring(recurringId: gym.id, periodDate: try TestDay.fromToday(-1)))
        #expect(await store.recurringKindStart(gym.id) == .failure(.pendingPeriods))
    }

    @Test("An owner who left the vault keeps the kind")
    func refusedForAnOwnerWhoLeft() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store, owner: "elisa")
        await Self.decideAll(store, gym)
        store.setVaultMembers([try #require(store.currentVault).id: ["tester", "bob"]])

        #expect(await store.recurringKindStart(gym.id) == .failure(.ownerLeft))
        #expect(await store.changeRecurringKind(gym.id) == nil)
        #expect(!(try Self.template(store, gym.id).archived))
    }

    @Test("A vault only read, an archived template and a schedule with no period left keep the kind")
    func otherRefusals() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store, until: try TestDay.fromToday(-1))
        await Self.decideAll(store, gym)
        #expect(await store.recurringKindStart(gym.id) == .failure(.noPeriodsLeft))

        let rent = try await RecurringFixture.dailyExpense(store, note: "Rent")
        await store.perform(.archiveRecurring(recurringId: rent.id))
        #expect(await store.recurringKindStart(rent.id) == .failure(.archived))

        store.setReadOnlyVaults([try #require(store.currentVault).id])
        #expect(await store.recurringKindStart(gym.id) == .failure(.readOnly))
        #expect(await store.changeRecurringKind(gym.id) == nil)
        #expect(store.presentedError?.code == "forbidden")
    }

    // MARK: - No wallet with several

    @Test("A template without a wallet warns once the vault has a second one, where the core refuses to record it")
    func lacksWalletWithSeveral() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        #expect(!store.lacksWallet(gym))
        #expect(store.defaultWalletId == nil)

        await store.createWallet(name: "Contanti", openingBalance: 0)
        #expect(store.wallets.count == 2)
        #expect(store.lacksWallet(gym))

        await store.executeRecurring(gym.id, periodDate: try TestDay.fromToday(-2))
        #expect(store.presentedError != nil)
        #expect(store.dueDates(of: gym.id).count == 3)
        store.presentedError = nil

        // A new template lands on the default wallet now, and so does a
        // duplicate of one without.
        let wallet = try #require(store.defaultWalletId)
        #expect(RecurringDraft(today: TestDay.today, walletId: store.defaultWalletId).walletId == wallet)
        #expect(RecurringDraft(duplicating: gym, today: TestDay.today, defaultWalletId: store.defaultWalletId).walletId == wallet)

        await store.updateRecurring(gym.id, patch: RecurringPatch(walletId: wallet))
        #expect(!store.lacksWallet(try Self.template(store, gym.id)))
        await store.executeRecurring(gym.id, periodDate: try TestDay.fromToday(-2))
        #expect(store.presentedError == nil)
    }

    @Test("An archived template without a wallet does not warn")
    func archivedDoesNotWarn() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        await store.createWallet(name: "Contanti", openingBalance: 0)
        await store.perform(.archiveRecurring(recurringId: gym.id))
        #expect(!store.lacksWallet(try Self.template(store, gym.id)))
    }

    // MARK: - Refunds and transfers

    /// A store with two wallets and a daily expense on the first, decided.
    private static func twoWallets() async throws -> (AppStore, RecurringView, from: Uuid, to: Uuid) {
        let store = try await RecurringFixture.store()
        await store.createWallet(name: "Contanti", openingBalance: 0)
        #expect(store.wallets.count == 2)
        let from = try #require(store.wallets.first { $0.name == "Cash" }).id
        let to = try #require(store.wallets.first { $0.name == "Contanti" }).id
        let start = try #require(NaiveDay.adding(-2, to: TestDay.today))
        let id = try #require(await store.createRecurring(
            kind: .expense,
            amount: 5_000,
            walletId: from,
            flowId: nil,
            category: "Bills",
            note: "Gym",
            schedule: Schedule(frequency: .daily, interval: 1, startDate: start, endDate: try TestDay.fromToday(30)),
            owner: "elisa"
        ))
        let gym = try template(store, id)
        await decideAll(store, gym)
        return (store, gym, from, to)
    }

    @Test("An expense becomes a refund: the same fields and owner, the other kind")
    func expenseBecomesRefund() async throws {
        let (store, gym, from, _) = try await Self.twoWallets()

        let id = try #require(await store.changeRecurringKind(gym.id, to: .refund))

        let copy = try Self.template(store, id)
        #expect(copy.kind == .refund)
        #expect(copy.owner == "elisa")
        #expect(copy.walletId == from)
        #expect(copy.category == "Bills")
        #expect(copy.toWalletId == nil)
        #expect(try Self.template(store, gym.id).archived)
    }

    @Test("An expense becomes a transfer to another wallet, with no envelope, category or owner but the author's")
    func expenseBecomesTransfer() async throws {
        let (store, gym, from, to) = try await Self.twoWallets()
        #expect(await store.recurringKindStart(gym.id, to: .transferWallet) == .failure(.needsDestination))
        #expect(await store.recurringKindStart(gym.id, to: .transferWallet, toWalletId: from) == .failure(.needsDestination))

        let id = try #require(await store.changeRecurringKind(gym.id, to: .transferWallet, toWalletId: to))

        #expect(store.presentedError == nil)
        let copy = try Self.template(store, id)
        #expect(copy.kind == .transferWallet)
        #expect(copy.walletId == from)
        #expect(copy.toWalletId == to)
        #expect(copy.flowId == nil)
        #expect(copy.category == nil)
        #expect(copy.owner == "tester")
        #expect(try Self.template(store, gym.id).archived)
    }

    @Test("A transfer becomes an expense of the author's, and can be turned back")
    func transferBecomesExpense() async throws {
        let (store, gym, _, to) = try await Self.twoWallets()
        let transferId = try #require(await store.changeRecurringKind(gym.id, to: .transferWallet, toWalletId: to))
        let transfer = try Self.template(store, transferId)
        await Self.decideAll(store, transfer)
        // A member who is not the owner the template carries does not hold it back.
        store.setVaultMembers([try #require(store.currentVault).id: ["tester", "bob"]])

        let id = try #require(await store.changeRecurringKind(transferId, to: .expense))

        let back = try Self.template(store, id)
        #expect(back.kind == .expense)
        #expect(back.toWalletId == nil)
        #expect(back.walletId == transfer.walletId)
        #expect(back.owner == "tester")
    }

    @Test("A kind change to the kind it has, or to a transfer without a source wallet, is refused and writes nothing")
    func refusedTargets() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        await Self.decideAll(store, gym)
        await store.createWallet(name: "Contanti", openingBalance: 0)
        let to = try #require(store.wallets.first { $0.name == "Contanti" }).id
        let before = try await TestStore.outbox(store)

        #expect(await store.recurringKindStart(gym.id, to: .expense) == .failure(.sameKind))
        #expect(await store.recurringKindStart(gym.id, to: .transferWallet, toWalletId: to) == .failure(.needsSourceWallet))
        #expect(await store.changeRecurringKind(gym.id, to: .transferWallet, toWalletId: to) == nil)
        #expect(store.presentedError != nil)
        #expect(!(try Self.template(store, gym.id).archived))
        #expect(try await TestStore.outbox(store) == before)
    }

    @Test("A transfer template is recorded without a person, as the author's row, and moves the wallets only")
    func transferExecution() async throws {
        let (store, _, from, to) = try await Self.twoWallets()
        let id = try #require(await store.createRecurring(
            kind: .transferWallet,
            amount: 3_000,
            walletId: from,
            flowId: nil,
            category: nil,
            note: "Risparmio",
            schedule: Schedule(frequency: .monthly(day: 1), interval: 1, startDate: try TestDay.fromToday(-40), endDate: nil),
            toWalletId: to
        ))
        let saved = try Self.template(store, id)
        #expect(saved.kind == .transferWallet)
        #expect(saved.toWalletId == to)
        #expect(saved.owner == "tester")

        let due = store.dueDates(of: id)
        #expect(!due.isEmpty)
        await store.executeRecurring(id, periodDate: try #require(due.first))
        #expect(store.presentedError == nil)
        #expect(store.dueDates(of: id).count == due.count - 1)

        await store.executeAllDueRecurring()
        #expect(store.presentedError == nil)
        #expect(store.dueDates(of: id).isEmpty)
    }

    @Test("A transfer whose owner left the vault is still recorded: it names no one")
    func transferOfAPastOwner() async throws {
        let (store, _, from, to) = try await Self.twoWallets()
        let id = try #require(await store.createRecurring(
            kind: .transferWallet,
            amount: 3_000,
            walletId: from,
            flowId: nil,
            category: nil,
            note: "Risparmio",
            schedule: Schedule(frequency: .monthly(day: 1), interval: 1, startDate: try TestDay.fromToday(-40), endDate: nil),
            toWalletId: to
        ))
        // "tester" is the author, so it never counts as having left.
        store.setVaultMembers([try #require(store.currentVault).id: ["bob"]])
        let template = try Self.template(store, id)
        #expect(!store.ownerHasLeft(template))
        let date = try #require(store.dueDates(of: id).first)
        await store.executeRecurring(id, periodDate: date)
        #expect(store.presentedError == nil)
    }

    // MARK: - Undo

    @Test("⌘Z archives the copy and restores the original as it was, paused too; redo swaps them back")
    func undoRedo() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        await Self.decideAll(store, gym)
        await store.setRecurringEnabled(gym.id, false)
        let old = try Self.template(store, gym.id)
        let manager = try LedgerHistoryTests.attachManager(to: store)

        let id = try #require(await store.changeRecurringKind(gym.id))
        let copy = try Self.template(store, id)
        #expect(manager.undoActionName == String(localized: "Kind Change"))

        manager.undo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.template(store, gym.id) == old)
        #expect(try Self.template(store, id).archived)

        manager.redo()
        await store.settle()
        #expect(store.presentedError == nil)
        #expect(try Self.template(store, gym.id).archived)
        #expect(try Self.template(store, id) == copy)
        #expect(manager.canUndo)
    }

    @Test("Once a period of the copy is decided the change cannot be undone: nothing is written, and the alert says so")
    func undoStopsAtADecidedPeriod() async throws {
        let store = try await RecurringFixture.store()
        let gym = try await RecurringFixture.dailyExpense(store)
        await Self.decideAll(store, gym)
        let manager = try LedgerHistoryTests.attachManager(to: store)
        let id = try #require(await store.changeRecurringKind(gym.id))
        // The copy starts tomorrow; its first period is skipped ahead.
        await store.perform(.skipRecurring(recurringId: id, periodDate: try TestDay.fromToday(1)))
        #expect(store.presentedError == nil)
        let before = try await TestStore.outbox(store)

        manager.undo()
        await store.settle()
        #expect(store.presentedError != nil)
        #expect(try await TestStore.outbox(store) == before)
        #expect(try Self.template(store, gym.id).archived)
        #expect(!(try Self.template(store, id).archived))
        #expect(!manager.canRedo)
    }
}
