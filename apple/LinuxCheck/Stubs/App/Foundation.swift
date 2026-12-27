import Foundation

// Small pieces of Foundation that Linux does not have.

nonisolated enum ListFormatter {
    static func localizedString(byJoining strings: [String]) -> String {
        strings.formatted(.list(type: .and))
    }
}

nonisolated extension URL {
    // No sandbox here: nothing is ever scoped.
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}

/// Foundation's own on Linux writes `88.888…` as `88,889` whatever
/// `maximumFractionDigits` says: the number is rounded before it gets there,
/// half to even as on macOS.
nonisolated final class NumberFormatter: Foundation.NumberFormatter, @unchecked Sendable {
    override func string(from number: NSNumber) -> String? {
        var exact = (number as? NSDecimalNumber)?.decimalValue ?? Decimal(number.doubleValue)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, maximumFractionDigits, .bankers)
        return super.string(from: rounded as NSDecimalNumber)
    }
}

/// Midnight: Linux has the typed notifications but not this one.
nonisolated struct CalendarDayChanged: NotificationCenter.AsyncMessage {
    typealias Subject = Calendar
    static var name: Notification.Name { Notification.Name("NSCalendarDayChangedNotification") }
}

nonisolated extension NotificationCenter.MessageIdentifier
where Self == NotificationCenter.BaseMessageIdentifier<CalendarDayChanged> {
    static var calendarDayChanged: Self { .init() }
}
