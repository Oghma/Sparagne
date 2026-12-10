import Foundation
import SparagneCore

/// Turning a recurring template into another kind: expense, income, refund
/// or a transfer between two wallets.
///
/// A patch never changes the kind (`RecurringPatch`), so the template is
/// archived and a copy of the other kind takes over from the first period
/// after the last one decided, executed or skipped: no period comes due
/// twice. Its runs stay with the archived template.
nonisolated enum RecurringKindChange {
    /// Why a template cannot change kind now.
    enum Refusal: Error, Equatable, Sendable {
        /// Periods are waiting: they would not move to the copy.
        case pendingPeriods
        /// A paused template has a past period it never decided before the
        /// last one it did: the copy starts after that one, and would never
        /// bring it back. Only a resumed template lists it, to be decided.
        case periodsBehindPaused
        /// The owner left the vault: the copy could not name them.
        case ownerLeft
        case readOnly
        case archived
        /// No period is left before the schedule's end.
        case noPeriodsLeft
        /// A loan records its installments through it: the copy would leave
        /// the loan on the archived template.
        case linkedToLoan
        /// The target is the kind it already has.
        case sameKind
        /// A transfer needs a wallet to take the money from, and the
        /// template has none.
        case needsSourceWallet
        /// A transfer needs a destination other than its source.
        case needsDestination

        /// What the inspector's menu says under its greyed item, and the
        /// alert when the change is asked for anyway.
        var reason: String {
            switch self {
            case .pendingPeriods: String(localized: "Record or skip the pending periods first")
            case .periodsBehindPaused: String(localized: "Resume it, then record or skip its pending periods")
            case .ownerLeft: String(localized: "Its owner is no longer a member")
            case .readOnly: String(localized: "This vault is shared with you to read, not to change.")
            case .archived: String(localized: "Restore the template first")
            case .noPeriodsLeft: String(localized: "No periods left before its end")
            case .linkedToLoan: String(localized: "It records a loan's installments: unlink it from the loan first")
            case .sameKind: String(localized: "It already is of that kind")
            case .needsSourceWallet: String(localized: "Give it a wallet first: a transfer takes the money from one")
            case .needsDestination: String(localized: "Pick the wallet the transfer goes to, other than its own")
            }
        }
    }

    /// The kind the copy takes when none is asked for: the other of expense
    /// and income. A refund turns into an expense, a transfer into an expense
    /// too.
    static func otherKind(of kind: TransactionKind) -> TransactionKind {
        kind == .income ? .expense : .income
    }

    /// Whether `template` can be turned into `target` at all, before its
    /// periods are looked at: the kind is another, and a transfer has its
    /// two different wallets (`toWalletId` is the destination asked for).
    static func refusal(of template: RecurringView, to target: TransactionKind, toWalletId: Uuid?) -> Refusal? {
        if target == template.kind { return .sameKind }
        guard target == .transferWallet else { return nil }
        if template.walletId == nil { return .needsSourceWallet }
        if toWalletId == nil || toWalletId == template.walletId { return .needsDestination }
        return nil
    }

    /// The first occurrence of `schedule` after the latest date in `decided`
    /// (the schedule's first when nothing is decided), `nil` when none is
    /// left before its end. An occurrence date, so the copy's series is the
    /// template's, an interval above one included.
    ///
    /// The core lists the occurrences on or after a day, so the latest
    /// decided date comes back first while it still is one; a date the
    /// schedule no longer has, edited since, does not.
    static func start(of schedule: Schedule, decided: Set<NaiveDate>) -> NaiveDate? {
        let latest = decided.max()
        let ahead = (try? scheduleOccurrences(schedule: schedule, from: latest ?? schedule.startDate, limit: 2)) ?? []
        guard let latest else { return ahead.first }
        return ahead.first { $0 > latest }
    }

    /// `schedule` starting on `start`, its end and cadence kept.
    static func schedule(_ schedule: Schedule, startingOn start: NaiveDate) -> Schedule {
        var moved = schedule
        moved.startDate = start
        return moved
    }

    /// The command that creates `template`'s copy: `target` (the other of
    /// expense and income when none is given), with the same amount, wallet,
    /// envelope, category, note and cadence, from `start`. `owner` is what
    /// the command names, `nil` for the author (`AppStore.explicitPerson`).
    ///
    /// A transfer copy keeps the wallet as its source, takes `toWalletId`
    /// as its destination, and leaves the envelope, category and owner
    /// behind: the core refuses them on one. A copy that comes from a
    /// transfer has no envelope or category either (Unallocated, none), and
    /// the caller names no owner for it: it is the author's.
    static func copy(
        of template: RecurringView,
        to target: TransactionKind? = nil,
        toWalletId: Uuid? = nil,
        startingOn start: NaiveDate,
        owner: String?
    ) -> Command {
        let kind = target ?? otherKind(of: template.kind)
        let toTransfer = kind == .transferWallet
        return .createRecurring(
            transactionKind: kind,
            amount: template.amount,
            walletId: template.walletId,
            flowId: toTransfer ? nil : template.flowId,
            category: toTransfer ? nil : template.category,
            note: template.note,
            schedule: schedule(template.schedule, startingOn: start),
            owner: toTransfer ? nil : owner,
            toWalletId: toTransfer ? toWalletId : nil
        )
    }
}
