import Foundation
import SparagneCore

/// File ▸ Restore from Backup…, without its panels: a backup checked, put
/// aside, and swapped with the database at the next launch.
///
/// The swap waits for a launch because the core never closes a database it
/// has open, and SQLite, closing one whose files were replaced under it,
/// deletes the new one's `-wal` by name. Before the core opens anything there
/// is nobody to do it.
nonisolated struct DatabaseRestore: Sendable {
    /// Where the database is (`CoreActor.databaseURL()`).
    let folder: URL

    init(folder: URL) { self.folder = folder }

    /// The app's own database.
    static func ofTheApp() throws -> DatabaseRestore {
        DatabaseRestore(folder: try CoreActor.databaseURL().deletingLastPathComponent())
    }

    var database: URL { file(CoreActor.databaseName) }
    /// The checked backup, from the confirmation to the next launch.
    var pending: URL { file("restore-pending.sqlite") }
    /// Beside the database: the ones a restore replaced, and the automatic
    /// backups (`AutomaticBackups`).
    var backups: URL { folder.appending(path: "Backups", directoryHint: .isDirectory) }

    /// SQLite's two files beside a database in WAL mode. They follow it, or
    /// they would be replayed onto the one that takes its name.
    private static let sideFiles = ["-wal", "-shm"]

    private func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func side(_ url: URL, _ suffix: String) -> URL {
        url.deletingLastPathComponent().appending(path: url.lastPathComponent + suffix, directoryHint: .notDirectory)
    }

    // MARK: - Checking a backup

    /// A backup this app can open, as a copy of its own: the picked file is
    /// only read.
    struct Candidate: Identifiable, Sendable, Equatable {
        /// The folder of the copy, removed by `discard`.
        let workFolder: URL
        let copy: URL
        /// What the user picked, by name.
        let fileName: String
        let vaultNames: [String]
        /// The day of its most recent entry, over every vault.
        let lastEntry: Date?

        var id: URL { workFolder }

        func discard() { try? FileManager.default.removeItem(at: workFolder) }
    }

    /// Why a file cannot take the database's place.
    enum Refusal: Error, Equatable {
        /// Not a Sparagne database, or a damaged one, with the core's words.
        case unreadable(details: String?)
        /// Written by a newer Sparagne than this one.
        case newer

        var explanation: String {
            switch self {
            case .unreadable(let details):
                ErrorMessages.explained(
                    String(localized: "It is not a Sparagne backup, or it is damaged. Nothing was changed."),
                    details: details
                ) ?? ""
            case .newer:
                String(localized: "A newer Sparagne wrote this backup. Update Sparagne on this Mac to restore it. Nothing was changed.")
            }
        }
    }

    /// Copies `picked`, opens the copy (an older schema is migrated there),
    /// reads every vault and writes it out again as one clean file. Throws a
    /// `Refusal` for what is no usable backup, any other error for a disk
    /// that would not be read or written.
    @concurrent
    static func check(_ picked: URL) async throws -> Candidate {
        let manager = FileManager.default
        let work = manager.temporaryDirectory
            .appending(path: "Sparagne-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            let opened = work.appending(path: "picked.sqlite", directoryHint: .notDirectory)
            try manager.copyItem(at: picked, to: opened)
            // A database copied by hand while open keeps its last changes in
            // the file beside it.
            let wal = side(picked, "-wal")
            let hasWAL = exists(wal)
            if hasWAL { try manager.copyItem(at: wal, to: side(opened, "-wal")) }
            // Without that file the header says it all; asked first because
            // the core takes an empty file for a new database.
            if !hasWAL, !DatabaseHeader.isWhole(at: opened) { throw Refusal.unreadable(details: nil) }

            let copy = work.appending(path: "restore.sqlite", directoryHint: .notDirectory)
            let (names, last) = try read(opened, writing: copy)
            return Candidate(
                workFolder: work, copy: copy, fileName: picked.lastPathComponent, vaultNames: names, lastEntry: last
            )
        } catch {
            try? manager.removeItem(at: work)
            throw error
        }
    }

    private static func read(_ opened: URL, writing copy: URL) throws -> (names: [String], lastEntry: Date?) {
        do {
            let handle = try CoreHandle.open(path: opened.path(percentEncoded: false))
            let vaults = try handle.vaults()
            var last: Date?
            for vault in vaults {
                _ = try handle.snapshot(vaultId: vault.id)
                let filter = TransactionFilter(includeTransfers: true)
                let page = try handle.listTransactions(vaultId: vault.id, filter: filter, limit: 1, cursor: nil)
                if let date = page.items.first.flatMap({ CoreDate.date($0.occurredAt) }) {
                    last = max(last ?? date, date)
                }
            }
            // `VACUUM INTO` reads every page, so a damaged one shows here.
            try handle.backupTo(path: copy.path(percentEncoded: false))
            return (vaults.map(\.name), last)
        } catch let error as DomainError {
            // `Core::init`, `core/src/store.rs`.
            throw error.message.contains("is newer than this core")
                ? Refusal.newer : Refusal.unreadable(details: error.message)
        }
    }

    // MARK: - Swapping

    /// Leaves `candidate` for the next launch. Until then nothing changed.
    func schedule(_ candidate: Candidate) throws {
        let manager = FileManager.default
        // Renamed once whole: a launch never finds half of it.
        let partial = file("restore-pending.partial")
        try? manager.removeItem(at: partial)
        try manager.copyItem(at: candidate.copy, to: partial)
        try? manager.removeItem(at: pending)
        try manager.moveItem(at: partial, to: pending)
        candidate.discard()
    }

    var isScheduled: Bool { Self.exists(pending) }

    /// The database a restore put in place.
    struct Applied: Identifiable, Sendable, Equatable {
        /// The one it replaced; `nil` when there was none.
        let kept: URL?
        var id: String { kept?.path(percentEncoded: false) ?? "" }
    }

    /// Puts the scheduled backup in the database's place, moving the one there
    /// into `backups` rather than deleting it. Only before the core opens the
    /// database, with no other Sparagne running. `nil` when nothing is
    /// scheduled.
    ///
    /// When it cannot, everything goes back where it was and the backup is no
    /// longer scheduled, so the next launch does not fail again.
    func applyScheduled(now: Date = Date()) throws -> Applied? {
        guard isScheduled else { return nil }
        let manager = FileManager.default
        let kept = keptDatabase(now: now)
        var moved: [(from: URL, to: URL)] = []
        do {
            try manager.createDirectory(at: backups, withIntermediateDirectories: true)
            for suffix in [""] + Self.sideFiles {
                let from = Self.side(database, suffix)
                guard Self.exists(from) else { continue }
                let to = Self.side(kept, suffix)
                try manager.moveItem(at: from, to: to)
                moved.append((from, to))
            }
            try manager.moveItem(at: pending, to: database)
        } catch {
            for (from, to) in moved.reversed() {
                CoreLog.attempt("put the database back", in: .files) { try manager.moveItem(at: to, to: from) }
            }
            CoreLog.attempt("drop the backup that could not be restored", in: .files) {
                if Self.exists(pending) { try manager.removeItem(at: pending) }
            }
            throw error
        }
        guard Self.exists(kept) else { return Applied(kept: nil) }
        Self.fold(kept)
        return Applied(kept: kept)
    }

    /// `Backups/Sparagne before restore 2026-12-27 10.30.15.sqlite`.
    private func keptDatabase(now: Date) -> URL {
        let time = CoreDate.offset(now).prefix(19)
            .replacingOccurrences(of: "T", with: " ")
            .replacingOccurrences(of: ":", with: ".")
        var url = backups.appending(path: "Sparagne before restore \(time).sqlite", directoryHint: .notDirectory)
        var copy = 2
        while ([""] + Self.sideFiles).contains(where: { Self.exists(Self.side(url, $0)) }) {
            url = backups.appending(path: "Sparagne before restore \(time) (\(copy)).sqlite", directoryHint: .notDirectory)
            copy += 1
        }
        return url
    }

    /// Opened and closed, a database takes its side files in and is one file
    /// again. One that does not open keeps them beside it.
    private static func fold(_ database: URL) {
        guard sideFiles.contains(where: { exists(side(database, $0)) }) else { return }
        CoreLog.attempt("fold the replaced database") {
            _ = try CoreHandle.open(path: database.path(percentEncoded: false)).vaults()
        }
    }

    // MARK: - Words

    /// What restoring `candidate` does, for the alert that asks. `syncs` with
    /// an account logged in.
    ///
    /// The server keeps its log and answers a command it already has with the
    /// place it gave it, so a restored database that syncs pushes nothing
    /// twice, and pulls everything after the backup.
    static func confirmation(_ candidate: Candidate, syncs: Bool) -> String {
        var parts = [
            candidate.vaultNames.isEmpty
                ? String(localized: "\(candidate.fileName) holds no vaults.")
                : String(localized: "\(candidate.fileName) holds: \(candidate.vaultNames.formatted(.list(type: .and))).")
        ]
        if let last = candidate.lastEntry {
            parts[0] += " " + String(localized: "Its last entry is of \(last.formatted(date: .long, time: .omitted)).")
        }
        parts.append(String(localized: "It replaces every vault on this Mac, and Sparagne quits and opens again on it. The database you have now is kept in Sparagne's Backups folder."))
        parts.append(
            syncs
                ? String(localized: "The next sync brings back what the server has, the changes made after the backup included: restoring does not undo them. What was never synced stays only in the database kept.")
                : String(localized: "Changes made after the backup stay only in the database kept, except those already on a server: they come back when you log in.")
        )
        return parts.joined(separator: "\n\n")
    }
}

/// The first bytes of an SQLite file, where it says what it is
/// (https://sqlite.org/fileformat2.html#the_database_header).
nonisolated enum DatabaseHeader {
    private static let length = 100
    private static let magic = Data("SQLite format 3\0".utf8)

    /// Whether the file at `url` is an SQLite database some Sparagne wrote
    /// (`user_version` is its schema's, never 0) with no page missing.
    static func isWhole(at url: URL) -> Bool {
        CoreLog.attempt("read a backup's header", in: .files) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let header = try file.read(upToCount: length) else { return false }
            return isWhole(header: header, size: try file.seekToEnd())
        } ?? false
    }

    static func isWhole(header: Data, size: UInt64) -> Bool {
        guard header.count == length, header.starts(with: magic) else { return false }
        let bytes = [UInt8](header)
        func number(at offset: Int, bytes count: Int) -> UInt64 {
            bytes[offset..<offset + count].reduce(0) { $0 << 8 | UInt64($1) }
        }
        guard number(at: 60, bytes: 4) != 0 else { return false }
        // 1 stands for 65,536, which two bytes cannot say.
        let pageSize = number(at: 16, bytes: 2) == 1 ? 65_536 : number(at: 16, bytes: 2)
        // The page count is right only when the two counters agree.
        guard number(at: 24, bytes: 4) == number(at: 92, bytes: 4) else { return true }
        return size >= pageSize * number(at: 28, bytes: 4)
    }
}
