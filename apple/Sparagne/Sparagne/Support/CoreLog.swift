import Foundation
import OSLog
import SparagneCore

/// The trace of a core read that fails where the screen has a fallback instead of an alert.
///
/// In Console, or `log show --predicate 'subsystem == "it.oghma.sparagne"'`.
nonisolated enum CoreLog {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "it.oghma.sparagne",
        category: "core"
    )

    /// Logs that the read named `read` failed. The core's code is public;
    /// its message may name what is in the vault, so it stays private. What
    /// the core refuses, like a loan's terms still being typed, is a notice;
    /// a database that cannot be read is an error.
    static func failed(_ read: String, _ error: any Error) {
        let code = (error as? DomainError)?.code ?? "unexpected"
        let level: OSLogType = code == "storage_error" || code == "unexpected" ? .error : .default
        let detail = String(describing: error)
        logger.log(level: level, "\(read, privacy: .public) failed: \(code, privacy: .public) \(detail, privacy: .private)")
    }

    /// `try?` that leaves a trace: what `work` returns, or `nil` with the
    /// error logged under `read`.
    static func attempt<T>(_ read: String, _ work: () throws -> T) -> T? {
        do {
            return try work()
        } catch {
            failed(read, error)
            return nil
        }
    }
}
