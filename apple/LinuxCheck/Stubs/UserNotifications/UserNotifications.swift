@_exported import Foundation

// The notifications the app posts, going nowhere and never allowed.

public struct UNAuthorizationOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let badge = UNAuthorizationOptions(rawValue: 1 << 0)
    public static let alert = UNAuthorizationOptions(rawValue: 1 << 2)
}

public enum UNAuthorizationStatus: Int, Sendable { case notDetermined, denied, authorized, provisional }

public final class UNNotificationSettings: Sendable {
    public var authorizationStatus: UNAuthorizationStatus { .denied }
}

public class UNNotificationContent {
    fileprivate init() {}
    public fileprivate(set) var titleText = ""
    public fileprivate(set) var bodyText = ""
}

public final class UNMutableNotificationContent: UNNotificationContent {
    public override init() {}
    public var title: String { get { titleText } set { titleText = newValue } }
    public var body: String { get { bodyText } set { bodyText = newValue } }
}

public class UNNotificationTrigger {}

public final class UNCalendarNotificationTrigger: UNNotificationTrigger {
    public init(dateMatching: DateComponents, repeats: Bool) {}
}

public final class UNNotificationRequest {
    public init(identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?) {}
}

public final class UNUserNotificationCenter: Sendable {
    private static let shared = UNUserNotificationCenter()
    public static func current() -> UNUserNotificationCenter { shared }

    public func requestAuthorization(
        options: UNAuthorizationOptions, completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        completionHandler(false, nil)
    }

    public func getNotificationSettings(completionHandler: @escaping @Sendable (UNNotificationSettings) -> Void) {
        completionHandler(UNNotificationSettings())
    }

    public func removeAllPendingNotificationRequests() {}
    public func removeAllDeliveredNotifications() {}

    public func add(_ request: UNNotificationRequest, withCompletionHandler: (@Sendable ((any Error)?) -> Void)?) {}
}
