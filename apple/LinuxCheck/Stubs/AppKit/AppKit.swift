@_exported import Foundation

// What `AppDelegate` answers a quit with. No application runs here.

@MainActor
public final class NSApplication {
    public enum TerminateReply: Sendable { case terminateCancel, terminateNow, terminateLater }

    public static let shared = NSApplication()

    public func reply(toApplicationShouldTerminate shouldTerminate: Bool) {}
}

@MainActor public var NSApp: NSApplication { .shared }

@MainActor public protocol NSApplicationDelegate: AnyObject {}
