import Foundation
import SparagneCore

/// One period that waits for a decision, or will from its date on.
nonisolated struct DueItem: Hashable, Sendable {
    enum Kind: String, Sendable { case recurring, allocation, installment }

    let kind: Kind
    /// The template's id, the allocation plan's, or that of the investment a
    /// savings plan buys.
    let source: Uuid
    let date: NaiveDate

    /// The same at every read, so a period told once is known by it.
    var id: String { "\(kind.rawValue)|\(source)|\(date)" }
}

/// What waits for a decision in every vault of this Mac, and what will soon:
/// the count on the Dock icon, and what the notifications are planned from.
nonisolated struct DueOutlook: Equatable, Sendable {
    /// How many days are looked at, today included. With one notification a
    /// day it is also the most there can be: macOS keeps 64 for an app.
    static let days = 60

    /// The periods up to today, each counted as the top bar's pill, the
    /// Riparto and the Patrimonio tab count those of the vault on screen
    /// (`AppStore.actionableDueCount`, `actionableAllocationCount`,
    /// `actionableInstallmentCount`).
    var waiting: Set<DueItem> = []
    /// Those after today.
    var ahead: Set<DueItem> = []

    /// The Dock icon's badge, `nil` for none.
    var badge: String? { waiting.isEmpty ? nil : waiting.count.formatted(.number) }
}

nonisolated extension DueOutlook {
    /// Reads every vault but the `readOnly` ones, where nothing can be
    /// decided, up to `last`. A few small queries for each: nothing of
    /// what the window loads for the vault on screen.
    init(_ core: CoreHandle, today: NaiveDate, last: NaiveDate, readOnly: Set<Uuid>) throws {
        for vault in try core.vaults() where !readOnly.contains(vault.id) {
            // Asked as of the last day, the core leaves out the periods
            // decided, those ahead too.
            for pending in try core.pendingRecurring(vaultId: vault.id, today: last) {
                for date in pending.due { add(.recurring, pending.template.id, date, today: today) }
            }
            for plan in try core.holdingInstallments(vaultId: vault.id, today: last) {
                for date in plan.due { add(.installment, plan.holdingId, date, today: today) }
            }
            // One allocation at most waits, whatever it closes with it.
            if let pending = try core.pendingAllocation(vaultId: vault.id, today: today) {
                add(.allocation, pending.planId, pending.periodDate, today: today)
            }
            if let plan = try core.allocationPlan(vaultId: vault.id), plan.enabled {
                let dates = try scheduleOccurrences(schedule: plan.schedule, from: today, limit: UInt32(Self.days))
                for date in dates where date > today && date <= last {
                    add(.allocation, plan.id, date, today: today)
                }
            }
        }
    }

    private mutating func add(_ kind: DueItem.Kind, _ source: Uuid, _ date: NaiveDate, today: NaiveDate) {
        let item = DueItem(kind: kind, source: source, date: date)
        if date <= today { waiting.insert(item) } else { ahead.insert(item) }
    }
}

/// The day, and whether its notification has gone out already.
struct ReminderClock: Equatable {
    /// When in the day the notifications arrive, on the Mac's own clock.
    static let hour = 9

    let today: NaiveDate
    let isPastHour: Bool

    init(today: NaiveDate, isPastHour: Bool) {
        self.today = today
        self.isPastHour = isPastHour
    }

    init(_ now: Date, calendar: Calendar = .current) {
        self.init(
            today: CoreDate.day(now, timeZone: calendar.timeZone),
            isPastHour: calendar.component(.hour, from: now) >= Self.hour
        )
    }

    /// The last day the outlook reads up to.
    var lastDay: NaiveDate { NaiveDay.adding(DueOutlook.days - 1, to: today) ?? today }

    /// The day of the next notification there can still be.
    var next: NaiveDate { isPastHour ? NaiveDay.adding(1, to: today) ?? today : today }

    /// Whether the notification of `day` has gone out.
    func hasPassed(_ day: NaiveDate) -> Bool { day < next }
}

extension AppStore {
    /// What waits and will wait in every vault this Mac may write to, the
    /// one on screen or not; `nil` when one could not be read.
    func dueOutlook(at clock: ReminderClock) async -> DueOutlook? {
        let (today, last, readOnly) = (clock.today, clock.lastDay, readOnlyVaultIds)
        return await quietly("dueOutlook") {
            try await core.read { try DueOutlook($0, today: today, last: last, readOnly: readOnly) }
        }
    }
}

/// One day's notification: how many periods it tells about, never which.
struct DueNotice: Equatable {
    let day: NaiveDate
    let recurring: Int
    let allocations: Int
    let installments: Int

    init(day: NaiveDate, items: [DueItem]) {
        self.day = day
        recurring = items.count { $0.kind == .recurring }
        allocations = items.count { $0.kind == .allocation }
        installments = items.count { $0.kind == .installment }
    }

    /// The day's own, so planning it again replaces it.
    var id: String { "it.oghma.sparagne.due.\(day)" }

    /// When it arrives, on the Mac's own clock.
    var arrival: DateComponents? {
        guard let parts = NaiveDay.components(day) else { return nil }
        return DateComponents(
            calendar: Calendar(identifier: .gregorian),
            year: parts.year, month: parts.month, day: parts.day, hour: ReminderClock.hour
        )
    }
}

/// Which notifications to leave with the system, which delivers them with
/// Sparagne closed too: one a day, about each period once.
struct ReminderMemory: Equatable {
    /// The waiting periods the user has seen, in the window or in a
    /// notification.
    var known: Set<String> = []
    /// The day each period is told on, as last planned.
    var planned: [String: NaiveDate] = [:]

    /// The notifications from now on, by day, in place of any planned
    /// before; remembers which period each tells about.
    ///
    /// A period ahead is told on its day. One already waiting that nobody has
    /// seen, brought by a sync while the app was behind, is told at the next
    /// chance. With the app in front (`isWatching`) the window says what
    /// waits, and with the reminders off nothing is missed by not saying it:
    /// both count it as seen, so turning the reminders on or leaving the app
    /// brings no notification about an old backlog.
    mutating func plan(for outlook: DueOutlook, at clock: ReminderClock, enabled: Bool, isWatching: Bool) -> [DueNotice] {
        let waiting = Set(outlook.waiting.map(\.id))
        if enabled, !isWatching {
            known.formUnion(planned.filter { clock.hasPassed($0.value) }.keys)
            // A period decided and back again (an undo) is new once more.
            known.formIntersection(waiting)
        } else {
            known = waiting
        }
        planned = [:]
        guard enabled else { return [] }
        var days: [NaiveDate: [DueItem]] = [:]
        for item in outlook.waiting where !known.contains(item.id) { days[clock.next, default: []].append(item) }
        for item in outlook.ahead { days[item.date, default: []].append(item) }
        for (day, items) in days {
            for item in items { planned[item.id] = day }
        }
        return days.map { DueNotice(day: $0.key, items: $0.value) }.sorted { $0.day < $1.day }
    }
}
