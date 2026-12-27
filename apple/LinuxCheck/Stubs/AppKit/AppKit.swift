@_exported import Foundation

// What `AppDelegate` answers a quit with, and what `DueReminders` reads and
// writes. No application runs here.

@MainActor
public final class NSApplication {
    public enum TerminateReply: Sendable { case terminateCancel, terminateNow, terminateLater }

    public static let shared = NSApplication()
    public nonisolated static let didBecomeActiveNotification =
        Notification.Name("NSApplicationDidBecomeActiveNotification")

    public let dockTile = NSDockTile()
    public var isActive: Bool { false }

    public func reply(toApplicationShouldTerminate shouldTerminate: Bool) {}
}

@MainActor
public final class NSDockTile {
    public var badgeLabel: String?
}

@MainActor public var NSApp: NSApplication { .shared }

@MainActor public protocol NSApplicationDelegate: AnyObject {}
