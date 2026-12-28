import AppKit
import Observation
import SparagneCore
import UserNotifications

/// What is due, outside the window: the count on the Dock icon, always, and a
/// notification a day at most, for who turns it on in Settings. Both are
/// about every vault of this Mac, not the one on screen alone.
///
/// The notifications are left with the system ahead of time, which delivers
/// them with Sparagne closed too. This follows the store rather than a view,
/// since the app goes on syncing with its window closed.
@Observable
final class DueReminders {
    static let shared = DueReminders()

    static let enabledKey = "dueReminders"
    static let knownKey = "dueRemindersKnown"
    static let plannedKey = "dueRemindersPlanned"

    /// The Settings toggle, kept between launches.
    private(set) var isOn: Bool
    /// The system does not let the app notify: it said no when the toggle was
    /// turned on, or the permission was taken back in System Settings since.
    private(set) var isRefused = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authorize: @MainActor () async -> Bool
    @ObservationIgnored private let isDenied: @MainActor () async -> Bool
    @ObservationIgnored private let schedule: @MainActor ([DueNotice]) -> Void
    @ObservationIgnored private var memory: ReminderMemory
    /// What was last left with the system; `nil` before this launch's first.
    @ObservationIgnored private var scheduled: [DueNotice]?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The tests pass their own `authorize`, `isDenied` and `schedule`: the
    /// real ones ask the user and the system.
    init(
        defaults: UserDefaults = .standard,
        authorize: @escaping @MainActor () async -> Bool = { await DueNotification.authorize() },
        isDenied: @escaping @MainActor () async -> Bool = { await DueNotification.isDenied() },
        schedule: @escaping @MainActor ([DueNotice]) -> Void = { DueNotification.schedule($0) }
    ) {
        self.defaults = defaults
        self.authorize = authorize
        self.isDenied = isDenied
        self.schedule = schedule
        isOn = defaults.bool(forKey: Self.enabledKey)
        memory = ReminderMemory(
            known: Set(defaults.stringArray(forKey: Self.knownKey) ?? []),
            planned: defaults.dictionary(forKey: Self.plannedKey) as? [String: NaiveDate] ?? [:]
        )
    }

    /// Turning it on asks the system first, and stays off if it refuses.
    func setOn(_ on: Bool) async {
        let allowed = on ? await authorize() : false
        isOn = allowed
        isRefused = on && !allowed
        defaults.set(isOn, forKey: Self.enabledKey)
    }

    /// Reads the permission again: it changes in System Settings, with nobody
    /// telling the app. The toggle stays as the user left it, so allowing the
    /// notifications there is enough to have them back.
    func checkPermission() async {
        guard isOn || isRefused else { return }
        let denied = await isDenied()
        // Turned off meanwhile, there is nothing to warn about.
        guard isOn || isRefused, denied != isRefused else { return }
        isRefused = denied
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
                refresh(from: store)
            }
        }
        // Back in front, the window shows what is due: nothing left to notify.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if LaunchOptions.database == nil { DueNotification.clearDelivered() }
                self.refresh(from: store)
            }
        }
    }

    /// Now, and again after every change of the store that may have moved
    /// what is due: a write to the vault on screen, a sync of any, a vault
    /// made, deleted or no longer writable.
    private func follow(_ store: AppStore) {
        withObservationTracking {
            _ = (store.recurring, store.allocation, store.vaults, store.readOnlyVaultIds, store.changesFromSync, isOn, isRefused)
        } onChange: {
            // Called before the change lands: the next turn reads it.
            Task { @MainActor in self.follow(store) }
        }
        refresh(from: store)
    }

    /// Reads every vault off the main actor. A read that fails leaves the
    /// badge and the notifications as they are.
    private func refresh(from store: AppStore) {
        reading?.cancel()
        reading = Task {
            let clock = ReminderClock(Date())
            guard let outlook = await store.dueOutlook(at: clock), !Task.isCancelled else { return }
            NSApp.dockTile.badgeLabel = outlook.badge
            // A demo database is not the user's money.
            guard LaunchOptions.database == nil else { return }
            await checkPermission()
            guard !Task.isCancelled else { return }
            remind(about: outlook, at: clock, isWatching: NSApp.isActive)
        }
    }

    /// Leaves with the system the notifications `outlook` asks for, if they
    /// are not those it has already (`ReminderMemory`).
    func remind(about outlook: DueOutlook, at clock: ReminderClock, isWatching: Bool) {
        let before = memory
        let notices = memory.plan(for: outlook, at: clock, enabled: isOn && !isRefused, isWatching: isWatching)
        if memory != before {
            defaults.set(memory.known.sorted(), forKey: Self.knownKey)
            defaults.set(memory.planned, forKey: Self.plannedKey)
        }
        guard notices != scheduled else { return }
        scheduled = notices
        schedule(notices)
    }
}

/// The system's side of the reminders. Local notifications need no
/// entitlement, in the sandbox either; a click on one opens the app, which is
/// all it has to do. Off the main actor: the system answers on a queue of its
/// own.
nonisolated enum DueNotification {
    /// Whether the user lets the app notify, asking the first time. The badge
    /// is asked for too, or the system could take the Dock's away.
    static func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { granted, error in
                if let error { CoreLog.failed("allow notifications", error, in: .notifications) }
                continuation.resume(returning: granted)
            }
        }
    }

    /// Whether the user does not let the app notify, without asking.
    static func isDenied() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus == .denied)
            }
        }
    }

    /// The app's own page in System Settings, under Notifications.
    static var systemSettings: URL? {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        return URL(string: Bundle.main.bundleIdentifier.map { "\(pane)?id=\($0)" } ?? pane)
    }

    /// `notices` in place of every notification not delivered yet: the app
    /// has no others.
    @MainActor
    static func schedule(_ notices: [DueNotice]) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        for notice in notices {
            guard let arrival = notice.arrival else { continue }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Waiting for a decision")
            content.body = body(of: notice)
            let trigger = UNCalendarNotificationTrigger(dateMatching: arrival, repeats: false)
            center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: trigger)) { @Sendable error in
                if let error { CoreLog.failed("schedule a reminder", error, in: .notifications) }
            }
        }
    }

    /// Takes the ones delivered out of Notification Center.
    static func clearDelivered() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// Counts only: a notification may be read over a shoulder.
    @MainActor
    static func body(of notice: DueNotice) -> String {
        var parts: [String] = []
        if notice.recurring > 0 { parts.append(SummaryText.todo(.dueRecurring(count: notice.recurring))) }
        if notice.allocations > 0 { parts.append(AllocationText.toShareOut(notice.allocations)) }
        if notice.installments > 0 { parts.append(SummaryText.todo(.dueInstallments(count: notice.installments))) }
        return parts.joined(separator: " \u{00B7} ")
    }
}
