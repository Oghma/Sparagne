import AppKit
import Observation
import SparagneCore
import UserNotifications

/// What is due, outside the window: the count on the Dock icon, always, and a
/// notification a day at most, for who turns it on in Settings.
///
/// It follows the store rather than a view, since the app goes on syncing
/// with its window closed.
@Observable
final class DueReminders {
    static let shared = DueReminders()

    static let enabledKey = "dueReminders"
    static let knownKey = "dueRemindersKnown"
    static let lastKey = "dueRemindersLast"

    /// The Settings toggle, kept between launches.
    private(set) var isOn: Bool
    /// The system said no when the toggle was last turned on.
    private(set) var isRefused = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authorize: @MainActor () async -> Bool
    @ObservationIgnored private let deliver: @MainActor (DueItems) -> Void
    @ObservationIgnored private var memory: ReminderMemory
    @ObservationIgnored private var started = false

    /// The tests pass their own `authorize` and `deliver`: the real ones ask
    /// the user.
    init(
        defaults: UserDefaults = .standard,
        authorize: @escaping @MainActor () async -> Bool = { await DueNotification.authorize() },
        deliver: @escaping @MainActor (DueItems) -> Void = { DueNotification.deliver($0) }
    ) {
        self.defaults = defaults
        self.authorize = authorize
        self.deliver = deliver
        isOn = defaults.bool(forKey: Self.enabledKey)
        memory = ReminderMemory(
            known: Set(defaults.stringArray(forKey: Self.knownKey) ?? []),
            lastNotified: defaults.string(forKey: Self.lastKey)
        )
    }

    /// Turning it on asks the system first, and stays off if it refuses.
    func setOn(_ on: Bool) async {
        let allowed = on ? await authorize() : false
        isOn = allowed
        isRefused = on && !allowed
        defaults.set(isOn, forKey: Self.enabledKey)
    }

    /// Follows `store` for the rest of the launch, called once it is open.
    func start(_ store: AppStore) {
        guard !started else { return }
        started = true
        follow(store)
        // The core works out what is due from its own clock, at every load:
        // an app left open overnight has to load again to know.
        Task {
            for await _ in NotificationCenter.default.messages(of: Calendar.self, for: .calendarDayChanged) {
                await store.reload()
            }
        }
        // Back in front, the window shows what is due: nothing left to notify.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { self.refresh(from: store) }
        }
    }

    /// Now, and again after every change of what it read.
    private func follow(_ store: AppStore) {
        withObservationTracking {
            refresh(from: store)
        } onChange: {
            // Called before the change lands: the next turn reads it.
            Task { @MainActor in self.follow(store) }
        }
    }

    private func refresh(from store: AppStore) {
        // Nothing loaded is not nothing due.
        guard store.snapshot != nil else {
            NSApp.dockTile.badgeLabel = nil
            return
        }
        let items = DueItems(periods: store.duePeriods, pending: store.pendingAllocation, isReadOnly: store.isReadOnly)
        NSApp.dockTile.badgeLabel = items.badge
        // A demo database is not the user's money.
        guard LaunchOptions.database == nil else { return }
        remind(about: items, today: CoreDate.day(Date()), isWatching: NSApp.isActive)
    }

    /// Notifies about `items` if it is time to (`ReminderMemory`).
    func remind(about items: DueItems, today: NaiveDate, isWatching: Bool) {
        let before = memory
        let notify = memory.shouldNotify(about: items, today: today, enabled: isOn, isWatching: isWatching)
        if memory != before {
            defaults.set(memory.known.sorted(), forKey: Self.knownKey)
            defaults.set(memory.lastNotified, forKey: Self.lastKey)
        }
        if notify { deliver(items) }
    }
}

/// The system's side of the reminders. Local notifications need no
/// entitlement, in the sandbox either; a click on one opens the app, which is
/// all it has to do. Off the main actor: the system answers on a queue of its
/// own.
nonisolated enum DueNotification {
    /// One identifier: a new day's notification replaces the last one.
    private static let identifier = "it.oghma.sparagne.due"

    /// Whether the user lets the app notify, asking the first time. The badge
    /// is asked for too, or the system could take the Dock's away.
    static func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Counts only: a notification may be read over a shoulder.
    @MainActor
    static func deliver(_ items: DueItems) {
        var parts: [String] = []
        if !items.recurring.isEmpty { parts.append(SummaryText.todo(.dueRecurring(count: items.recurring.count))) }
        if !items.allocation.isEmpty { parts.append(AllocationText.toShareOut(items.allocation.count)) }
        post(title: String(localized: "Waiting for a decision"), body: parts.joined(separator: " \u{00B7} "))
    }

    private static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil),
            withCompletionHandler: nil
        )
    }
}
