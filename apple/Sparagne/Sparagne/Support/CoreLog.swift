import Foundation
import OSLog
import SparagneCore

/// The trace of what fails where the screen has a fallback instead of an
/// alert: a read of the core, a request to the server, a file.
///
/// In Console, or `log show --predicate 'subsystem == "it.oghma.sparagne"'`.
nonisolated enum CoreLog {
    /// What the failure is about: the log's category.
    enum Category: String, Sendable {
        case core, sync, files, keychain, preferences, notifications, app
    }

    private static let subsystem = Bundle.main.bundleIdentifier ?? "it.oghma.sparagne"

    /// Logs that what is named `read` failed. The code of the core or the
    /// server is public; the message may name what is in the vault, so it
    /// stays private. What the core refuses, like a loan's terms still being
    /// typed, is a notice, as what the server does or its silence; a database
    /// that cannot be read, and any other failure, is an error.
    static func failed(_ read: String, _ error: any Error, in category: Category = .core) {
        let code = (error as? DomainError)?.code ?? (error as? ServerError)?.code ?? "unexpected"
        let level: OSLogType = code == "storage_error" || code == "unexpected" ? .error : .default
        let detail = String(describing: error)
        Logger(subsystem: subsystem, category: category.rawValue)
            .log(level: level, "\(read, privacy: .public) failed: \(code, privacy: .public) \(detail, privacy: .private)")
    }

    /// `try?` that leaves a trace: what `work` returns, or `nil` with the
    /// error logged under `read`.
    @discardableResult
    static func attempt<T>(_ read: String, in category: Category = .core, _ work: () throws -> T) -> T? {
        do {
            return try work()
        } catch {
            failed(read, error, in: category)
            return nil
        }
    }
}
