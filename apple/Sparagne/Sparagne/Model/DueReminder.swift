import Foundation
import SparagneCore

/// What waits for a decision in the vault on screen, period by period: the
/// count on the Dock icon, and what the daily notification compares.
struct DueItems: Equatable, Sendable {
    /// A name for each recurring period, the same at every load.
    let recurring: Set<String>
    /// The allocation plan's period, one at most.
    let allocation: Set<String>

    /// The same count as the top bar's pill and the Riparto tab's together
    /// (`AppStore.actionableDueCount`, `actionableAllocationCount`): none on a
    /// vault the account only reads, where nothing can be decided.
    init(periods: [DuePeriod], pending: PendingAllocation?, isReadOnly: Bool) {
        recurring = isReadOnly ? [] : Set(periods.map { "recurring|\($0.template.id)|\($0.date)" })
        allocation = isReadOnly ? [] : Set([pending].compactMap(\.self).map { "allocation|\($0.planId)|\($0.periodDate)" })
    }

    var all: Set<String> { recurring.union(allocation) }
    var count: Int { recurring.count + allocation.count }

    /// The Dock icon's badge, `nil` for none.
    var badge: String? { count > 0 ? count.formatted(.number) : nil }
}

/// When to notify: only for a period not seen yet, and once a day at most.
struct ReminderMemory: Equatable {
    /// The periods the user has seen, in the window or in a notification.
    var known: Set<String> = []
    /// The day of the last notification.
    var lastNotified: NaiveDate?

    /// Whether to notify about `items` now, remembering the answer.
    ///
    /// With the app in front (`isWatching`) the window already says it, and
    /// with the reminders off nothing is missed by not saying it: both count
    /// the periods as seen, so turning the reminders on or leaving the app
    /// brings no notification about an old backlog. A period that falls due
    /// after the day's notification stays unseen and is in the next day's.
    mutating func shouldNotify(about items: DueItems, today: NaiveDate, enabled: Bool, isWatching: Bool) -> Bool {
        let all = items.all
        guard enabled, !isWatching else {
            known = all
            return false
        }
        // A period decided and back again (an undo) is new once more.
        known.formIntersection(all)
        guard !all.isSubset(of: known), lastNotified != today else { return false }
        known = all
        lastNotified = today
        return true
    }
}
