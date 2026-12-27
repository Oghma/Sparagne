import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// Restore from Backup (`Support/DatabaseRestore.swift`) on databases in
/// temporary folders: what is refused, what is swapped and what is kept, and
/// what a sync does to a restored database.
struct DatabaseRestoreTests {
    // MARK: - Fixtures

    /// A fresh folder in the temporary directory, removed by the caller.
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "sparagne-restore-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// A backup at `url` of a database with the vault `name`.
    private static func backup(of name: String, at url: URL) async throws {
        let store = try await TestStore.make(vault: name)
        try await VaultExporter.backup(core: store.core, to: url)
    }

    private static func vaults(at url: URL) throws -> [String] {
        try CoreHandle.open(path: url.path(percentEncoded: false)).vaults().map(\.name)
    }

    private static func files(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
    }

    /// The refusal of the file at `url`.
    private static func refusal(of url: URL) async throws -> DatabaseRestore.Refusal {
        try #require(await #expect(throws: DatabaseRestore.Refusal.self) { try await DatabaseRestore.check(url) })
    }

    // MARK: - Checking

    @Test("A backup is described by its vaults and its last entry, and the picked file is left as it was")
    func describesABackup() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let picked = folder.appending(path: "Copia.sqlite")
        try await Self.backup(of: "Casa", at: picked)
        let before = try Data(contentsOf: picked)

        let candidate = try await DatabaseRestore.check(picked)
        defer { candidate.discard() }
        #expect(candidate.fileName == "Copia.sqlite")
        #expect(candidate.vaultNames == ["Casa"])
        #expect(try CoreDate.day(#require(candidate.lastEntry)) == TestDay.today)
        #expect(try Self.vaults(at: candidate.copy) == ["Casa"])
        #expect(try Data(contentsOf: picked) == before)
        #expect(try Self.files(in: folder) == ["Copia.sqlite"])
    }

    @Test("An empty file, a text and another program's database are refused")
    func refusesForeignFiles() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let picked = folder.appending(path: "x.sqlite")

        // The core alone would make a new database of the first.
        for content in [Data(), Data("date,amount\n2026-01-01,12".utf8)] {
            try content.write(to: picked)
            #expect(try await Self.refusal(of: picked) == .unreadable(details: nil))
        }

        // A real SQLite file whose schema is not one of ours.
        try await Self.backup(of: "Casa", at: picked)
        try Self.setSchemaVersion(0, at: picked)
        #expect(try await Self.refusal(of: picked) == .unreadable(details: nil))
    }

    @Test("A backup cut short or with a page written over is refused")
    func refusesDamage() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let picked = folder.appending(path: "x.sqlite")
        try await Self.backup(of: "Casa", at: picked)
        let whole = try Data(contentsOf: picked)

        try whole.prefix(whole.count / 2).write(to: picked)
        #expect(try await Self.refusal(of: picked) == .unreadable(details: nil))

        // The whole size, every page after the first garbage.
        var garbled = whole
        garbled.replaceSubrange(4096..., with: Data(repeating: 0xAA, count: whole.count - 4096))
        try garbled.write(to: picked)
        let refusal = try await Self.refusal(of: picked)
        guard case .unreadable(let details?) = refusal else {
            Issue.record("refused as \(refusal)")
            return
        }
        #expect(!details.isEmpty)
        #expect(refusal.explanation.contains(details))
    }

    @Test("A backup of a newer Sparagne says to update, not that it is damaged")
    func refusesNewer() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let picked = folder.appending(path: "x.sqlite")
        try await Self.backup(of: "Casa", at: picked)
        try Self.setSchemaVersion(99, at: picked)
        #expect(try await Self.refusal(of: picked) == .newer)
    }

    @Test("A refusal leaves nothing in the temporary folder")
    func refusalCleansUp() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let picked = folder.appending(path: "x.sqlite")
        try Data("no".utf8).write(to: picked)
        let work = try await DatabaseRestore.check(Self.backedUp(in: folder))
        work.discard()
        #expect(!FileManager.default.fileExists(atPath: work.workFolder.path(percentEncoded: false)))
        _ = try await Self.refusal(of: picked)
    }

    private static func backedUp(in folder: URL) async throws -> URL {
        let url = folder.appending(path: "ok.sqlite")
        try await backup(of: "Casa", at: url)
        return url
    }

    /// `PRAGMA user_version`, four bytes of the header.
    private static func setSchemaVersion(_ version: UInt8, at url: URL) throws {
        var data = try Data(contentsOf: url)
        data.replaceSubrange(60..<64, with: [0, 0, 0, version])
        try data.write(to: url)
    }

    // MARK: - Swapping

    private static func kept(_ outcome: DatabaseRestore.Outcome?) -> URL? {
        guard case .restored(let applied) = outcome else { return nil }
        return applied.kept
    }

    @Test("Nothing scheduled, nothing swapped")
    func nothingScheduled() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let restore = DatabaseRestore(folder: folder)
        try await Self.backup(of: "Ora", at: restore.database)
        #expect(!restore.isScheduled)
        #expect(restore.applyScheduled() == nil)
        #expect(try Self.files(in: folder) == [CoreActor.databaseName])
    }

    @Test("Scheduling changes nothing; the next launch swaps the files and keeps the old database, its last changes included")
    func swaps() async throws {
        // The database as a killed app leaves it: its changes still in the
        // `-wal`, copied while the core has it open.
        let live = try Self.folder()
        let folder = try Self.folder()
        defer { [live, folder].forEach(Self.remove) }
        let restore = DatabaseRestore(folder: folder)
        let core = CoreActor(handle: try CoreHandle.open(path: live.appending(path: "live.sqlite").path(percentEncoded: false)))
        try await core.createVault(name: "Ora")
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(
                at: live.appending(path: "live.sqlite\(suffix)"),
                to: folder.appending(path: CoreActor.databaseName + suffix)
            )
        }

        let candidate = try await DatabaseRestore.check(Self.backedUp(in: live))
        try restore.schedule(candidate)
        #expect(restore.isScheduled)
        #expect(!FileManager.default.fileExists(atPath: candidate.workFolder.path(percentEncoded: false)))
        #expect(try Self.files(in: folder).contains(CoreActor.databaseName + "-wal"))

        let now = try #require(Calendar.current.date(from: DateComponents(
            year: 2026, month: 12, day: 27, hour: 10, minute: 30, second: 15
        )))
        let kept = try #require(Self.kept(restore.applyScheduled(now: now)))
        #expect(kept.lastPathComponent == "Sparagne before restore 2026-12-27 10.30.15.sqlite")
        // One file: the changes beside it went in.
        #expect(try Self.files(in: restore.backups) == [kept.lastPathComponent])
        #expect(try Self.files(in: folder) == ["Backups", CoreActor.databaseName])
        #expect(try Self.vaults(at: kept) == ["Ora"])
        #expect(try Self.vaults(at: restore.database) == ["Casa"])
        #expect(!restore.isScheduled)

        // And back again, in the same second: neither copy is overwritten.
        try restore.schedule(try await DatabaseRestore.check(kept))
        let again = try #require(Self.kept(restore.applyScheduled(now: now)))
        #expect(again != kept)
        #expect(try Self.vaults(at: restore.database) == ["Ora"])
        #expect(try Self.vaults(at: again) == ["Casa"])
        #expect(try Self.vaults(at: kept) == ["Ora"])
    }

    @Test("Without a database there is nothing to keep")
    func swapsIntoAnEmptyFolder() async throws {
        let folder = try Self.folder()
        let source = try Self.folder()
        defer { [folder, source].forEach(Self.remove) }
        let restore = DatabaseRestore(folder: folder)
        try restore.schedule(try await DatabaseRestore.check(Self.backedUp(in: source)))
        #expect(restore.applyScheduled() == .restored(DatabaseRestore.Applied(kept: nil)))
        #expect(try Self.vaults(at: restore.database) == ["Casa"])
    }

    @Test("A swap that cannot be done leaves the database where it was, and is not tried again")
    func failedSwap() async throws {
        let folder = try Self.folder()
        let source = try Self.folder()
        defer { [folder, source].forEach(Self.remove) }
        let restore = DatabaseRestore(folder: folder)
        try await Self.backup(of: "Ora", at: restore.database)
        try restore.schedule(try await DatabaseRestore.check(Self.backedUp(in: source)))
        // A file where the folder of the copies has to be.
        try Data().write(to: folder.appending(path: "Backups", directoryHint: .notDirectory))

        guard case .notRestored(let details?) = restore.applyScheduled() else {
            Issue.record("not refused")
            return
        }
        #expect(DatabaseRestore.notRestored(details: details).contains(details))
        #expect(try Self.vaults(at: restore.database) == ["Ora"])
        #expect(!restore.isScheduled)
        #expect(restore.applyScheduled() == nil)
    }

    /// A folder with the database "Ora", its last changes still in its `-wal`,
    /// and the backup "Casa" scheduled over it.
    private static func scheduled(in folder: URL) async throws -> DatabaseRestore {
        let source = try Self.folder()
        defer { remove(source) }
        let restore = DatabaseRestore(folder: folder)
        let live = source.appending(path: "live.sqlite")
        let core = CoreActor(handle: try CoreHandle.open(path: live.path(percentEncoded: false)))
        try await core.createVault(name: "Ora")
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(
                at: source.appending(path: "live.sqlite\(suffix)"),
                to: folder.appending(path: CoreActor.databaseName + suffix)
            )
        }
        try restore.schedule(try await DatabaseRestore.check(backedUp(in: source)))
        return restore
    }

    /// What `restore` does when no file can take the database's place.
    private static func blocked(_ restore: DatabaseRestore) -> DatabaseRestore {
        let database = restore.database
        return DatabaseRestore(folder: restore.folder) { from, to in
            if to == database { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: from, to: to)
        }
    }

    @Test("With neither database movable into place, the launch is told to stop and where the old one is; the next puts it back")
    func stranded() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let restore = try await Self.scheduled(in: folder)
        guard case .stranded(let kept) = Self.blocked(restore).applyScheduled() else {
            Issue.record("not stranded")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: restore.database.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)))
        #expect(DatabaseRestore.stranded(kept: kept).contains(kept.lastPathComponent))
        // Still failing, still stopped.
        #expect(Self.blocked(restore).applyScheduled() == .stranded(kept: kept))

        // The restore was given up: the backup does not come in later.
        #expect(restore.applyScheduled() == .notRestored(details: nil))
        #expect(!restore.isScheduled)
        #expect(try Self.vaults(at: restore.database) == ["Ora"])
        #expect(try Self.files(in: restore.backups).isEmpty)
    }

    @Test("Put back by hand, moved or copied, the database opens as it was", arguments: [true, false])
    func putBackByHand(moved: Bool) async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let restore = try await Self.scheduled(in: folder)
        guard case .stranded(let kept) = Self.blocked(restore).applyScheduled() else {
            Issue.record("not stranded")
            return
        }
        let manager = FileManager.default
        if moved {
            try manager.moveItem(at: kept, to: restore.database)
        } else {
            try manager.copyItem(at: kept, to: restore.database)
        }
        #expect(restore.applyScheduled() == .notRestored(details: nil))
        #expect(!restore.isScheduled)
        #expect(try Self.vaults(at: restore.database) == ["Ora"])
    }

    @Test("A launch cut off after any of the moves is finished by the next", arguments: 0...4)
    func crashed(after moves: Int) async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let restore = try await Self.scheduled(in: folder)
        let kept = restore.backups.appending(path: "Prima.sqlite")
        let manager = FileManager.default
        try manager.createDirectory(at: restore.backups, withIntermediateDirectories: true)
        try restore.mark(DatabaseRestore.Swap(kept: "Prima.sqlite", hadDatabase: true))
        let steps = ["-wal", "-shm", ""].map {
            (folder.appending(path: CoreActor.databaseName + $0), restore.backups.appending(path: "Prima.sqlite" + $0))
        } + [(restore.pending, restore.database)]
        for (from, to) in steps.prefix(moves) { try manager.moveItem(at: from, to: to) }

        #expect(restore.isScheduled)
        #expect(restore.applyScheduled() == .restored(DatabaseRestore.Applied(kept: kept)))
        #expect(!restore.isScheduled)
        #expect(try Self.vaults(at: restore.database) == ["Casa"])
        #expect(try Self.vaults(at: kept) == ["Ora"])
    }

    @Test("A marker that cannot be read stops the launch only when the database is missing")
    func unreadableMarker() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let restore = DatabaseRestore(folder: folder)
        try Data("?".utf8).write(to: restore.marker)
        #expect(restore.applyScheduled() == .stranded(kept: restore.backups))
        try await Self.backup(of: "Ora", at: restore.database)
        guard case .notRestored = restore.applyScheduled() else {
            Issue.record("not opened")
            return
        }
        #expect(!restore.isScheduled)
        #expect(try Self.vaults(at: restore.database) == ["Ora"])
    }

    @Test("The question names what is in the backup, and says what a sync brings back only to who syncs")
    func confirmation() {
        let work = URL(filePath: "/tmp/x")
        func candidate(_ vaults: [String]) -> DatabaseRestore.Candidate {
            DatabaseRestore.Candidate(
                workFolder: work, copy: work, fileName: "Copia.sqlite", vaultNames: vaults, lastEntry: nil
            )
        }
        let text = DatabaseRestore.confirmation(candidate(["Casa", "Viaggi"]), syncs: true)
        #expect(text.contains("Copia.sqlite"))
        #expect(text.contains("Casa") && text.contains("Viaggi"))
        #expect(text != DatabaseRestore.confirmation(candidate(["Casa", "Viaggi"]), syncs: false))
        #expect(DatabaseRestore.confirmation(candidate([]), syncs: true)
            .contains(String(localized: "\("Copia.sqlite") holds no vaults.")))
    }

    // MARK: - Syncing afterwards

    /// The database of `backup` as the app opens it after a restore: the
    /// account still logged in, nothing else of the old one.
    private static func relaunch(on backup: URL, as peer: Peer, tokens: TokenStore, server: FakeServerTransport) async throws
        -> (store: AppStore, engine: SyncEngine)
    {
        let core = CoreActor(handle: try CoreHandle.open(path: backup.path(percentEncoded: false)))
        let store = try TestStore.fresh(on: core, defaults: peer.defaults)
        let account = AccountStore(defaults: peer.defaults, tokens: tokens)
        #expect(account.isLoggedIn)
        let engine = SyncEngine(core: core, store: store, account: account, makeTransport: { _ in server })
        engine.automaticSync = false
        await engine.prepare()
        await engine.adoptRestoredDatabase()
        await store.bootstrap()
        return (store, engine)
    }

    /// The account of `peer` as the Keychain keeps it.
    private static func tokens(of peer: Peer) throws -> TokenStore {
        let tokens = MemoryTokenStore()
        tokens.save(try #require(peer.account.token), for: try #require(peer.account.username))
        return tokens
    }

    @Test("Restored and synced, a vault comes forward to the server's: nothing twice, nothing refused")
    func restoredVaultCatchesUp() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let server = FakeServerTransport(core: try CoreHandle.openInMemory())
        let peer = try await Peer(server: server)
        await peer.store.createVault(name: "Casa", walletName: "Conto", openingBalance: 100_000)
        await peer.engine.register(username: "alice", password: "supersecret")
        // Written before the backup, sent only after it.
        await peer.store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "Before", amount: 1_000)
        let backup = folder.appending(path: "Copia.sqlite")
        try await VaultExporter.backup(core: peer.core, to: backup)
        await peer.store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "After", amount: 2_000)
        await peer.engine.syncNow()
        #expect(peer.engine.pendingCount == 0)
        await peer.store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "Never sent", amount: 4_000)

        let (store, engine) = try await Self.relaunch(
            on: backup, as: peer, tokens: Self.tokens(of: peer), server: server
        )
        #expect(!store.rows.map(\.note).contains("After"))
        #expect(engine.pendingCount == 1)

        await engine.syncNow()
        #expect(engine.status == .idle)
        #expect(engine.rejected.isEmpty)
        #expect(engine.pendingCount == 0)
        let notes = store.rows.map(\.note)
        #expect(notes.filter { $0 == "Before" }.count == 1)
        #expect(notes.filter { $0 == "After" }.count == 1)
        // Only the replaced database had it.
        #expect(!notes.contains("Never sent"))
        #expect(store.snapshot?.wallets.first?.balance == 97_000)
        let vaultId = try #require(store.currentVault?.id)
        #expect(try await server.snapshot(ofVault: vaultId).wallets.first?.balance == 97_000)
    }

    @Test("A backup from before the login syncs as the account, not as the name it was written with")
    func backupFromBeforeTheLogin() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let server = FakeServerTransport(core: try CoreHandle.openInMemory())
        let peer = try await Peer(server: server)
        await peer.store.createVault(name: "Casa", walletName: "Conto", openingBalance: 100_000)
        let backup = folder.appending(path: "Copia.sqlite")
        try await VaultExporter.backup(core: peer.core, to: backup)
        await peer.engine.register(username: "alice", password: "supersecret")
        await peer.store.addRow(day: Date(), flowId: nil, category: "Spesa", note: "After", amount: 2_000)
        await peer.engine.syncNow()

        let (store, engine) = try await Self.relaunch(
            on: backup, as: peer, tokens: Self.tokens(of: peer), server: server
        )
        await engine.syncNow()
        #expect(engine.status == .idle)
        #expect(engine.rejected.isEmpty)
        #expect(store.vaults.count == 1)
        #expect(store.currentVault?.owner == "alice")
        #expect(store.snapshot?.wallets.first?.balance == 98_000)
    }

    @Test("A vault deleted after the backup goes again at the next sync")
    func deletedVaultGoesAgain() async throws {
        let folder = try Self.folder()
        defer { Self.remove(folder) }
        let server = FakeServerTransport(core: try CoreHandle.openInMemory())
        let peer = try await Peer(server: server)
        await peer.store.createVault(name: "Casa", walletName: "Conto", openingBalance: 100_000)
        await peer.engine.register(username: "alice", password: "supersecret")
        let backup = folder.appending(path: "Copia.sqlite")
        try await VaultExporter.backup(core: peer.core, to: backup)
        await peer.store.deleteVault(try #require(peer.vaultId))
        await peer.engine.syncNow()

        let (store, engine) = try await Self.relaunch(
            on: backup, as: peer, tokens: Self.tokens(of: peer), server: server
        )
        #expect(store.vaults.count == 1)
        await engine.syncNow()
        #expect(engine.status == .idle)
        #expect(store.vaults.isEmpty)
    }
}
