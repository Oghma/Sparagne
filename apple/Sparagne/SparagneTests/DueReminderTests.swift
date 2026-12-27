import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The count on the Dock icon and the daily notification (`DueItems`,
/// `ReminderMemory`, `DueReminders`).
struct DueReminderTests {
    private static let rent = RecurringFixture.template("rent")

    private static func items(_ days: [NaiveDate], allocation: NaiveDate? = nil, isReadOnly: Bool = false) -> DueItems {
        DueItems(
            periods: days.map { DuePeriod(template: rent, date: $0) },
            pending: allocation.map { PendingAllocation(planId: "plan", periodDate: $0, missed: 2) },
            isReadOnly: isReadOnly
        )
    }

    /// The notifications that would have gone out.
    private final class Sent {
        var items: [DueItems] = []
    }

    // MARK: - The badge

    @Test("The badge counts every recurring period and the allocation once, and goes away at zero")
    func badge() {
        #expect(Self.items(["2026-10-01", "2026-10-02"], allocation: "2026-10-01").count == 3)
        #expect(Self.items(["2026-10-01"]).badge == "1")
        #expect(Self.items([]).badge == nil)
    }

    @Test("A vault only read has nothing to decide")
    func readOnly() {
        #expect(Self.items(["2026-10-01"], allocation: "2026-10-01", isReadOnly: true).count == 0)
    }

    @Test("The badge is the top bar's count")
    func sameAsThePill() async throws {
        let store = try await RecurringFixture.store()
        try await RecurringFixture.dailyExpense(store, note: "Rent", amount: 100)
        let items = DueItems(periods: store.duePeriods, pending: store.pendingAllocation, isReadOnly: store.isReadOnly)
        #expect(items.count == store.actionableDueCount + store.actionableAllocationCount)
        #expect(items.count == 3)
    }

    // MARK: - When to notify

    @Test("A period is notified once, and a second one the same day waits for the next")
    func onceADay() {
        var memory = ReminderMemory()
        let one = Self.items(["2026-10-01"])
        let two = Self.items(["2026-10-01", "2026-10-02"])
        do { let notifies = memory.shouldNotify(about: one, today: "2026-10-02", enabled: true, isWatching: false); #expect(notifies) }
        do { let notifies = memory.shouldNotify(about: one, today: "2026-10-02", enabled: true, isWatching: false); #expect(!notifies) }
        do { let notifies = memory.shouldNotify(about: two, today: "2026-10-02", enabled: true, isWatching: false); #expect(!notifies) }
        do { let notifies = memory.shouldNotify(about: two, today: "2026-10-03", enabled: true, isWatching: false); #expect(notifies) }
        do { let notifies = memory.shouldNotify(about: two, today: "2026-10-04", enabled: true, isWatching: false); #expect(!notifies) }
    }

    @Test("What was on screen, or due before the reminders were turned on, is not notified")
    func alreadySeen() {
        var memory = ReminderMemory()
        let seen = Self.items(["2026-10-01"], allocation: "2026-10-01")
        do { let notifies = memory.shouldNotify(about: seen, today: "2026-10-01", enabled: true, isWatching: true); #expect(!notifies) }
        do { let notifies = memory.shouldNotify(about: seen, today: "2026-10-02", enabled: true, isWatching: false); #expect(!notifies) }

        memory = ReminderMemory()
        do { let notifies = memory.shouldNotify(about: seen, today: "2026-10-01", enabled: false, isWatching: false); #expect(!notifies) }
        do { let notifies = memory.shouldNotify(about: seen, today: "2026-10-01", enabled: true, isWatching: false); #expect(!notifies) }
    }

    @Test("Deciding a period notifies nothing")
    func fewer() {
        var memory = ReminderMemory(known: Self.items(["2026-10-01", "2026-10-02"]).all, lastNotified: "2026-10-01")
        do { let notifies = memory.shouldNotify(about: Self.items(["2026-10-02"]), today: "2026-10-02", enabled: true, isWatching: false); #expect(!notifies) }
        do { let notifies = memory.shouldNotify(about: Self.items([]), today: "2026-10-02", enabled: true, isWatching: false); #expect(!notifies) }
    }

    // MARK: - The toggle

    @Test("Off until turned on, and still off when the system refuses")
    func toggle() async throws {
        let defaults = try TestStore.defaults()
        let refused = DueReminders(defaults: defaults, authorize: { false }, deliver: { _ in })
        #expect(!refused.isOn)
        await refused.setOn(true)
        #expect(!refused.isOn)
        #expect(refused.isRefused)

        let allowed = DueReminders(defaults: defaults, authorize: { true }, deliver: { _ in })
        await allowed.setOn(true)
        #expect(allowed.isOn)
        #expect(!allowed.isRefused)
        #expect(DueReminders(defaults: defaults, authorize: { true }, deliver: { _ in }).isOn)
    }

    @Test("The day's notification is remembered at the next launch")
    func remembered() async throws {
        let defaults = try TestStore.defaults()
        let sent = Sent()
        let first = DueReminders(defaults: defaults, authorize: { true }, deliver: { sent.items.append($0) })
        await first.setOn(true)
        first.remind(about: Self.items(["2026-10-01"]), today: "2026-10-01", isWatching: false)
        #expect(sent.items.count == 1)

        let second = DueReminders(defaults: defaults, authorize: { true }, deliver: { sent.items.append($0) })
        second.remind(about: Self.items(["2026-10-01"]), today: "2026-10-01", isWatching: false)
        second.remind(about: Self.items(["2026-10-01"]), today: "2026-10-02", isWatching: false)
        #expect(sent.items.count == 1)
    }
}
