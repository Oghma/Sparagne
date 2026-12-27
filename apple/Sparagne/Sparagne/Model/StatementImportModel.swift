import Foundation
import Observation
import SparagneCore

/// The statement import sheet, step by step; the core decides each row, `runImport()` writes.
@Observable
final class StatementImportModel {
    /// The pages of the sheet, in order.
    enum Step: Equatable {
        case file
        case mapping
        case review
        case report
    }

    /// Where the mapping the editor opened with came from.
    enum MappingSource: Equatable {
        /// The last import of a file with the same header into this vault.
        case remembered
        /// A built-in preset recognised from the header; the name to show.
        case preset(String)
        /// Nothing known: the user maps the columns, starting from the ones
        /// their names give away (`columnGuess`).
        case blank
    }

    /// The preview's counts with the rows ticked off moved from new to skipped, as the import counts.
    struct Counts: Equatable {
        var new = 0
        var alreadyImported = 0
        var skipped = 0
        var invalid = 0
        var rounded = 0
        /// Rows a transaction already in the vault may stand for, left out.
        var possibleDuplicates = 0
        /// The other side of a transfer already in the vault, left out.
        var matchedTransfers = 0
        /// Possible duplicates whose match the import moves into the
        /// statement's wallet.
        var moves = 0
        /// Transfer rows written in place of the entry they matched, which
        /// the import deletes: written, though not among `new`, nor among
        /// `possibleDuplicates`.
        var replaces = 0

        /// Every row the import writes.
        var written: Int { new + replaces }
    }

    /// What a sync round asked for by the import came to.
    enum SyncResult: Equatable, Sendable {
        /// The vault is as the server holds it, or this Mac's alone (no
        /// account), with nothing to bring in.
        case synced
        /// Offline, or the server refused: the plan reads this Mac's copy.
        case failed
    }

    /// Runs one sync round and says how it went (`syncRound(on:)`).
    typealias SyncRound = @MainActor @Sendable () async -> SyncResult

    /// Everything a preview depends on; the sheet re-runs it when this changes.
    struct PreviewInput: Hashable {
        let mapping: StatementMapping
        let options: StatementOptions
        /// The rows' own kinds, envelopes and choices over a match: they
        /// change what a row is, so the core has to see them. A row ticked
        /// off, a note or a category typed do not, and the review counts
        /// them itself, so a click or a keystroke never re-reads the file.
        let rowChoices: [StatementRowOverride]
    }

    @ObservationIgnored let store: AppStore
    @ObservationIgnored private let mappings: StatementMappingStore
    /// The vault the sheet was opened on; a vault switch behind the sheet
    /// does not move the import.
    @ObservationIgnored let vaultId: Uuid?
    /// IANA name for the rows whose date carries no offset.
    @ObservationIgnored let timezone: String
    /// Brings the vault up to date with the server before a file is planned
    /// against it, and again before the import: a Mac that has not pulled
    /// would plan again the rows another device already imported, kept or
    /// moved. `nil` when nothing syncs, as in most tests.
    @ObservationIgnored private let sync: SyncRound?

    // MARK: State

    var step: Step = .file
    private(set) var fileName: String?
    private(set) var text: String?
    private(set) var detection: StatementDetection?
    private(set) var source: MappingSource = .blank
    /// The columns guessed for a mapping started blank; `nil` for a
    /// remembered one or a preset, which already say.
    private(set) var columnGuess: StatementColumnGuess?

    /// Any change re-plans every row, so what the user chose over a match
    /// may no longer be about the same match: those choices are forgotten.
    /// Picking the date or an amount column of a mapping started blank
    /// guesses the formats from its values (`guessFormats()`).
    var mapping = StatementImportModel.blankMapping(delimiter: ",") {
        didSet {
            guard mapping != oldValue else { return }
            forgetMatchChoices()
            noteEdit()
            if mapping.dateColumn != oldValue.dateColumn || mapping.amountColumns != oldValue.amountColumns {
                guessFormats()
            }
            if mapping.accountColumn != oldValue.accountColumn || mapping.delimiter != oldValue.delimiter {
                listAccounts()
            }
        }
    }
    /// The accounts of an export holding several, as its account column
    /// lists them with their rows, most rows first (`listAccounts()`). Empty
    /// without an account column.
    private(set) var accounts: [StatementColumnValue] = []
    /// Where each account goes other than the file's wallet, by account as
    /// the core compares them (trimmed, lowercased). Any change plans every
    /// row again.
    private(set) var accountChoices: [String: AccountChoice] = [:] {
        didSet { if accountChoices != oldValue { forgetMatchChoices(); noteEdit() } }
    }

    /// Where the rows of one account go, other than the file's wallet.
    enum AccountDestination: Hashable {
        case wallet(Uuid)
        case leftOut
    }

    /// An account as the file writes it, and where it goes.
    struct AccountChoice: Equatable {
        let account: String
        let destination: AccountDestination
    }
    /// The wallet the statement belongs to. Required; preselected when the
    /// vault has a single wallet, or when the last file with this header
    /// went to one still active (`restore`), since a wrong guess imports
    /// into the wrong account.
    var walletId: Uuid? {
        didSet {
            guard walletId != oldValue else { return }
            releaseTransfers(into: walletId)
            if let walletId { alsoCheckWallets.remove(walletId) }
            forgetMatchChoices()
            noteEdit()
        }
    }
    /// `nil` is Unallocated, the core's default.
    var flowId: Uuid? {
        didSet { if flowId != oldValue { noteEdit() } }
    }
    /// Other wallets where a row entered by hand may be the duplicate of a
    /// statement row: one found there is moved into `walletId` by default.
    /// Never holds `walletId`, which is always searched. Empty for every
    /// file and never remembered (`StatementImportTarget`).
    private(set) var alsoCheckWallets: Set<Uuid> = [] {
        didSet { if alsoCheckWallets != oldValue { forgetMatchChoices(); noteEdit() } }
    }
    /// Rows dated before this day are skipped (`before_start`); `nil`
    /// imports the whole file.
    var since: NaiveDate? {
        didSet { if since != oldValue { forgetMatchChoices(); noteEdit() } }
    }

    private(set) var preview: StatementPreview?
    /// Why the last preview failed: a column not in the file, a wallet gone.
    private(set) var previewProblem: StatementImportProblem?
    private(set) var isPreviewing = false

    /// What the user changed about the rows in the review.
    private(set) var edits = ReviewEdits() {
        didSet { if edits != oldValue { noteEdit() } }
    }

    /// The user's changes to the previewed rows, each by line; a line in
    /// none of them is as the preview says. `overrides` turns them into what
    /// the core takes. A new file starts with none.
    struct ReviewEdits: Equatable {
        /// Categories typed. A line not here shows the row's category (a
        /// description rule's or the bank's match) or the history's
        /// suggestion.
        var categories: [UInt32: String] = [:]
        /// Notes typed. A line not here shows the row's note: a description
        /// rule's, else the bank's text.
        var notes: [UInt32: String] = [:]
        /// Kinds picked, over the rules.
        var actions: [UInt32: StatementAction] = [:]
        /// Envelopes picked, as real flow ids (Unallocated's included). A
        /// line not here goes to `flowId`.
        var flows: [UInt32: Uuid] = [:]
        /// What becomes of a flagged row, over the core's default, with the
        /// transaction the choice was made about: rows of one amount pair
        /// with transactions as a whole, so a change elsewhere may give the
        /// line another match, which the choice is not about.
        var matches: [UInt32: MatchDecision] = [:]
        /// New rows ticked off: they go to the core as `skip`.
        var excluded: Set<UInt32> = []
    }

    /// A choice over a row's match and the transaction it was made about.
    struct MatchDecision: Equatable {
        let choice: StatementMatchChoice
        /// The row's `existing` when the choice was made.
        let existing: Uuid?
    }
    /// Lines a description rule was made from in the review.
    private(set) var ruledLines: Set<UInt32> = []
    /// The review shows every row, not only the ones to decide
    /// (`needsDecision`). Off for every file.
    var showsEveryRow = false
    /// Note -> the category past notes like it were filed under.
    private(set) var suggestions: [String: String] = [:]

    private(set) var report: StatementReport?
    /// Entries the last import replaced by their transfers. The report
    /// counts each such transfer as executed and its row as a possible
    /// duplicate; this is how many of those rows the plan sent replaced and
    /// the core did not refuse.
    private(set) var replaced = 0
    private(set) var isImporting = false
    /// A file that could not be read, or an import the core refused whole.
    var problem: StatementImportProblem?
    /// The last sync asked for did not get through. It stops nothing: the
    /// sheet only says, quietly, that the plan reads this Mac's copy.
    private(set) var syncFailed = false
    /// A sync round asked for by the import is running: the sheet says so,
    /// so a slow server never reads as a hang.
    private(set) var isSyncing = false
    /// The lines the import found planned otherwise once it had synced than
    /// in the preview the user had seen: it wrote nothing, and the review
    /// marks them until the user changes anything or imports again.
    private(set) var changedLines: Set<UInt32> = []
    /// The import found the preview on screen planned from other choices
    /// than the ones made since (a wallet ticked and ↩ pressed before the
    /// preview came back): it wrote nothing and planned again.
    private(set) var previewWasStale = false
    /// What the preview on screen was planned from.
    @ObservationIgnored private var plannedInput: PreviewInput?

    /// The review's rows take no edit while a sync round runs or the import
    /// does: what they show is about to be planned again or written.
    var isLocked: Bool { isSyncing || isImporting }

    /// The user changed something: what the last import said about the plan
    /// it found is past.
    private func noteEdit() {
        if !changedLines.isEmpty { changedLines = [] }
        if previewWasStale { previewWasStale = false }
    }

    /// Which preview may write the state: a slower one started before the
    /// last change must not overwrite what the newer one found.
    @ObservationIgnored private var previewGeneration = 0
    /// Notes already asked about, answered or not, so a new preview asks the
    /// core only about the ones it has not seen.
    @ObservationIgnored private var askedNotes: Set<String> = []
    /// A file just read has not been planned against a synced vault yet.
    @ObservationIgnored private var syncBeforePreview = false
    /// The sync round on its way, which every preview waits for.
    @ObservationIgnored private var syncing: Task<Void, Never>?
    /// The format pickers the user set by hand for this file: no guess
    /// changes them.
    @ObservationIgnored private var dateFormatIsChosen = false
    @ObservationIgnored private var decimalMarkIsChosen = false
    /// Which guess may set the formats: one asked for before the columns
    /// last changed, or for another file, must not.
    @ObservationIgnored private var guessGeneration = 0
    /// The guess of the formats on its way, which every preview waits for.
    @ObservationIgnored private var guessing: Task<Void, Never>?
    /// Which listing of the accounts may set them.
    @ObservationIgnored private var accountsGeneration = 0
    /// The listing of the accounts on its way.
    @ObservationIgnored private var listing: Task<Void, Never>?

    init(
        store: AppStore,
        mappings: StatementMappingStore = StatementMappingStore(),
        timezone: String = TimeZone.current.identifier,
        sync: SyncRound? = nil
    ) {
        self.store = store
        self.mappings = mappings
        self.timezone = timezone
        self.sync = sync
        vaultId = store.currentVault?.id
        walletId = store.wallets.count == 1 ? store.wallets.first?.id : nil
    }

    /// The pages the sheet's step strip may jump to from here: back to any
    /// page already passed, ahead only as far as the footer's own button
    /// would go (a review needs a preview the core accepted). Nothing moves
    /// while the import runs or once it has: the report is the last page.
    func isReachable(_ target: Step) -> Bool {
        guard !isImporting, report == nil else { return target == step }
        switch target {
        case .file: return true
        case .mapping: return detection != nil
        case .review: return preview != nil && previewProblem == nil
        case .report: return false
        }
    }

    // MARK: - Reading the file

    /// Reads the file the user picked. The URL comes from `.fileImporter`, so
    /// it is security scoped under the sandbox; the read itself, slow on a
    /// network volume, is off the main actor like the decoding.
    func open(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try await Task.detached { try Data(contentsOf: url) }.value
            await load(data: data, fileName: url.lastPathComponent)
        } catch {
            problem = StatementImportProblem(error)
        }
    }

    /// Decodes and detects the file off the main actor, then opens the
    /// mapping step on the best mapping known for it, aimed where the last
    /// file with its header went.
    func load(data: Data, fileName: String) async {
        do {
            let read = try await Task.detached { try StatementImportModel.read(data) }.value
            text = read.text
            detection = read.detection
            self.fileName = fileName
            // The wallet first: the mapping is adopted against it. A header
            // with nothing remembered starts over, as a fresh sheet does,
            // rather than keep the last file's wallet, envelope and start.
            alsoCheckWallets = []
            accountChoices = [:]
            if let vaultId, let target = mappings.target(vaultId: vaultId, headers: read.detection.headers) {
                restore(target)
            } else {
                walletId = store.wallets.count == 1 ? store.wallets.first?.id : nil
                flowId = nil
                since = nil
            }
            let initial = initialMapping(for: read.detection)
            mapping = adopt(initial.mapping, headers: read.detection.headers, delimiter: read.detection.delimiter)
            source = initial.source
            columnGuess = initial.guess
            listAccounts()
            // How the columns guessed are written; a remembered mapping or a
            // preset says already.
            forgetGuess()
            guessFormats()
            preview = nil
            previewProblem = nil
            edits = ReviewEdits()
            ruledLines = []
            showsEveryRow = false
            changedLines = []
            replaced = 0
            syncBeforePreview = true
            report = nil
            problem = nil
            step = .mapping
        } catch {
            problem = StatementImportProblem(error)
        }
    }

    /// The text of a statement and what the core recognises in it.
    nonisolated static func read(_ data: Data) throws -> (text: String, detection: StatementDetection) {
        guard let text = decode(data) else { throw StatementFileError.notText }
        let detection = try detectStatement(text: text)
        guard detection.headers.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw StatementFileError.noHeader
        }
        return (text, detection)
    }

    /// Banks still export in the Windows code page. UTF-8 first (with or
    /// without a BOM, which the core drops), UTF-16 when a BOM says so, then
    /// Windows-1252, then ISO Latin 1, which accepts any byte.
    nonisolated static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    /// Puts back where the last file with this header went, as far as it
    /// still exists: a wallet archived or deleted since is not chosen (the
    /// one already chosen stays), and an envelope gone reads as Unallocated.
    func restore(_ target: StatementImportTarget) {
        let active = activeWallets
        if let wallet = target.walletId, active.contains(wallet) { walletId = wallet }
        flowId = target.flowId.flatMap { id in
            store.flows.contains { $0.id == id && !$0.isUnallocated } ? id : nil
        }
        since = target.since
        // An account left out stays out; one whose wallet is gone since goes
        // to the file's wallet again.
        var choices: [String: AccountChoice] = [:]
        for entry in target.accounts {
            let destination: AccountDestination
            switch entry.walletId {
            case nil: destination = .leftOut
            case let wallet? where active.contains(wallet) && wallet != walletId: destination = .wallet(wallet)
            default: continue
            }
            choices[Self.accountKey(entry.account)] = AccountChoice(account: entry.account, destination: destination)
        }
        accountChoices = choices
    }

    /// Where the import goes, as `restore` puts it back next time: the
    /// wallets also searched for duplicates are left out.
    var target: StatementImportTarget {
        StatementImportTarget(
            walletId: walletId,
            flowId: flowId,
            since: since,
            accounts: accountWallets.map { StatementImportTarget.Account(account: $0.account, walletId: $0.walletId) }
        )
    }

    // MARK: - Accounts

    /// An account as the core compares them: trimmed, whatever the case.
    nonisolated static func accountKey(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Where an account's rows go; `nil` is the file's wallet.
    func destination(ofAccount account: String) -> AccountDestination? {
        accountChoices[Self.accountKey(account)]?.destination
    }

    /// Sends an account's rows to a wallet, leaves them out, or (`nil`, or
    /// the file's own wallet) lets them go where the file goes.
    func setDestination(_ destination: AccountDestination?, ofAccount account: String) {
        let key = Self.accountKey(account)
        if let destination, destination != .wallet(walletId ?? "") {
            accountChoices[key] = AccountChoice(account: account, destination: destination)
        } else {
            accountChoices[key] = nil
        }
    }

    /// The accounts sent elsewhere than the file's wallet, as the core takes
    /// them (`StatementOptions.accountWallets`): a wallet still active and
    /// not the file's, or none for an account left out; in a stable order.
    var accountWallets: [StatementAccountWallet] {
        guard mapping.accountColumn != nil else { return [] }
        let active = activeWallets
        return accountChoices.values.compactMap { choice -> StatementAccountWallet? in
            switch choice.destination {
            case .leftOut:
                return StatementAccountWallet(account: choice.account, walletId: nil)
            case .wallet(let wallet):
                guard active.contains(wallet), wallet != walletId else { return nil }
                return StatementAccountWallet(account: choice.account, walletId: wallet)
            }
        }
        .sorted { Self.accountKey($0.account) < Self.accountKey($1.account) }
    }

    /// Lists the accounts of the file's account column, off the main actor;
    /// a listing asked for before the column last changed, or for another
    /// file, is dropped.
    private func listAccounts() {
        accountsGeneration += 1
        let generation = accountsGeneration
        guard let text, let column = mapping.accountColumn, !column.isEmpty else {
            accounts = []
            listing = nil
            return
        }
        let delimiter = mapping.delimiter
        let core = store.core
        listing = Task { [weak self] in
            let values = await core.statementColumnValues(text: text, delimiter: delimiter, column: column)
            guard let self, generation == self.accountsGeneration else { return }
            self.accounts = values
        }
    }

    /// Waits for the accounts' listing on its way, if any.
    func accountsListed() async {
        await listing?.value
    }

    /// Remembered for this vault and header, else the preset the header
    /// matches, else blank but for the columns their names give away.
    private func initialMapping(
        for detection: StatementDetection
    ) -> (mapping: StatementMapping, source: MappingSource, guess: StatementColumnGuess?) {
        if let vaultId, let remembered = mappings.mapping(vaultId: vaultId, headers: detection.headers) {
            return (remembered, .remembered, nil)
        }
        if let id = detection.presetId, let preset = statementPresets().first(where: { $0.id == id }) {
            return (preset.mapping, .preset(Self.presetName(preset)), nil)
        }
        let guess = StatementColumnGuess(headers: detection.headers, sample: detection.sample)
        var mapping = Self.blankMapping(delimiter: detection.delimiter)
        mapping.dateColumn = guess.date ?? ""
        mapping.setAmountColumns(from: guess, split: guess.split != nil)
        mapping.descriptionColumns = [guess.description].compactMap(\.self)
        return (mapping, .blank, guess)
    }

    /// A mapping made to fit this file: columns spelled as the header spells
    /// them (the pickers match on the exact text), columns the file lacks
    /// cleared, the delimiter the file uses, and transfer wallets that are no
    /// longer active, or that are the target, dropped from the type rules,
    /// the fallback and the description rules.
    private func adopt(_ mapping: StatementMapping, headers: [String], delimiter: String) -> StatementMapping {
        func column(_ name: String?) -> String? {
            guard let wanted = name?.trimmingCharacters(in: .whitespaces).lowercased(), !wanted.isEmpty else {
                return nil
            }
            return headers.first { $0.trimmingCharacters(in: .whitespaces).lowercased() == wanted }
        }
        let active = activeWallets
        var adopted = mapping.mappingActions { action in
            guard let wallet = action.counterWalletId, !active.contains(wallet) || wallet == walletId else {
                return action
            }
            return action.withCounterWallet(nil)
        }
        adopted.delimiter = delimiter
        adopted.dateColumn = column(mapping.dateColumn) ?? ""
        adopted.amountColumn = column(mapping.amountColumn) ?? ""
        // Blank rather than none: the mapping still splits the amount.
        adopted.debitColumn = mapping.debitColumn.map { column($0) ?? "" }
        adopted.creditColumn = mapping.creditColumn.map { column($0) ?? "" }
        adopted.descriptionColumns = mapping.descriptionColumns.compactMap(column)
        adopted.typeColumn = column(mapping.typeColumn)
        adopted.statusColumn = column(mapping.statusColumn)
        adopted.currencyColumn = column(mapping.currencyColumn)
        adopted.categoryColumn = column(mapping.categoryColumn)
        adopted.originalAmountColumn = column(mapping.originalAmountColumn)
        adopted.originalCurrencyColumn = column(mapping.originalCurrencyColumn)
        adopted.accountColumn = column(mapping.accountColumn)
        adopted.transferColumn = column(mapping.transferColumn)
        return adopted
    }

    /// Nothing mapped yet. A `;` file is guessed to come from a continental
    /// bank: day-first dates and a decimal comma, until the values of the
    /// columns picked say otherwise (`guessFormats()`).
    nonisolated static func blankMapping(delimiter: String) -> StatementMapping {
        let continental = delimiter == ";"
        return StatementMapping(
            delimiter: delimiter,
            dateColumn: "",
            dateFormat: continental ? .dayMonthYear : .isoDate,
            amountColumn: "",
            amountSign: .outflowNegative,
            decimalComma: continental,
            descriptionColumns: [],
            typeColumn: nil,
            typeRules: [],
            defaultAction: .bySign,
            statusColumn: nil,
            skipStatuses: [],
            currencyColumn: nil,
            categoryColumn: nil,
            originalAmountColumn: nil,
            originalCurrencyColumn: nil
        )
    }

    /// The name of a built-in preset, in the user's language when the app
    /// knows it.
    nonisolated static func presetName(_ preset: StatementPreset) -> String {
        switch preset.id {
        case "card-transactions": String(localized: "Card transactions")
        case "budgetbakers-wallet": String(localized: "Wallet (BudgetBakers)")
        default: preset.name
        }
    }

    // MARK: - The mapping

    /// The core cannot do without the date and the amount, the latter in one
    /// column or in two.
    var mappingIsComplete: Bool {
        guard !mapping.dateColumn.isEmpty,
              mapping.amountColumns.count == (mapping.splitsAmount ? 2 : 1) else { return false }
        if case .custom(let pattern) = mapping.dateFormat {
            return !pattern.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return true
    }

    /// How many of the columns a statement can do without the mapping names.
    var optionalColumnsUsed: Int {
        [
            mapping.typeColumn, mapping.statusColumn, mapping.currencyColumn, mapping.categoryColumn,
            mapping.originalAmountColumn, mapping.originalCurrencyColumn, mapping.accountColumn, mapping.transferColumn,
        ]
        .compactMap(\.self).count
    }

    /// The header without blank or repeated names, for the column pickers.
    var columns: [String] {
        var seen: Set<String> = []
        return (detection?.headers ?? []).filter { header in
            let name = header.trimmingCharacters(in: .whitespaces)
            return !name.isEmpty && seen.insert(name.lowercased()).inserted
        }
    }

    /// The distinct values of `column` in the sample, first seen first: what
    /// the type rules and the skipped statuses offer to add.
    func sampleValues(of column: String?) -> [String] {
        guard let column, let detection,
              let index = detection.headers.firstIndex(of: column) else { return [] }
        var seen: Set<String> = []
        return detection.sample.compactMap { row in
            guard index < row.count else { return nil }
            let value = row[index].trimmingCharacters(in: .whitespaces)
            return !value.isEmpty && seen.insert(value.lowercased()).inserted ? value : nil
        }
    }

    /// Reads the amount from a money-out and a money-in column, or from a
    /// single one, starting from the columns whose names give them away.
    func setSplitsAmount(_ split: Bool) {
        guard split != mapping.splitsAmount else { return }
        let guess = StatementColumnGuess(headers: detection?.headers ?? [], sample: detection?.sample ?? [])
        mapping.setAmountColumns(from: guess, split: split)
    }

    /// Type values of the sample that no rule covers yet.
    var unruledTypeValues: [String] {
        let ruled = Set(mapping.typeRules.map { $0.value.trimmingCharacters(in: .whitespaces).lowercased() })
        return sampleValues(of: mapping.typeColumn).filter { !ruled.contains($0.lowercased()) }
    }

    func addRule(value: String) {
        mapping.typeRules.append(StatementTypeRule(value: value, action: .expense))
    }

    func removeRule(at index: Int) {
        guard mapping.typeRules.indices.contains(index) else { return }
        mapping.typeRules.remove(at: index)
    }

    /// Skipped statuses compare without case in the core, so a token already
    /// there in another case is not added twice.
    func addSkipStatus(_ status: String) {
        let trimmed = status.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              !mapping.skipStatuses.contains(where: { $0.lowercased() == trimmed.lowercased() }) else { return }
        mapping.skipStatuses.append(trimmed)
    }

    func removeSkipStatus(_ status: String) {
        mapping.skipStatuses.removeAll { $0 == status }
    }

    // MARK: - Guessing the formats

    /// The date format picked by hand, which no guess changes afterwards.
    func chooseDateFormat(_ format: StatementDateFormat) {
        dateFormatIsChosen = true
        mapping.dateFormat = format
    }

    /// The decimal mark set by hand, which no guess changes afterwards.
    func chooseDecimalComma(_ decimalComma: Bool) {
        decimalMarkIsChosen = true
        mapping.decimalComma = decimalComma
    }

    /// Asks the core how the values of the date and amount columns are
    /// written (`guess_statement_formats`), whenever any of them in a
    /// mapping started blank is guessed, picked or changed, and sets the format
    /// pickers the user has not set by hand to what it finds. A remembered
    /// mapping or a preset already says, so they never guess. A format the
    /// core cannot tell, or one no format reads every value of, stays as it
    /// is.
    private func guessFormats() {
        guessGeneration += 1
        let generation = guessGeneration
        guessing = nil
        let dateColumn = mapping.dateColumn.isEmpty ? nil : mapping.dateColumn
        let amountColumns = mapping.amountColumns
        guard source == .blank, let text, dateColumn != nil || !amountColumns.isEmpty else { return }
        let delimiter = mapping.delimiter
        let core = store.core
        guessing = Task { [weak self] in
            let guess = await core.guessStatementFormats(
                text: text, delimiter: delimiter, dateColumn: dateColumn, amountColumns: amountColumns
            )
            guard let self, generation == self.guessGeneration else { return }
            self.apply(guess)
        }
    }

    /// The guess on the pickers the user has not set by hand.
    private func apply(_ guess: StatementFormatGuess) {
        var guessed = mapping
        if !dateFormatIsChosen, let format = guess.dateFormat { guessed.dateFormat = format }
        if !decimalMarkIsChosen, let decimalComma = guess.decimalComma { guessed.decimalComma = decimalComma }
        if guessed != mapping { mapping = guessed }
    }

    /// A new file: a guess on its way is about the last one, and its format
    /// pickers are nobody's yet.
    private func forgetGuess() {
        guessGeneration += 1
        guessing = nil
        dateFormatIsChosen = false
        decimalMarkIsChosen = false
    }

    /// Wallets a transfer can name: every active one but the target, since
    /// the core refuses a transfer from a wallet to itself. The same wallets
    /// are the ones "Also look for duplicates in" offers, the target being
    /// always searched.
    var counterWallets: [WalletView] {
        store.wallets.filter { $0.id != walletId }
    }

    /// A new target that a transfer already names, in a type rule, a
    /// description rule or a row's own kind, would make it a transfer to
    /// itself, which the core refuses: it forgets its wallet and waits for
    /// another.
    private func releaseTransfers(into target: Uuid?) {
        guard let target else { return }
        func released(_ action: StatementAction) -> StatementAction {
            action.counterWalletId == target ? action.withCounterWallet(nil) : action
        }
        let releasedMapping = mapping.mappingActions(released)
        if releasedMapping != mapping { mapping = releasedMapping }
        let actions = edits.actions.mapValues(released)
        if actions != edits.actions { edits.actions = actions }
    }

    // MARK: - Description rules

    /// A blank rule at the end, which matches nothing until its text is
    /// typed.
    func addDescriptionRule() {
        mapping.descriptionRules.append(StatementDescriptionRule(contains: ""))
    }

    func removeDescriptionRule(at index: Int) {
        guard mapping.descriptionRules.indices.contains(index) else { return }
        mapping.descriptionRules.remove(at: index)
    }

    /// The rows of the last preview the rule at `index` decided.
    func matchCount(ofRule index: Int) -> Int {
        preview?.rows.filter { $0.descriptionRule.map(Int.init) == index }.count ?? 0
    }

    /// A rule that makes rows like `row` what the review shows it as now:
    /// its whole description as the text to look for, its kind, its
    /// category (an entry's only) and its note (only one that is not the
    /// bank's text, which would stamp this row's text on every other row the
    /// rule finds). The rule goes before the one that decided the row, if
    /// any, else at the end, so it is the one that decides the row; the
    /// row's own kind, note and category are forgotten, so the rule is what
    /// drives it. Its envelope and what becomes of a match stay the row's.
    ///
    /// Returns where the rule went, for the editor that opens on it.
    @discardableResult
    func makeRule(from row: StatementRow) -> Int {
        let kind = action(for: row)
        let category = categoryText(for: row).trimmingCharacters(in: .whitespacesAndNewlines)
        let note = noteText(for: row).trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = StatementDescriptionRule(
            contains: row.payee,
            action: kind,
            category: Self.takesCategory(kind) && !category.isEmpty ? category : nil,
            note: note.isEmpty || note == row.payee ? nil : note
        )
        let index = row.descriptionRule.map(Int.init)
            .flatMap { mapping.descriptionRules.indices.contains($0) ? $0 : nil }
            ?? mapping.descriptionRules.count
        mapping.descriptionRules.insert(rule, at: index)
        edits.actions[row.line] = nil
        edits.notes[row.line] = nil
        edits.categories[row.line] = nil
        ruledLines.insert(row.line)
        return index
    }

    // MARK: - Where else to look

    func isAlsoChecked(_ wallet: Uuid) -> Bool {
        alsoCheckWallets.contains(wallet)
    }

    /// Ticks a wallet in or out of "Also look for duplicates in". The target
    /// is not one: it is always searched.
    func setAlsoChecked(_ checked: Bool, wallet: Uuid) {
        guard wallet != walletId else { return }
        if checked { alsoCheckWallets.insert(wallet) } else { alsoCheckWallets.remove(wallet) }
    }

    /// Wallets the core advises searching too (`StatementPreview.lookalikes`):
    /// new rows of the file look like entries already there, which a
    /// wallet kept by hand while moving to statements would hold. Most rows
    /// first, active wallets only, and gone the moment one is ticked rather
    /// than when the next preview comes back. Never a wallet a statement
    /// goes to (`statementWallets`): searched for duplicates, its own
    /// imported rows would be taken for typed ones.
    var lookalikes: [(wallet: WalletView, rows: Int)] {
        let wallets = Dictionary(store.wallets.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let statements = statementWallets
        return (preview?.lookalikes ?? []).compactMap { lookalike in
            guard lookalike.walletId != walletId, !alsoCheckWallets.contains(lookalike.walletId),
                  !statements.contains(lookalike.walletId),
                  let wallet = wallets[lookalike.walletId] else { return nil }
            return (wallet, Int(lookalike.rows))
        }
    }

    /// Ticks every wallet advised, so the next preview matches their entries.
    func tickLookalikes() {
        for lookalike in lookalikes { setAlsoChecked(true, wallet: lookalike.wallet.id) }
    }

    /// The wallets statements of this vault go to, as the imports
    /// remembered say, and the one on screen.
    var statementWallets: Set<Uuid> {
        var wallets = vaultId.map { mappings.targetWallets(vaultId: $0) } ?? []
        if let walletId { wallets.insert(walletId) }
        return wallets
    }

    /// The other wallets statements go to (`StatementOptions.statementWallets`).
    /// The core never advises searching them, and takes an entry another
    /// statement imported into one of them, up to four days from a transfer
    /// row, for that transfer's other side, replaced by default.
    private var otherStatementWallets: [Uuid] { asOption(statementWallets) }

    private var checkedWallets: [Uuid] { asOption(alsoCheckWallets) }

    /// `wallets` as the core takes them: active ones but the target, in a
    /// stable order, so the same choice is the same preview input.
    private func asOption(_ wallets: Set<Uuid>) -> [Uuid] {
        let active = activeWallets
        return wallets.filter { active.contains($0) && $0 != walletId }.sorted()
    }

    private var activeWallets: Set<Uuid> { Set(store.wallets.map(\.id)) }

    // MARK: - Preview

    /// `nil` until there is a file, a complete mapping and a wallet.
    var previewInput: PreviewInput? {
        guard text != nil, mappingIsComplete, let walletId else { return nil }
        return PreviewInput(
            mapping: mapping,
            options: StatementOptions(
                walletId: walletId,
                flowId: flowId,
                timezone: timezone,
                alsoCheckWallets: checkedWallets,
                since: since,
                statementWallets: otherStatementWallets,
                accountWallets: accountWallets
            ),
            rowChoices: rowChoices
        )
    }

    /// One override per row given its own kind, an envelope other than the
    /// file's, or a choice over its match, carrying those alone. Built from
    /// the edits, not from the preview, which they feed.
    private var rowChoices: [StatementRowOverride] {
        let fileFlow = fileFlowId
        // A choice over a match the preview on screen shows the row's menu
        // no longer offers, or the core's default for it now, is not sent;
        // one about a row not previewed yet is.
        let shown = Dictionary((preview?.rows ?? []).map { ($0.line, $0) }, uniquingKeysWith: { $1 })
        let lines = Set(edits.actions.keys).union(edits.flows.keys).union(edits.matches.keys).sorted()
        return lines.compactMap { line in
            let action = edits.actions[line]
            let flow = edits.flows[line].flatMap { $0 == fileFlow ? nil : $0 }
            let onMatch = edits.matches[line].flatMap { decision -> StatementMatchChoice? in
                guard let row = shown[line] else { return decision.choice }
                return holds(decision, for: row) ? decision.choice : nil
            }
            guard action != nil || flow != nil || onMatch != nil else { return nil }
            return StatementRowOverride(
                line: line, category: nil, note: nil, skip: false,
                action: action, flowId: flow, onMatch: onMatch
            )
        }
    }

    /// The envelope of the file as a real flow id: `flowId`, or the vault's
    /// Unallocated when it is `nil`.
    var fileFlowId: Uuid? {
        flowId ?? store.flows.first(where: \.isUnallocated)?.id
    }

    /// Asks the core what importing would do now, then the categories the
    /// history suggests for the notes it has not seen yet. The first preview
    /// of a file waits for a sync round, and any preview waits for a round
    /// already on its way, so the file is planned against the vault as the
    /// server holds it.
    func refreshPreview() async {
        previewGeneration += 1
        let generation = previewGeneration
        guard previewInput != nil else {
            preview = nil
            previewProblem = nil
            isPreviewing = false
            return
        }
        isPreviewing = true
        if syncBeforePreview {
            syncBeforePreview = false
            await syncVault()
        } else {
            await syncing?.value
        }
        // The formats a column just picked is written in, before the rows
        // are read with the ones it replaces.
        await guessing?.value
        // Read after the sync and the guess: a change made while they ran
        // started a newer preview, which plans instead.
        guard generation == previewGeneration else { return }
        guard let input = previewInput, let text, let vaultId else {
            preview = nil
            previewProblem = nil
            isPreviewing = false
            return
        }
        do {
            let result = try await store.core.previewStatement(
                vaultId: vaultId,
                text: text,
                mapping: input.mapping,
                options: input.options,
                overrides: input.rowChoices
            )
            guard generation == previewGeneration else { return }
            preview = result
            plannedInput = input
            previewProblem = nil
            pruneMatchChoices(against: result)
            await suggestCategories(for: result)
        } catch {
            guard generation == previewGeneration else { return }
            preview = nil
            previewProblem = StatementImportProblem(error)
        }
        if generation == previewGeneration { isPreviewing = false }
    }

    /// Runs one sync round, or joins the one already asked for, and notes
    /// whether it got through. Nothing to do when nothing syncs.
    private func syncVault() async {
        guard let sync else { return }
        if let syncing {
            await syncing.value
            return
        }
        isSyncing = true
        let round = Task { [weak self] in
            let result = await sync()
            self?.syncFailed = result == .failed
            self?.isSyncing = false
        }
        syncing = round
        await round.value
        if syncing == round { syncing = nil }
    }

    /// One call for every note of a new row not asked about before, looking
    /// a year back. The row's note rather than the bank's text: a note a
    /// description rule cleaned matches the history better. Best effort: a
    /// failure leaves the fields empty.
    private func suggestCategories(for preview: StatementPreview) async {
        guard let vaultId else { return }
        let notes = Set(
            preview.rows
                .filter { Self.takesCategory($0) && !$0.note.isEmpty && !askedNotes.contains($0.note) }
                .map(\.note)
        ).sorted()
        guard !notes.isEmpty else { return }
        askedNotes.formUnion(notes)
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        guard let answers = try? await store.core.suggestCategories(
            vaultId: vaultId,
            notes: notes,
            since: CoreDate.utcString(yearAgo)
        ) else { return }
        for (note, answer) in zip(notes, answers) {
            if let answer { suggestions[note] = answer.name }
        }
    }

    /// The preview's counts as the import will see them: the rows ticked
    /// off, new or replacing, moved to skipped.
    var counts: Counts {
        guard let preview else { return Counts() }
        // Every row ticked off goes to skipped, out of what it would have
        // been: new, replacing, a possible duplicate (moved or kept) or a
        // transfer already there.
        let ticked = preview.rows.filter { Self.takesTick($0) && edits.excluded.contains($0.line) }
        let tickedNew = ticked.filter { $0.status == .new }
        // The core counts a replacing row among the possible duplicates; it
        // is written all the same, unless ticked off.
        let replacing = preview.rows.filter(Self.replaces)
        let tickedReplacing = ticked.filter(Self.replaces)
        let tickedDuplicates = ticked.filter { $0.status == .possibleDuplicate && !Self.replaces($0) }
        return Counts(
            new: Int(preview.newRows) - tickedNew.count,
            alreadyImported: Int(preview.alreadyImported),
            skipped: Int(preview.skipped) + ticked.count,
            invalid: Int(preview.invalid),
            rounded: Int(preview.rounded) - (tickedNew + tickedReplacing).filter(\.rounded).count,
            possibleDuplicates: Int(preview.possibleDuplicates) - replacing.count - tickedDuplicates.count,
            matchedTransfers: Int(preview.matchedTransfers) - ticked.filter { $0.status == .matchedTransfer }.count,
            moves: Int(preview.moves) - tickedDuplicates.filter { $0.matchChoice == .moveExisting }.count,
            replaces: replacing.count - tickedReplacing.count
        )
    }

    // MARK: - The review

    /// A new income, expense or refund: the rows a category means something
    /// for. A transfer has none.
    nonisolated static func takesCategory(_ row: StatementRow) -> Bool {
        guard row.status == .new, let kind = row.kind else { return false }
        return kind == .income || kind == .expense || kind == .refund
    }

    /// An action whose rows are entries, which have a category.
    nonisolated static func takesCategory(_ action: StatementAction) -> Bool {
        switch action {
        case .bySign, .expense, .income, .refund: true
        case .transferIn, .transferOut, .skip: false
        }
    }

    /// What the category field of a row shows: the user's text, else the
    /// row's category (a description rule's, else the bank's match), else
    /// the history's suggestion for its note.
    func categoryText(for row: StatementRow) -> String {
        edits.categories[row.line] ?? row.category ?? suggestions[row.note] ?? ""
    }

    func setCategory(_ text: String, for line: UInt32) {
        edits.categories[line] = text
    }

    /// What the note field of a row shows: the user's text, else the row's
    /// note (a description rule's, else the bank's text).
    func noteText(for row: StatementRow) -> String {
        edits.notes[row.line] ?? row.note
    }

    func setNote(_ text: String, for line: UInt32) {
        edits.notes[line] = text
    }

    func isIncluded(_ line: UInt32) -> Bool {
        !edits.excluded.contains(line)
    }

    func setIncluded(_ included: Bool, line: UInt32) {
        if included { edits.excluded.remove(line) } else { edits.excluded.insert(line) }
    }

    /// Whether the review offers a kind for the row: one the rules decided,
    /// or that a kind of its own could make importable. A row already in
    /// the vault, unreadable, before the start day, of a skipped status or
    /// for nothing has no kind to change.
    nonisolated static func takesAction(_ row: StatementRow) -> Bool {
        switch row.status {
        case .new, .possibleDuplicate, .matchedTransfer: true
        case .alreadyImported, .invalid: false
        case .skipped(let code, _): ["skipped_by_rule", "needs_wallet", "skipped_by_you"].contains(code)
        }
    }

    /// What a row is taken for: the user's kind, else what the rules said.
    func action(for row: StatementRow) -> StatementAction {
        edits.actions[row.line] ?? row.action
    }

    /// Gives a row its own kind. The kind the rules give it already (the
    /// core's `baseAction`), or the one `BySign` resolved to, forgets the
    /// edit instead; `BySign` resolves to an income or an expense only on a
    /// row that came out one, not on one its match made the other side of a
    /// transfer. A row that changes kind matches anew, so what the user
    /// chose over its match goes.
    func setAction(_ action: StatementAction, for row: StatementRow) {
        let before = self.action(for: row)
        let base = row.baseAction ?? row.action
        let resolved = base == .bySign && (row.kind == .income || row.kind == .expense)
            && action == (row.outflow ? .expense : .income)
        if action == base || resolved { edits.actions[row.line] = nil } else { edits.actions[row.line] = action }
        if self.action(for: row) != before { edits.matches[row.line] = nil }
    }

    /// The envelope of an entry: the user's, else the file's.
    func flow(for row: StatementRow) -> Uuid? {
        edits.flows[row.line] ?? fileFlowId
    }

    /// Puts a row in an envelope of its own; the file's forgets the edit.
    func setFlow(_ flow: Uuid, for row: StatementRow) {
        if flow == fileFlowId { edits.flows[row.line] = nil } else { edits.flows[row.line] = flow }
    }

    /// A row that matched a transaction already in the vault: flagged, or
    /// imported anyway (it keeps the match, so the review still shows it).
    nonisolated static func isFlagged(_ row: StatementRow) -> Bool {
        switch row.status {
        case .possibleDuplicate, .matchedTransfer: true
        case .new: row.existing != nil
        case .alreadyImported, .skipped, .invalid: false
        }
    }

    /// A transfer row whose other side is already in the vault as an
    /// income, an expense or a refund: the other bank's row imported
    /// without a rule, or the move typed by hand. Its transfer can replace
    /// that entry.
    nonisolated static func isReplace(_ row: StatementRow) -> Bool {
        guard row.kind == .transferWallet, let existing = row.existing else { return false }
        return existing.kind == .income || existing.kind == .expense || existing.kind == .refund
    }

    /// A row the import writes as a transfer in place of the entry it
    /// matched: flagged, yet written.
    nonisolated static func replaces(_ row: StatementRow) -> Bool {
        row.status == .possibleDuplicate && row.matchChoice == .replaceExisting
    }

    /// A row the review's box can leave out: a new one, or one that matched
    /// a transaction already in the vault, whatever becomes of it (kept,
    /// moved, replaced or imported beside it). Left out, it writes and
    /// records nothing. A transfer row standing for an entry has no "keep
    /// the one there" of its own (the transfer would be missing), so the box
    /// is its only way out.
    nonisolated static func takesTick(_ row: StatementRow) -> Bool {
        row.status == .new || isFlagged(row)
    }

    /// The match is an entry typed into another wallet than the row's (its
    /// account's, else the statement's, the wallet the core compared it
    /// with), standing for the same spend: it can be moved here rather than
    /// left where it is. An entry standing for a transfer is replaced, never
    /// moved.
    func canMove(_ row: StatementRow) -> Bool {
        guard !Self.isReplace(row), let wallet = row.existing?.walletId else { return false }
        return wallet != (row.walletId ?? walletId)
    }

    /// What becomes of a match nobody chose for, as the core says it
    /// (`defaultChoice`): import the row beside a match that more likely
    /// stands for another export's row (near the file's first or last days),
    /// move an entry found in a wallet also searched here, replace an entry
    /// standing for the transfer when it very likely is its other side (else
    /// import the row beside it), keep the match otherwise. Worked out the
    /// same way for a row the core said nothing of.
    func defaultChoice(for row: StatementRow) -> StatementMatchChoice {
        if let choice = row.defaultChoice { return choice }
        if Self.isReplace(row) { return .replaceExisting }
        return canMove(row) ? .moveExisting : .skip
    }

    /// What becomes of a flagged row: the user's choice, else the core's,
    /// never one the row's menu does not offer.
    func matchChoice(for row: StatementRow) -> StatementMatchChoice? {
        guard Self.isFlagged(row) else { return nil }
        if let choice = userChoice(for: row) { return choice }
        if let choice = row.matchChoice, availableChoices(for: row).contains(choice) { return choice }
        return defaultChoice(for: row)
    }

    /// The user's choice over the row's match, while it holds
    /// (`holds(_:for:)`): one made about another match, before a re-plan,
    /// or one the default has come to equal, is neither shown nor sent.
    private func userChoice(for row: StatementRow) -> StatementMatchChoice? {
        guard let decision = edits.matches[row.line], holds(decision, for: row) else { return nil }
        return decision.choice
    }

    /// A choice still means what it meant when it was made: the row still
    /// has a match, the same transaction, its menu offers the choice, and
    /// it is not what the core does anyway.
    private func holds(_ decision: MatchDecision, for row: StatementRow) -> Bool {
        Self.isFlagged(row) && row.existing?.id == decision.existing
            && availableChoices(for: row).contains(decision.choice)
            && decision.choice != defaultChoice(for: row)
    }

    /// The choices that mean something for a flagged row, in the menu's
    /// order. A transfer row standing for an entry either replaces it or is
    /// imported beside it: keeping the entry in its place would leave the
    /// transfer missing. An entry typed into a wallet also searched is moved
    /// here or the row imported beside it: kept where it is, it would go on
    /// standing for a spend of another wallet. Any other match is kept as
    /// the row's or imported beside. The box leaves any of them out.
    func availableChoices(for row: StatementRow) -> [StatementMatchChoice] {
        if Self.isReplace(row) { return [.replaceExisting, .importAnyway] }
        return canMove(row) ? [.moveExisting, .importAnyway] : [.skip, .importAnyway]
    }

    /// The default forgets the choice instead of sending it; a choice the
    /// row's menu does not offer is not taken.
    func setMatchChoice(_ choice: StatementMatchChoice, for row: StatementRow) {
        guard Self.isFlagged(row), availableChoices(for: row).contains(choice) else { return }
        if choice == defaultChoice(for: row) {
            edits.matches[row.line] = nil
        } else {
            edits.matches[row.line] = MatchDecision(choice: choice, existing: row.existing?.id)
        }
    }

    /// Every choice over a match, gone with a change that re-plans every
    /// row: the match it was about may be another now, or none.
    private func forgetMatchChoices() {
        if !edits.matches.isEmpty { edits.matches = [:] }
    }

    /// The choices a new preview shows no longer hold (about no match,
    /// another one, one the menu does not offer, or the default now):
    /// forgotten, so they are not sent again. Not the user's edit, so the
    /// rows marked after a sync stay marked.
    private func pruneMatchChoices(against preview: StatementPreview) {
        let rows = Dictionary(preview.rows.map { ($0.line, $0) }, uniquingKeysWith: { $1 })
        let stale = edits.matches.filter { line, decision in
            guard let row = rows[line] else { return true }
            return !holds(decision, for: row)
        }
        guard !stale.isEmpty else { return }
        let marked = changedLines
        for line in stale.keys { edits.matches[line] = nil }
        changedLines = marked
    }

    /// A flagged row, not a transfer standing for an entry, imported
    /// because its match more likely stands for another export's row: the
    /// core's default near the file's first or last days, which the review
    /// explains beside the match.
    func importsByDefault(_ row: StatementRow) -> Bool {
        !Self.isReplace(row) && Self.isFlagged(row)
            && defaultChoice(for: row) == .importAnyway && matchChoice(for: row) == .importAnyway
    }

    /// The transaction a flagged row matched is dated before the start day,
    /// in its own offset: the core lets an entry typed up to 3 days before
    /// it stand for one of the first rows, which the review points out.
    func matchPredatesStart(_ row: StatementRow) -> Bool {
        guard let since, Self.isFlagged(row), let existing = row.existing else { return false }
        return String(existing.occurredAt.prefix(10)) < since
    }

    /// A transfer row imported beside the entry it matched because that
    /// entry is not very likely its other side (days apart, typed by hand):
    /// the review says it may be, and that replacing it is one choice away.
    func mayReplace(_ row: StatementRow) -> Bool {
        Self.isReplace(row) && defaultChoice(for: row) == .importAnyway && matchChoice(for: row) == .importAnyway
    }

    /// One override per row the user changed, each carrying only what
    /// changed: its kind, an envelope other than the file's, what becomes of
    /// its match (only a choice its menu offers), that it is ticked off (a
    /// new row, or one that matched), and on a row written its note and, an
    /// entry, its category. An edit equal to what the row would be anyway
    /// sends nothing. A suggestion counts as a change, since only the app
    /// knows it; the row's own category does not, since the core applies it
    /// anyway. Emptying a field leaves the row's own note or category.
    var overrides: [StatementRowOverride] {
        guard let preview else { return [] }
        let choices = Dictionary(rowChoices.map { ($0.line, $0) }, uniquingKeysWith: { $1 })
        return preview.rows.compactMap { row -> StatementRowOverride? in
            let untouched = StatementRowOverride(line: row.line, category: nil, note: nil, skip: false)
            var override = choices[row.line] ?? untouched
            override.onMatch = userChoice(for: row)
            let tickedOff = Self.takesTick(row) && edits.excluded.contains(row.line)
            if tickedOff { override.skip = true }
            let written = !tickedOff && (row.status == .new || Self.replaces(row))
            if written, Self.takesCategory(row) {
                let text = categoryText(for: row).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, text != row.category { override.category = text }
            }
            if written, let typed = edits.notes[row.line] {
                let note = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty, note != row.note { override.note = note }
            }
            return override == untouched ? nil : override
        }
    }

    // MARK: - Import

    /// Imports the rows with the user's overrides, remembers the mapping and
    /// the target for the next file with this header, and reloads the
    /// window.
    ///
    /// When the vault syncs, a round runs first and the preview is planned
    /// again on what it brought. If any row is planned otherwise than in the
    /// preview the user saw (another device imported, kept or moved
    /// something meanwhile), nothing is written: the review shows the new
    /// plan with those rows marked (`changedLines`), and the next import,
    /// finding nothing new, writes it. A round that does not get through
    /// stops nothing.
    ///
    /// The preview on screen must be the plan of what is chosen now: a
    /// change its preview has not come back for yet (a wallet ticked and ↩
    /// pressed within the pause before the preview runs) writes nothing, the
    /// file is planned again and the sheet says so (`previewWasStale`).
    func runImport() async {
        guard previewInput != nil, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        guard await planIsCurrent() else { return }
        if sync != nil {
            let seen = preview
            await syncVault()
            await refreshPreview()
            guard let fresh = preview, previewProblem == nil else { return }
            changedLines = seen.map { Self.changedLines(from: $0, to: fresh) } ?? []
            guard changedLines.isEmpty else { return }
            guard await planIsCurrent() else { return }
        }
        guard let input = previewInput, let text, let vaultId, let detection else { return }
        let replacing = Set(
            preview?.rows.filter { Self.replaces($0) && !edits.excluded.contains($0.line) }.map(\.line) ?? []
        )
        do {
            let result = try await store.core.importStatement(
                vaultId: vaultId,
                text: text,
                mapping: input.mapping,
                options: input.options,
                overrides: overrides
            )
            mappings.remember(input.mapping, vaultId: vaultId, headers: detection.headers)
            mappings.remember(target, vaultId: vaultId, headers: detection.headers)
            replaced = replacing.subtracting(result.rejected.map(\.line)).count
            report = result
            problem = nil
            step = .report
            await store.reload()
        } catch {
            problem = StatementImportProblem(error)
        }
    }

    /// Whether the preview on screen was planned from what is chosen now;
    /// if not, it is planned again and the sheet says nothing was written.
    private func planIsCurrent() async -> Bool {
        if isPlanCurrent { return true }
        await refreshPreview()
        previewWasStale = true
        return false
    }

    /// The preview on screen is the plan of what is chosen now.
    var isPlanCurrent: Bool { preview != nil && plannedInput == previewInput }

    /// The lines planned otherwise in `fresh` than in `seen`, in what the
    /// user decides on: what becomes of the row, what it matched and what
    /// is done about it, its kind and the other wallet of a transfer. A line
    /// in only one of them is changed too.
    nonisolated static func changedLines(from seen: StatementPreview, to fresh: StatementPreview) -> Set<UInt32> {
        let before = Dictionary(seen.rows.map { ($0.line, $0) }, uniquingKeysWith: { $1 })
        var changed = Set(before.keys).subtracting(fresh.rows.map(\.line))
        for row in fresh.rows {
            guard let old = before[row.line] else {
                changed.insert(row.line)
                continue
            }
            let alike = old.status == row.status && old.matchChoice == row.matchChoice
                && old.existing?.id == row.existing?.id && old.kind == row.kind
                && old.counterWalletId == row.counterWalletId
            if !alike { changed.insert(row.line) }
        }
        return changed
    }
}

// MARK: - Sync

extension StatementImportModel {
    /// The longest the import waits for the engine: a round of its own, or
    /// one already running, then its own.
    static let syncPatience: Duration = .seconds(30)

    /// A sync round on `engine` for the import. Logged out, the vault is
    /// this Mac's alone and nothing waits. `syncNow()` returns at once while
    /// a round is already running, so that round is waited for and followed
    /// by one of the import's own, which then holds what the other pulled;
    /// past `syncPatience`, or offline, or refused, the round reads as
    /// failed and the import goes on with what this Mac has.
    static func syncRound(on engine: SyncEngine) -> SyncRound {
        { [weak engine] in
            guard let engine, engine.isLoggedIn else { return .synced }
            let deadline = ContinuousClock.now + syncPatience
            repeat {
                while engine.status == .syncing, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard ContinuousClock.now < deadline else { return .failed }
                await engine.syncNow()
            } while engine.status == .syncing
            switch engine.status {
            case .idle: return .synced
            case .syncing, .offline, .error: return .failed
            }
        }
    }
}

// MARK: - Supporting values

/// Why a chosen file is not a statement, before the core sees it.
enum StatementFileError: Error, Equatable {
    /// No text encoding reads it.
    case notText
    /// The first row names no column.
    case noHeader
}

/// A problem shown under the sheet's own buttons: an alert would wait behind the sheet.
struct StatementImportProblem: Equatable, Sendable {
    let headline: String
    /// What to do and the core's own message, or the system's; may be empty.
    let detail: String

    init(headline: String, detail: String = "") {
        self.headline = headline
        self.detail = detail
    }

    init(_ error: Error) {
        switch error {
        case let error as DomainError:
            self.init(headline: ErrorMessages.summary(for: error.code), detail: ErrorMessages.detail(for: error) ?? "")
        case StatementFileError.notText:
            self.init(headline: String(localized: "This file is not text"))
        case StatementFileError.noHeader:
            self.init(headline: String(localized: "The first row of the file names no column"))
        default:
            self.init(headline: String(localized: "Something went wrong"), detail: error.localizedDescription)
        }
    }
}

/// A `StatementAction` as a picker's flat choice; a transfer's wallet is picked beside it.
enum StatementActionChoice: String, CaseIterable, Identifiable {
    case expense
    case income
    case refund
    case transferIn
    case transferOut
    case skip
    case bySign

    var id: String { rawValue }

    /// What a row of the review can be made: every choice but `bySign`,
    /// which the review shows as the kind it resolved to.
    static let rowChoices: [StatementActionChoice] = [.expense, .income, .refund, .transferIn, .transferOut, .skip]

    init(_ action: StatementAction) {
        switch action {
        case .expense: self = .expense
        case .income: self = .income
        case .refund: self = .refund
        case .transferIn: self = .transferIn
        case .transferOut: self = .transferOut
        case .skip: self = .skip
        case .bySign: self = .bySign
        }
    }

    /// The action for this choice. Switching between the two transfers
    /// keeps the wallet already picked.
    func action(keeping current: StatementAction) -> StatementAction {
        let wallet = current.counterWalletId
        return switch self {
        case .expense: .expense
        case .income: .income
        case .refund: .refund
        case .transferIn: .transferIn(fromWalletId: wallet)
        case .transferOut: .transferOut(toWalletId: wallet)
        case .skip: .skip
        case .bySign: .bySign
        }
    }

    var isTransfer: Bool { self == .transferIn || self == .transferOut }
}

extension StatementMapping {
    /// The amount is in a money-out and a money-in column, either of which
    /// may still be blank, rather than in a single one.
    var splitsAmount: Bool { debitColumn != nil || creditColumn != nil }

    /// The two columns of a split amount as a picker holds them, blank until
    /// chosen.
    var moneyOutColumn: String {
        get { debitColumn ?? "" }
        set { debitColumn = newValue }
    }
    var moneyInColumn: String {
        get { creditColumn ?? "" }
        set { creditColumn = newValue }
    }

    /// The columns chosen for the amount: one, or money out and money in.
    var amountColumns: [String] {
        (splitsAmount ? [moneyOutColumn, moneyInColumn] : [amountColumn]).filter { !$0.isEmpty }
    }

    /// Names the amount's one column, or its two, as guessed, blank where
    /// the guess found none. The core takes one form or the other, never both.
    mutating func setAmountColumns(from guess: StatementColumnGuess, split: Bool) {
        amountColumn = split ? "" : guess.amount ?? ""
        debitColumn = split ? guess.split?.moneyOut ?? "" : nil
        creditColumn = split ? guess.split?.moneyIn ?? "" : nil
    }

    /// The mapping with `transform` applied to every action it names: the
    /// type rules', the fallback and the description rules'.
    func mappingActions(_ transform: (StatementAction) -> StatementAction) -> StatementMapping {
        var mapped = self
        mapped.typeRules = typeRules.map { StatementTypeRule(value: $0.value, action: transform($0.action)) }
        mapped.defaultAction = transform(defaultAction)
        mapped.descriptionRules = descriptionRules.map { rule in
            var mappedRule = rule
            mappedRule.action = rule.action.map(transform)
            return mappedRule
        }
        return mapped
    }
}

extension StatementAction {
    /// The other wallet of a transfer; `nil` for every other action.
    var counterWalletId: Uuid? {
        switch self {
        case .transferIn(let wallet): wallet
        case .transferOut(let wallet): wallet
        default: nil
        }
    }

    /// The same transfer with another wallet; any other action unchanged.
    func withCounterWallet(_ wallet: Uuid?) -> StatementAction {
        switch self {
        case .transferIn: .transferIn(fromWalletId: wallet)
        case .transferOut: .transferOut(toWalletId: wallet)
        default: self
        }
    }
}
