import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The weekly backup (`Support/AutomaticBackups.swift`): when one is due,
/// which ones go, and the files it leaves in a temporary folder.
struct AutomaticBackupsTests {
    private static func names(_ days: NaiveDate...) -> [String] { days.map(BackupRotation.fileName(on:)) }

    // MARK: - The rotation

    @Test("Only the files it names itself are the rotation's")
    func recognisesItsOwn() {
        #expect(BackupRotation.fileName(on: "2026-12-27") == "Sparagne auto 2026-12-27.sqlite")
        #expect(BackupRotation.day(of: "Sparagne auto 2026-12-27.sqlite") == "2026-12-27")
        for other in [
            "Sparagne 2026-12-27.sqlite", "Sparagne before restore 2026-12-27 10.30.15.sqlite",
            "Sparagne auto .sqlite", "Sparagne auto copia.sqlite", "Sparagne auto 2026-12-27.sqlite-wal",
            "Sparagne auto.partial", "Sparagne auto 2026-12-27 2.sqlite",
        ] {
            #expect(BackupRotation.day(of: other) == nil, "\(other)")
        }
    }

    @Test("One is due with none, and then a week after the last")
    func due() {
        #expect(BackupRotation.isDue(in: [], today: "2026-12-27"))
        // One made by hand is not one of its own.
        #expect(BackupRotation.isDue(in: ["Sparagne 2026-12-27.sqlite"], today: "2026-12-27"))
        let names = Self.names("2026-12-13", "2026-12-20")
        #expect(!BackupRotation.isDue(in: names, today: "2026-12-20"))
        #expect(!BackupRotation.isDue(in: names, today: "2026-12-26"))
        #expect(BackupRotation.isDue(in: names, today: "2026-12-27"))
        #expect(BackupRotation.isDue(in: names, today: "2027-03-01"))
    }

    @Test("The last four stay, whatever else is in the folder")
    func expired() {
        let names = Self.names("2026-12-20", "2026-11-22", "2026-12-06", "2026-11-29", "2026-12-13", "2026-11-15")
        #expect(BackupRotation.expired(in: names + ["Sparagne 2020-01-01.sqlite"], today: "2026-12-20")
            == Self.names("2026-11-22", "2026-11-15"))
        #expect(BackupRotation.expired(in: Array(names.prefix(4)), today: "2026-12-20").isEmpty)
    }

    @Test("A backup dated in the future neither holds the next one back nor outlives it")
    func clockWasWrong() {
        let names = Self.names("2031-01-01", "2026-12-06", "2026-12-13")
        #expect(BackupRotation.last(in: names, today: "2026-12-20") == "2026-12-13")
        #expect(BackupRotation.isDue(in: names, today: "2026-12-20"))
        let more = names + Self.names("2026-12-20", "2026-12-27")
        #expect(BackupRotation.expired(in: more, today: "2026-12-27") == Self.names("2031-01-01"))
    }

    // MARK: - On disk

    private static func folder() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "sparagne-auto-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }

    @Test("Week after week it leaves the last four, each a database that opens")
    func rotates() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await TestStore.make()
        let backups = AutomaticBackups(defaults: try TestStore.defaults(), folder: folder, core: store.core)
        await backups.runIfDue()
        #expect(backups.last == TestDay.today)
        let first = BackupRotation.fileName(on: TestDay.today)
        #expect(Self.files(in: folder) == [first])

        // The same day and six days later: not due.
        await backups.runIfDue(today: try TestDay.fromToday(6))
        #expect(Self.files(in: folder) == [first])

        for week in 1...4 { await backups.runIfDue(today: try TestDay.fromToday(7 * week)) }
        let expected = try (1...4).map { BackupRotation.fileName(on: try TestDay.fromToday(7 * $0)) }
        #expect(Self.files(in: folder) == expected)
        #expect(backups.failure == nil)

        let newest = folder.appending(path: try #require(expected.last))
        let candidate = try await DatabaseRestore.check(newest)
        defer { candidate.discard() }
        #expect(candidate.vaultNames == ["Casa"])
    }

    @Test("On by itself; turned off it makes none, and stays off at the next launch")
    func toggle() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try TestStore.defaults()
        #expect(AutomaticBackups(defaults: defaults, folder: folder).isOn)

        let store = try await TestStore.make()
        let backups = AutomaticBackups(defaults: defaults, folder: folder, core: store.core)
        await backups.setOn(false)
        await backups.runIfDue()
        #expect(Self.files(in: folder).isEmpty)
        #expect(!AutomaticBackups(defaults: defaults, folder: folder).isOn)
    }

    @Test("A database without vaults is not backed up")
    func emptyDatabase() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let backups = AutomaticBackups(defaults: try TestStore.defaults(), folder: folder, core: try CoreActor.inMemory())
        await backups.runIfDue()
        #expect(Self.files(in: folder).isEmpty)
        #expect(backups.last == nil)
        #expect(backups.failure == nil)
    }

    @Test("A backup that cannot be written says why, and takes no older one away")
    func failure() async throws {
        let folder = Self.folder()
        // A file where the folder has to be.
        try Data().write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await TestStore.make()
        let backups = AutomaticBackups(defaults: try TestStore.defaults(), folder: folder, core: store.core)
        await backups.runIfDue()
        #expect(backups.failure?.isEmpty == false)
        #expect(backups.last == nil)
    }
}
