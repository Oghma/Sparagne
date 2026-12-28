import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The count on the Dock icon and the notifications left with the system
/// (`DueOutlook`, `ReminderMemory`, `DueReminders`).
struct DueReminderTests {
    private static let morning = ReminderClock(today: "2026-10-05", isPastHour: false)
    private static let noon = ReminderClock(today: "2026-10-05", isPastHour: true)

    private static func rent(_ day: NaiveDate) -> DueItem { DueItem(kind: .recurring, source: "rent", date: day) }
    private static func gym(_ day: NaiveDate) -> DueItem { DueItem(kind: .recurring, source: "gym", date: day) }
    private static func plan(_ day: NaiveDate) -> DueItem { DueItem(kind: .allocation, source: "plan", date: day) }

    /// Each notice as `day: recurring + allocations`.
    private static func told(_ notices: [DueNotice]) -> [String] {
        notices.map { "\($0.day): \($0.recurring) + \($0.allocations)" }
    }

    /// A memory `#expect` can ask in place: a mutating call is refused there.
    private final class Planner {
        var memory = ReminderMemory()

        func plan(for outlook: DueOutlook, at clock: ReminderClock, enabled: Bool, isWatching: Bool) -> [DueNotice] {
            memory.plan(for: outlook, at: clock, enabled: enabled, isWatching: isWatching)
        }
    }

    /// The lists of notifications left with the system, one after the other.
    private final class Left {
        var notices: [[DueNotice]] = []
    }

    // MARK: - What is due

    @Test("The badge is the number of periods waiting, and goes away at zero")
    func badge() {
        #expect(DueOutlook(waiting: [Self.rent("2026-10-01"), Self.rent("2026-10-02"), Self.plan("2026-10-01")]).badge == "3")
        #expect(DueOutlook(ahead: [Self.rent("2026-11-01")]).badge == nil)
    }

    @Test("Every vault is read, on screen or not, but those only read")
    func everyVault() async throws {
        let store = try await RecurringFixture.store()
        try await RecurringFixture.dailyExpense(store, note: "Rent", amount: 100)
        let first = try #require(store.currentVault).id
        let clock = ReminderClock(today: TestDay.today, isPastHour: true)
        let alone = try #require(await store.dueOutlook(at: clock))
        #expect(alone.waiting.count == store.actionableDueCount + store.actionableAllocationCount)
        #expect(alone.waiting.count == 3)

        await store.createVault(name: "Other", walletName: "Cash", openingBalance: 0)
        #expect(store.actionableDueCount == 0)
        #expect(await store.dueOutlook(at: clock) == alone)
        try await RecurringFixture.dailyExpense(store, note: "Gym")
        #expect(try #require(await store.dueOutlook(at: clock)).waiting.count == 6)

        store.setReadOnlyVaults([first])
        #expect(try #require(await store.dueOutlook(at: clock)).waiting.count == 3)
    }

    @Test("The days ahead hold what will fall due, allocations included, up to the last day looked at")
    func ahead() async throws {
        let store = try await RecurringFixture.store()
        let template = try await RecurringFixture.dailyExpense(store)
        let today = TestDay.today
        let clock = ReminderClock(today: today, isPastHour: true)
        let gym = try #require(await store.dueOutlook(at: clock))
        #expect(gym.waiting.count == 3)
        #expect(gym.ahead.count == DueOutlook.days - 1)
        #expect(gym.ahead.map(\.date).max() == clock.lastDay)

        // One recorded leaves what waits, and not what is ahead.
        await store.executeRecurring(template.id, periodDate: today)
        let recorded = try #require(await store.dueOutlook(at: clock))
        #expect(recorded.waiting == gym.waiting.filter { $0.date != today })
        #expect(recorded.ahead == gym.ahead)

        await store.perform(
            .createAllocationPlan(
                schedule: Schedule(frequency: .daily, interval: 7, startDate: today, endDate: nil),
                lines: [AllocationLine(flowId: try await Self.flow(in: store), rule: .percent(basisPoints: 1_000))]
            )
        )
        #expect(store.presentedError == nil)
        let both = try #require(await store.dueOutlook(at: clock))
        #expect(both.waiting.filter { $0.kind == .allocation }.map(\.date) == [today])
        #expect(both.ahead.filter { $0.kind == .allocation }.count == 8)

        // A savings plan: today's installment waits, the next months' are ahead.
        #expect(await store.createHolding(HoldingOperationStoreTests.fund()))
        let fund = try #require(store.holdings.first)
        var plan = HoldingPlanDraft(today: today)
        plan.amount = "100"
        #expect(await store.setHoldingPlan(try plan.plan().get(), of: fund))
        let saving = try #require(await store.dueOutlook(at: clock))
        #expect(saving.waiting.filter { $0.kind == .installment } == [DueItem(kind: .installment, source: fund.id, date: today)])
        #expect((1...2).contains(saving.ahead.count { $0.kind == .installment }))
        #expect(saving.waiting.count == store.actionableDueCount + store.actionableAllocationCount + store.actionableInstallmentCount)
    }

    private static func flow(in store: AppStore) async throws -> Uuid {
        await store.createEnvelope(name: "Food", mode: .unlimited, allowNegative: false, openingAllocation: 0)
        return try TestStore.flow("Food", in: store).id
    }

    // MARK: - Which notifications

    @Test("One a day, with how many fall due that day, at nine")
    func onePerDay() throws {
        let outlook = DueOutlook(ahead: [
            Self.rent("2026-11-01"), Self.gym("2026-10-06"), Self.rent("2026-10-06"), Self.plan("2026-10-06"),
        ])
        let planner = Planner()
        let notices = planner.plan(for: outlook, at: Self.noon, enabled: true, isWatching: true)
        #expect(Self.told(notices) == ["2026-10-06: 2 + 1", "2026-11-01: 1 + 0"])
        #expect(notices.map(\.id) == ["it.oghma.sparagne.due.2026-10-06", "it.oghma.sparagne.due.2026-11-01"])
        let arrival = try #require(notices[0].arrival)
        #expect([arrival.year, arrival.month, arrival.day, arrival.hour] == [2026, 10, 6, 9])
        #expect(arrival.minute == nil)

        // Planned again, nothing changes.
        let before = planner.memory
        #expect(planner.plan(for: outlook, at: Self.noon, enabled: true, isWatching: true) == notices)
        #expect(planner.memory == before)
    }

    @Test("A period of every day stays within what macOS keeps for an app")
    func withinTheSystemsLimit() throws {
        var outlook = DueOutlook(waiting: [Self.rent("2026-10-05")])
        for day in 1..<DueOutlook.days { outlook.ahead.insert(Self.rent(try #require(NaiveDay.adding(day, to: "2026-10-05")))) }
        for clock in [Self.morning, Self.noon] {
            let planner = Planner()
            #expect(planner.plan(for: outlook, at: clock, enabled: true, isWatching: false).count <= 64)
        }
        #expect(Self.noon.lastDay == outlook.ahead.map(\.date).max())
    }

    @Test("A period is told on its day and never again, whether the app was open or not")
    func toldOnce() {
        let planner = Planner()
        let before = DueOutlook(ahead: [Self.rent("2026-10-05")])
        let yesterday = ReminderClock(today: "2026-10-04", isPastHour: true)
        #expect(Self.told(planner.plan(for: before, at: yesterday, enabled: true, isWatching: false)) == ["2026-10-05: 1 + 0"])

        // Past midnight it waits, and its notification is still to come.
        let due = DueOutlook(waiting: [Self.rent("2026-10-05")])
        #expect(Self.told(planner.plan(for: due, at: Self.morning, enabled: true, isWatching: false)) == ["2026-10-05: 1 + 0"])
        // Past nine it has been told.
        #expect(planner.plan(for: due, at: Self.noon, enabled: true, isWatching: false).isEmpty)
        #expect(planner.plan(for: due, at: ReminderClock(today: "2026-10-06", isPastHour: false), enabled: true, isWatching: false).isEmpty)
    }

    @Test("What a sync brings already due is told at the next nine, with what falls due that day")
    func lateArrival() {
        let planner = Planner()
        let outlook = DueOutlook(waiting: [Self.rent("2026-10-01")], ahead: [Self.gym("2026-10-06")])
        #expect(Self.told(planner.plan(for: outlook, at: Self.noon, enabled: true, isWatching: false)) == ["2026-10-06: 2 + 0"])
        planner.memory = ReminderMemory()
        #expect(
            Self.told(planner.plan(for: outlook, at: Self.morning, enabled: true, isWatching: false))
                == ["2026-10-05: 1 + 0", "2026-10-06: 1 + 0"]
        )
    }

    @Test("What was on screen, or due before the reminders were turned on, is not told")
    func alreadySeen() {
        let outlook = DueOutlook(waiting: [Self.rent("2026-10-05"), Self.plan("2026-10-01")])
        let planner = Planner()
        #expect(planner.plan(for: outlook, at: Self.morning, enabled: true, isWatching: true).isEmpty)
        #expect(planner.plan(for: outlook, at: Self.morning, enabled: true, isWatching: false).isEmpty)

        planner.memory = ReminderMemory()
        #expect(planner.plan(for: outlook, at: Self.morning, enabled: false, isWatching: false).isEmpty)
        #expect(planner.plan(for: outlook, at: Self.morning, enabled: true, isWatching: false).isEmpty)
    }

    @Test("A period decided takes its notification away, and one undone brings it back")
    func decided() {
        let planner = Planner()
        let due = DueOutlook(waiting: [Self.rent("2026-10-05")])
        #expect(planner.plan(for: due, at: Self.noon, enabled: true, isWatching: true).isEmpty)
        #expect(planner.plan(for: DueOutlook(), at: Self.noon, enabled: true, isWatching: false).isEmpty)
        #expect(Self.told(planner.plan(for: due, at: Self.noon, enabled: true, isWatching: false)) == ["2026-10-06: 1 + 0"])
    }

    @Test("Nine o'clock is the Mac's own")
    func clock() throws {
        var rome = Calendar(identifier: .gregorian)
        rome.timeZone = try #require(TimeZone(identifier: "Europe/Rome"))
        let before = try #require(CoreDate.date("2026-10-05T06:59:59Z"))
        #expect(ReminderClock(before, calendar: rome) == Self.morning)
        #expect(ReminderClock(before.addingTimeInterval(1), calendar: rome) == Self.noon)
        #expect(Self.morning.next == "2026-10-05")
        #expect(Self.noon.next == "2026-10-06")
    }

    // MARK: - The toggle

    @Test("Off until turned on, and still off when the system refuses")
    func toggle() async throws {
        let defaults = try TestStore.defaults()
        let refused = DueReminders(defaults: defaults, authorize: { false }, schedule: { _ in })
        #expect(!refused.isOn)
        await refused.setOn(true)
        #expect(!refused.isOn)
        #expect(refused.isRefused)

        let allowed = DueReminders(defaults: defaults, authorize: { true }, schedule: { _ in })
        await allowed.setOn(true)
        #expect(allowed.isOn)
        #expect(!allowed.isRefused)
        #expect(DueReminders(defaults: defaults, authorize: { true }, schedule: { _ in }).isOn)
    }

    @Test("The system gets the list once until it changes, an empty one when turned off")
    func scheduledOnChange() async throws {
        let left = Left()
        let reminders = DueReminders(defaults: try TestStore.defaults(), authorize: { true }, schedule: { left.notices.append($0) })
        let outlook = DueOutlook(ahead: [Self.rent("2026-10-06")])
        await reminders.setOn(true)
        reminders.remind(about: outlook, at: Self.noon, isWatching: true)
        reminders.remind(about: outlook, at: Self.noon, isWatching: false)
        #expect(left.notices.map(Self.told) == [["2026-10-06: 1 + 0"]])
        await reminders.setOn(false)
        reminders.remind(about: outlook, at: Self.noon, isWatching: true)
        #expect(left.notices.map(Self.told) == [["2026-10-06: 1 + 0"], []])
    }

    @Test("Permission taken back in System Settings: a warning and nothing scheduled, until it is given again")
    func permissionTakenBack() async throws {
        let left = Left()
        let system = Permission()
        let reminders = DueReminders(
            defaults: try TestStore.defaults(), authorize: { true }, isDenied: { system.isDenied },
            schedule: { left.notices.append($0) }
        )
        let outlook = DueOutlook(ahead: [Self.rent("2026-10-06")])
        // Never turned on, there is nothing to warn about.
        system.isDenied = true
        await reminders.checkPermission()
        #expect(!reminders.isRefused)

        await reminders.setOn(true)
        reminders.remind(about: outlook, at: Self.noon, isWatching: true)
        await reminders.checkPermission()
        #expect(reminders.isRefused)
        #expect(reminders.isOn)
        reminders.remind(about: outlook, at: Self.noon, isWatching: true)
        #expect(left.notices.map(Self.told) == [["2026-10-06: 1 + 0"], []])

        system.isDenied = false
        await reminders.checkPermission()
        #expect(!reminders.isRefused)
        reminders.remind(about: outlook, at: Self.noon, isWatching: true)
        #expect(left.notices.map(Self.told) == [["2026-10-06: 1 + 0"], [], ["2026-10-06: 1 + 0"]])
    }

    private final class Permission { var isDenied = false }

    @Test("What was told with the app closed is remembered at the next launch")
    func remembered() async throws {
        let defaults = try TestStore.defaults()
        let left = Left()
        let first = DueReminders(defaults: defaults, authorize: { true }, schedule: { left.notices.append($0) })
        await first.setOn(true)
        first.remind(about: DueOutlook(ahead: [Self.rent("2026-10-05")]), at: ReminderClock(today: "2026-10-04", isPastHour: true), isWatching: true)

        let second = DueReminders(defaults: defaults, authorize: { true }, schedule: { left.notices.append($0) })
        second.remind(about: DueOutlook(waiting: [Self.rent("2026-10-05")]), at: Self.noon, isWatching: false)
        #expect(left.notices.map(Self.told) == [["2026-10-05: 1 + 0"], []])
    }

    @Test("The notification says how many of each, and names nothing")
    func words() {
        let both = DueNotice(day: "2026-10-05", items: [Self.rent("2026-10-05"), Self.gym("2026-10-05"), Self.plan("2026-10-05")])
        #expect(DueNotification.body(of: both).components(separatedBy: " \u{00B7} ").count == 2)
        #expect(!DueNotification.body(of: both).contains("rent"))
        let one = DueNotice(day: "2026-10-05", items: [Self.plan("2026-10-05")])
        #expect(DueNotification.body(of: one) == AllocationText.toShareOut(1))
        let saving = DueNotice(day: "2026-10-05", items: [DueItem(kind: .installment, source: "world", date: "2026-10-05")])
        #expect(DueNotification.body(of: saving) == SummaryText.todo(.dueInstallments(count: 1)))
    }
}
