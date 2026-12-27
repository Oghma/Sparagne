import Foundation
import SparagneCore

/// The app's one contact with the Rust core, and the only isolation domain that touches it.
actor CoreActor {
    // `CoreHandle`'s calls are synchronous under a mutex (`core/src/ffi.rs`): here, a long
    // scan never freezes the window. `parseQuickAdd` and `parseMoney` stay off it: no
    // database behind them, and they run on every keystroke.

    private let handle: CoreHandle

    /// Author recorded on every command in the log. It follows the account:
    /// logging in changes it and relabels whatever the outbox still holds.
    private var author: String

    /// The author the actor was built with. The store shows a name before it
    /// has awaited anything; `setAuthor` keeps the two in step afterwards.
    nonisolated let initialAuthor: String

    /// Called after every applied command, so `SyncEngine` can schedule a
    /// push. Set by the engine, never by the views.
    private var onExecuted: (@Sendable () -> Void)?

    /// Vaults the account may only read: a viewer's, or one no longer shared
    /// with it. Set by `SyncEngine` from the server's roles. The core itself
    /// would apply the command, and the server would refuse it at the next
    /// push; refusing here keeps it from ever entering the log.
    private var readOnlyVaults: Set<Uuid> = []

    /// What the writes changed so far, for `load` to read again only that.
    private var changes = VaultChanges()

    /// Awaited before every call into the core. `nil` in the app; the tests
    /// pass one to hold a call in flight and prove that a caller on the main
    /// actor is not blocked while the core works.
    private let probe: (@Sendable () async -> Void)?

    init(
        handle: CoreHandle,
        author: String = NSUserName(),
        probe: (@Sendable () async -> Void)? = nil
    ) {
        self.handle = handle
        self.author = author
        self.initialAuthor = author
        self.probe = probe
    }

    /// The real database's file name.
    static let databaseName = "sparagne.sqlite"

    /// Opens `name` in `~/Library/Application Support/Sparagne`, which the
    /// sandbox resolves inside the app container: the real database, unless
    /// a launch option names another (`LaunchOptions`).
    static func onDisk(named name: String = databaseName, author: String = NSUserName()) throws -> CoreActor {
        let url = try databaseURL(named: name)
        return CoreActor(
            handle: try CoreHandle.open(path: url.path(percentEncoded: false)),
            author: author
        )
    }

    /// An in-memory database, for the tests.
    static func inMemory(
        author: String = "test",
        probe: (@Sendable () async -> Void)? = nil
    ) throws -> CoreActor {
        CoreActor(handle: try CoreHandle.openInMemory(), author: author, probe: probe)
    }

    /// `name` in the app's folder; a name that starts with `/` or `~` is a
    /// path, taken as it is.
    static func databaseURL(named name: String = databaseName) throws -> URL {
        if name.hasPrefix("/") || name.hasPrefix("~") {
            return URL(filePath: (name as NSString).expandingTildeInPath, directoryHint: .notDirectory)
        }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = support.appending(path: "Sparagne", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: name, directoryHint: .notDirectory)
    }

    /// Every method reaches the handle through here, so the probe and the
    /// "nothing else touches `handle`" rule hold in one place.
    private func visit<T: Sendable>(_ body: (CoreHandle) throws -> T) async rethrows -> T {
        await probe?()
        return try body(handle)
    }

    /// Any read the core answers in one call, such as
    /// `core.read { try $0.snapshot(vaultId: id) }`. Writes go through the
    /// methods below, which refuse a read-only vault, tell the engine and
    /// note what changed; one made here would leave a stale number on screen
    /// until the next full load.
    @discardableResult
    func read<T: Sendable>(_ body: @Sendable (CoreHandle) throws -> T) async rethrows -> T {
        try await visit(body)
    }

    /// Whether the core is being called from the main thread. Always false in
    /// the app: the tests assert it to keep the core off the UI thread.
    func runsOnTheMainThread() async -> Bool {
        await visit { _ in Thread.isMainThread }
    }

    // MARK: - Author and notifications

    func setAuthor(_ name: String) {
        author = name
    }

    func setOnExecuted(_ hook: (@Sendable () -> Void)?) {
        onExecuted = hook
    }

    func setReadOnlyVaults(_ ids: Set<Uuid>) {
        readOnlyVaults = ids
    }

    /// The same refusal the server would send, before anything is written.
    private func ensureWritable(_ vaultId: Uuid) throws {
        guard !readOnlyVaults.contains(vaultId) else {
            throw DomainError.Forbidden(message: "this vault is read-only for your account")
        }
    }

    // MARK: - Writes

    /// Every write goes through here: refused on a read-only vault before
    /// the core sees it, what it changes noted, and the engine told once it
    /// went through. `vaultId` is `nil` for a vault not there yet.
    private func write<T: Sendable>(
        vaultId: Uuid?,
        changing facts: VaultFacts,
        _ body: (CoreHandle) throws -> T
    ) async throws -> T {
        if let vaultId { try ensureWritable(vaultId) }
        let result = try await visit { handle in
            // Refused too: an import keeps the rows before the one it failed on.
            defer { if let vaultId { changes.note(facts, in: vaultId) } }
            return try body(handle)
        }
        onExecuted?()
        return result
    }

    /// Addresses a command to a vault and applies it.
    @discardableResult
    func execute(vaultId: Uuid, _ command: Command) async throws -> Receipt {
        try await write(vaultId: vaultId, changing: command.changes) { handle in
            try handle.execute(envelope: newEnvelope(vaultId: vaultId, author: author, command: command))
        }
    }

    /// `CreateVault` lives outside any vault log, so it has its own envelope.
    @discardableResult
    func createVault(name: String, currency: Currency = .eur) async throws -> Receipt {
        try await write(vaultId: nil, changing: .everything) { handle in
            try handle.execute(envelope: createVaultEnvelope(author: author, name: name, currency: currency))
        }
    }

    /// Several commands in one local transaction, all or none
    /// (`Core::execute_batch`). Each keeps its own log row and syncs on its
    /// own; `onExecuted` fires once for the whole batch.
    @discardableResult
    func executeBatch(vaultId: Uuid, _ commands: [Command]) async throws -> [Receipt] {
        guard !commands.isEmpty else { return [] }
        return try await write(vaultId: vaultId, changing: VaultFacts(commands.map(\.changes))) { handle in
            try handle.executeBatch(
                envelopes: commands.map { newEnvelope(vaultId: vaultId, author: author, command: $0) }
            )
        }
    }

    /// An envelope signed with this actor's author, minted before it runs:
    /// for a caller that needs the command id (and so the id of what it
    /// creates) up front.
    func envelope(vaultId: Uuid, _ command: Command) -> CommandEnvelope {
        newEnvelope(vaultId: vaultId, author: author, command: command)
    }

    /// Applies an envelope minted with `envelope(vaultId:_:)`.
    @discardableResult
    func execute(envelope: CommandEnvelope) async throws -> Receipt {
        try await write(vaultId: envelope.vaultId, changing: envelope.command.changes) {
            try $0.execute(envelope: envelope)
        }
    }

    /// Envelopes minted with `envelope(vaultId:_:)`, as one batch like
    /// `executeBatch(vaultId:_:)`: for commands that name what an earlier one
    /// in the same batch creates, like an alias and its new category. The
    /// core refuses a batch that spans two vaults.
    @discardableResult
    func executeBatch(envelopes: [CommandEnvelope]) async throws -> [Receipt] {
        guard let first = envelopes.first else { return [] }
        return try await write(vaultId: first.vaultId, changing: VaultFacts(envelopes.map(\.command.changes))) {
            try $0.executeBatch(envelopes: envelopes)
        }
    }

    /// The deleted rows of `ids` live again, all of them or none
    /// (`Core::restore_transactions`).
    @discardableResult
    func restoreTransactions(vaultId: Uuid, ids: [Uuid]) async throws -> [Receipt] {
        try await write(vaultId: vaultId, changing: .ledger) {
            try $0.restoreTransactions(vaultId: vaultId, author: author, ids: ids)
        }
    }

    /// Imports a bank or card statement, one command per row
    /// (`core::statement`).
    @discardableResult
    func importStatement(
        vaultId: Uuid,
        text: String,
        mapping: StatementMapping,
        options: StatementOptions,
        overrides: [StatementRowOverride]
    ) async throws -> StatementReport {
        try await write(vaultId: vaultId, changing: .everything) { handle in
            try handle.importStatement(
                vaultId: vaultId,
                author: author,
                text: text,
                mapping: mapping,
                options: options,
                overrides: overrides
            )
        }
    }

    // MARK: - Reads
    //
    // Everything else is a `read`; the statement import calls these two by name.

    /// The category each note was filed under before, one entry per note.
    func suggestCategories(
        vaultId: Uuid,
        notes: [String],
        since: UtcDateTime
    ) async throws -> [CategorySuggestion?] {
        try await visit { try $0.suggestCategories(vaultId: vaultId, notes: notes, since: since) }
    }

    /// What importing a statement would do, row by row, with the user's
    /// overrides. Writes nothing.
    func previewStatement(
        vaultId: Uuid,
        text: String,
        mapping: StatementMapping,
        options: StatementOptions,
        overrides: [StatementRowOverride] = []
    ) async throws -> StatementPreview {
        try await visit {
            try $0.previewStatement(
                vaultId: vaultId, text: text, mapping: mapping, options: options, overrides: overrides
            )
        }
    }

    /// The date format and decimal mark a statement's date and amount
    /// columns (one, or money out and money in) are written in, as far as
    /// their values tell. A free function with no database behind it, run
    /// here all the same: it reads up to 50 rows of the whole text, which the
    /// main actor need not wait for.
    func guessStatementFormats(
        text: String,
        delimiter: String,
        dateColumn: String?,
        amountColumns: [String]
    ) async -> StatementFormatGuess {
        await visit { _ in
            SparagneCore.guessStatementFormats(
                text: text, delimiter: delimiter, dateColumn: dateColumn, amountColumns: amountColumns
            )
        }
    }

    /// The values a statement's column holds, with how many rows hold each,
    /// most rows first: the accounts of an export holding several. A free
    /// function run here, as the format guess is, so a long file is read
    /// off the main actor.
    func statementColumnValues(text: String, delimiter: String, column: String) async -> [StatementColumnValue] {
        await visit { _ in
            SparagneCore.statementColumnValues(text: text, delimiter: delimiter, column: column)
        }
    }

    /// Turns a parsed quick-add line into a command plus the ids its names
    /// resolved to, against the vault's active entities and `people`, the
    /// names a `!name` may pick.
    func resolveQuickAdd(
        vaultId: Uuid,
        parsed: QuickAdd,
        now: Date,
        defaults: QuickAddDefaults,
        people: [String]
    ) async throws -> ResolvedQuickAdd {
        try await visit {
            try $0.resolveQuickAdd(
                vaultId: vaultId,
                parsed: parsed,
                now: CoreDate.offset(now),
                defaults: defaults,
                people: people
            )
        }
    }

    // MARK: - The window's load
    //
    // The window needs thirty queries to draw one month. Asking for them one
    // await at a time would cost as many hops and let a sync land in the
    // middle; one visit answers them all from the same view of the log.

    /// Everything `AppStore` draws of a vault (`VaultLoad`), read in one visit.
    ///
    /// `earlier` is a load to keep the parts of that no write has touched
    /// since (`VaultSection.reads`); without one, or for another request (a
    /// month, a filter, another day), everything is read.
    func load(_ request: VaultLoadRequest, keeping earlier: VaultLoad? = nil) async throws -> VaultLoad {
        try await visit { handle in
            let kept = earlier.flatMap { $0.request == request ? $0 : nil }
            func part<Part>(
                _ section: VaultSection,
                _ path: KeyPath<VaultLoad, Part>,
                _ read: (CoreHandle, VaultLoadRequest) throws -> Part
            ) throws -> Part {
                if let kept, changes.isUnchanged(section, of: request.vaultId, since: kept.revision) {
                    return kept[keyPath: path]
                }
                return try read(handle, request)
            }
            return VaultLoad(
                request: request,
                revision: changes.revision,
                snapshot: try part(.accounts, \.snapshot) { try $0.snapshot(vaultId: $1.vaultId) },
                categories: try part(.categories, \.categories, CategoryManagement.init),
                rows: try part(.rows, \.rows, VaultLoad.Rows.init),
                figures: try part(.figures, \.figures, VaultLoad.Figures.init),
                recurring: try part(.recurring, \.recurring, VaultLoad.Recurring.init),
                allocation: try part(.allocation, \.allocation, VaultLoad.Allocation.init),
                wealth: try part(.wealth, \.wealth, VaultLoad.Wealth.init)
            )
        }
    }

    // MARK: - Sync
    //
    // The core writes and reads every sync body; `SyncEngine` only carries
    // the strings to the server and back.

    /// A step of a sync that can change a vault: a page pulled, the answer to
    /// a push, an outbox refused.
    func integrate(vaultId: Uuid, _ step: @Sendable (CoreHandle) throws -> SyncReport) async throws -> SyncReport {
        try await visit { handle in
            var changed = true
            defer { if changed { changes.note(.everything, in: vaultId) } }
            let report = try step(handle)
            changed = report.movesTheVault
            return report
        }
    }

    /// The vault leaves this device, its log included; nothing is sent.
    func forget(vaultId: Uuid) async throws {
        try await visit { handle in
            _ = try handle.forgetVault(vaultId: vaultId)
            changes.note(.everything, in: vaultId)
        }
    }

    /// After a login: every vault's outbox is re-signed with the account's
    /// username, the deleted vaults' included, or
    /// their deletion would be refused as another author's for ever.
    func relabelEveryOutbox(author name: String) async throws {
        try await visit { handle in
            for vaultId in try handle.vaults().map(\.id) + handle.deletedVaults() {
                try handle.relabelOutbox(vaultId: vaultId, author: name)
                changes.note(.everything, in: vaultId)
            }
        }
    }

    // MARK: - Maintenance

    /// The outbox count over every vault and everything still held as
    /// rejected: what the top bar's sync pill and the rejections sheet show.
    ///
    /// The rejections are best effort: a vault whose own cannot be read
    /// leaves the others' in the list. The count is not: with anything left
    /// unread it is `nil`, or the pill would call the vaults synced.
    func localState() async -> LocalSyncState {
        await visit { handle in
            var pending = 0
            var rejected: [RejectedEntry] = []
            let vaults = CoreLog.attempt("vaults") { try handle.vaults() }
            let deleted = CoreLog.attempt("deletedVaults") { try handle.deletedVaults() }
            var unread = vaults == nil || deleted == nil
            // A deleted vault has no name left to show, but its outbox still
            // counts and its rejections are still the user's to read: a row
            // refused because the vault went away is exactly the case.
            var named = (vaults ?? []).map { ($0.id, $0.name) }
            named += (deleted ?? []).map { ($0, Self.deletedVaultName) }
            for (vaultId, name) in named {
                let state = CoreLog.attempt("syncState") { try handle.syncState(vaultId: vaultId) }
                let refused = CoreLog.attempt("rejectedCommands") { try handle.rejectedCommands(vaultId: vaultId) }
                if state == nil || refused == nil { unread = true }
                pending += Int(state?.outbox ?? 0)
                for command in refused ?? [] {
                    rejected.append(
                        RejectedEntry(vaultId: vaultId, vaultName: name, command: command)
                    )
                }
            }
            return LocalSyncState(pending: unread ? nil : pending, rejected: rejected)
        }
    }

    /// What the rejections sheet shows in place of a name the vault no
    /// longer has.
    static let deletedVaultName = String(localized: "Deleted vault")

    /// Takes every rejected command out of the core, in one visit. Returns
    /// the ones it could not.
    func dismissAllRejected(_ entries: [RejectedEntry]) async -> [RejectedEntry] {
        await visit { handle in
            var left: [RejectedEntry] = []
            for entry in entries {
                do {
                    try handle.dismissRejected(vaultId: entry.vaultId, commandId: entry.command.commandId)
                } catch DomainError.NotFound {
                    // One the core no longer holds has nothing left to dismiss.
                } catch {
                    CoreLog.failed("dismissRejected", error)
                    left.append(entry)
                }
            }
            return left
        }
    }
}

// MARK: - What a visit returns

/// One rejected command with the vault it belongs to, so the sheet can dismiss it.
struct RejectedEntry: Sendable, Equatable {
    let vaultId: Uuid
    let vaultName: String
    let command: RejectedCommand
}

extension RejectedEntry: Identifiable {
    var id: Uuid { command.commandId }
    /// The localized headline for the server's code, naming the person when
    /// the row was put on someone outside the vault.
    var summary: String { ErrorMessages.summary(for: command.code, detail: command.detail) }
    /// Why, and what can be done, with the server's own words last. A command
    /// refused on this Mac (a vault only read, or no longer shared) already
    /// carries the app's words.
    var reason: String {
        let message = command.message
        if [SyncEngine.readOnlyMessage, SyncEngine.noLongerSharedMessage].contains(message) { return message }
        return ErrorMessages.explained(ErrorMessages.recovery(for: command.code, message: message), details: message) ?? ""
    }
    /// What the refused command did, in words (`CommandKindNames`).
    var kindName: String { CommandKindNames.name(for: command.kind) }
}

/// What the core says about the sync of every local vault.
struct LocalSyncState: Sendable {
    /// Commands not confirmed yet; `nil` when the state of a vault could not
    /// be read.
    let pending: Int?
    let rejected: [RejectedEntry]
}
