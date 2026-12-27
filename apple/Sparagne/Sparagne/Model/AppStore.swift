import Foundation
import Observation
import SparagneCore

/// An error on its way to the alert, titled by `summary`, with the core's stable `code`.
struct AppError: Identifiable, Equatable, Sendable, LocalizedError {
    let id = UUID()
    let code: String
    let message: String
    /// The names an ambiguous quick-add marker could have meant; empty
    /// otherwise. The alert offers them so the user can retype one.
    let candidates: [String]
    /// The fragment that was ambiguous (`QuickAddError.AmbiguousName`'s
    /// `name`), so `AppStore.resolveAmbiguous` knows what to replace in
    /// `quickAddText`. `nil` outside that one case.
    let ambiguousFragment: String?
    /// A headline more precise than the code's, when the error says what
    /// it is about: a person nobody here goes by, or several that match.
    private let headline: String?

    /// What can be done about it, when `message` is the core's English text;
    /// `nil` when the app wrote `message` itself, for the user to read.
    private let recovery: String?

    /// The localized headline for `code` (`ErrorMessages.swift`).
    var summary: String { headline ?? ErrorMessages.summary(for: code) }

    /// The alert's text under `summary`: `recovery` with the core's own words
    /// as its details, or the app's `message`.
    var explanation: String { ErrorMessages.explained(recovery, details: message) ?? "" }

    var errorDescription: String? { summary }

    init(
        code: String,
        message: String,
        candidates: [String] = [],
        ambiguousFragment: String? = nil,
        headline: String? = nil,
        recovery: String? = nil
    ) {
        self.code = code
        self.message = message
        self.candidates = candidates
        self.ambiguousFragment = ambiguousFragment
        self.headline = headline
        self.recovery = recovery
    }

    init(_ error: DomainError) {
        self.init(code: error.code, message: error.message, recovery: ErrorMessages.recovery(for: error))
    }

    /// `line` is the quick-add line the error is about. An ambiguous name
    /// does not say which marker carried it; the line does, and a `!` makes
    /// it a person.
    init(_ error: QuickAddError, line: String? = nil) {
        var fragment: String?
        var headline: String?
        switch error {
        case .AmbiguousName(let name, _):
            fragment = name
            if let line, AppStore.marker(carrying: name, in: line)?.marker == "!" {
                headline = ErrorMessages.ambiguousPerson
            }
        case .UnknownName(let kind, let name) where kind == "person":
            headline = ErrorMessages.unknownPerson(name)
        case .UnknownName(let kind, let name) where kind == "wallet":
            headline = String(localized: "No wallet matches “\(name)”")
        case .UnknownName(let kind, let name) where kind == "flow":
            headline = String(localized: "No flow matches “\(name)”")
        default:
            break
        }
        self.init(
            code: error.code,
            message: error.message,
            candidates: error.candidates,
            ambiguousFragment: fragment,
            headline: headline,
            recovery: ErrorMessages.recovery(for: error)
        )
    }
}

/// The window an undo toast counts down.
protocol UndoCountdown {
    var startedAt: Date { get }
    var duration: Duration { get }
}

extension UndoCountdown {
    var seconds: Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }

    var deadline: Date { startedAt.addingTimeInterval(seconds) }

    /// `0...1`, how much of the window has elapsed.
    func progress(at now: Date) -> Double {
        guard seconds > 0 else { return 1 }
        return min(max(now.timeIntervalSince(startedAt) / seconds, 0), 1)
    }
}

/// A void hidden from the table and not yet sent: the toast takes it back, its window elapsing sends it.
struct PendingUndo: Identifiable, Equatable, Sendable, UndoCountdown {
    /// The toast's own identity: a new void is a new toast, even for a row
    /// that was voided, undone and voided again.
    let id = UUID()
    /// The transactions being voided: one for a row, several for a selection.
    let ids: [Uuid]
    /// The vault the rows live in. Not necessarily the one on screen by the
    /// time the window elapses: the user can switch, and a pull can delete it.
    let vaultId: Uuid
    /// From the first of the rows to the last: where the core is asked for
    /// them once they are deleted. `nil` when one was not loaded.
    let span: DateInterval?
    let startedAt: Date
    let duration: Duration
}

/// One recurring period: a template and the day it fell due.
struct DuePeriod: Identifiable, Hashable, Sendable {
    let template: RecurringView
    let date: NaiveDate

    var id: String { "\(template.id)/\(date)" }
}

extension TransactionPatch {
    /// A patch that carries no field changes nothing, so it is never sent
    /// (`UpdateTransaction` refuses it).
    var isEmpty: Bool { self == TransactionPatch() }
}

extension RecurringPatch {
    /// Same rule as `TransactionPatch.isEmpty`: `UpdateRecurring` refuses an
    /// empty patch.
    var isEmpty: Bool { self == RecurringPatch() }
}

/// Everything the window shows and everything it can do; the domain state is query results.
@Observable
final class AppStore {
    // The core is reached only by awaiting `CoreActor`, so a long query costs a suspension,
    // not a frozen window: every entry point that touches it is `async`.

    /// A month of a personal ledger fits in one page in practice. A month that
    /// does not goes on page by page as the grid scrolls to its end
    /// (`loadMore`), and the export reads every page first (`loadAll`).
    static let pageSize: UInt32 = 1000
    static let lastVaultKey = "lastVaultId"
    /// The three toggles of the menus, kept under the keys the menus wrote
    /// them under, so the choices made before survive.
    static let showVoidedKey = "showVoided"
    static let showTransfersKey = "showTransfers"
    static let walletColumnKey = "showWalletColumn"
    static let ledgerColumnsKey = "ledgerColumnWidths"

    // MARK: Dependencies

    /// Not private: `SyncEngine` awaits the same actor, and the tests write
    /// rows as a second member of the vault.
    @ObservationIgnored let core: CoreActor
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let undoWindow: Duration
    /// Injected so tests do not wait out the real undo window.
    @ObservationIgnored private let sleeper: @Sendable (Duration) async throws -> Void
    /// What `createVault` gives a new vault (`DefaultCategories`). The app
    /// passes the list for its language; the tests leave it empty, so their
    /// vaults hold only the system categories and every `#name` they type is
    /// new.
    @ObservationIgnored private let defaultCategories: [DefaultCategory]
    /// Edit ▸ Undo and Redo for the ledger's writes, on the window's undo
    /// manager once the window hands it over (`AppStore+History.swift`).
    @ObservationIgnored let history = LedgerHistory()

    // MARK: Vaults

    private(set) var vaults: [VaultView] = []
    private(set) var currentVault: VaultView?
    /// True when the account has no vault yet and onboarding must run.
    private(set) var needsOnboarding = false
    /// Vaults the account may only read (a viewer's): `CoreActor` refuses to
    /// write to them and the views hide what would write. Fed by the sync
    /// engine from the server's roles.
    private(set) var readOnlyVaultIds: Set<Uuid> = []

    func setReadOnlyVaults(_ ids: Set<Uuid>) {
        let wasReadOnly = isReadOnly
        readOnlyVaultIds = ids
        // Every bulk action writes: rows picked before the role changed have
        // nothing left to be picked for.
        if isReadOnly { selection.clear() }
        // Nor can the cell being typed into be saved, nor the new line
        // registered: the Mastro has nothing open any more.
        if isReadOnly, !wasReadOnly { ledgerEditor.reset() }
        // Nor are the strip's periods to decide, when the role arrives after
        // the load.
        rebuildSummaryTodo()
    }

    /// Whether the vault on screen is read-only for this account.
    var isReadOnly: Bool {
        currentVault.map { readOnlyVaultIds.contains($0.id) } ?? false
    }

    /// Whether the window may offer to write at all: a vault on screen that
    /// this account does not only read. The grid's empty line, the setup
    /// tables' add lines and every cell that opens for editing follow it.
    var canWrite: Bool { currentVault != nil && !isReadOnly }

    /// The usernames of each vault's members, as the sync engine last heard
    /// them from the server (`SyncEngine.publishMembers`). `nil` while
    /// logged out and in a demo database, where no server checks a person;
    /// logged in, a vault missing from it is one whose members are not
    /// known yet.
    private(set) var vaultMembers: [Uuid: [String]]?

    func setVaultMembers(_ members: [Uuid: [String]]?) {
        vaultMembers = members
    }

    // MARK: Loaded data

    private(set) var snapshot: VaultSnapshot? {
        didSet { names = NameBook(snapshot: snapshot) }
    }
    /// The snapshot's wallets and envelopes by id, archived ones included:
    /// built once a load, not once a row.
    private(set) var names = NameBook(snapshot: nil)
    private(set) var categories: [CategoryView] = []
    private(set) var transactions: [TransactionView] = []
    private(set) var nextCursor: String?
    private(set) var allRows: [TransactionRow] = []
    /// The persons of the vault's live rows (`people()`): the PERSONA
    /// segmented control, and the names the summaries break down by. Who
    /// may be named on a new row is `assignablePeople`, a different list:
    /// a member who never had a row is in that one only, a former member
    /// with rows left behind in this one only.
    private(set) var peopleInRows: [String] = []
    /// The vault has a live income, expense or refund, in any year, besides
    /// the opening balances of its wallets. Without one the Riepilogo shows
    /// the first steps instead of its tables.
    private(set) var hasActivity = false
    /// Everything the ledger's summary panel draws.
    private(set) var summary: LedgerSummary?
    /// Everything the RIEPILOGO draws: the year of `month`, up to `month`.
    private(set) var year: YearSummary?
    /// When the last command was applied, for the status bar's "saved at".
    private(set) var savedAt: Date?

    // MARK: The RIEPILOGO beyond its table
    //
    // Read with the year, from the same visit, so none of them describes a
    // different month, person or vault from the table.

    /// The year's categories, heaviest first, eight and "other".
    private(set) var yearCategories: [CategoryShare] = []
    /// The months x categories grid.
    private(set) var categoryHeat: CategoryHeat?
    /// Every active envelope's year.
    private(set) var envelopeYear: EnvelopeYear?
    /// Every active flow at the end of the month on screen, in the order its
    /// cards are drawn.
    private(set) var flowCards: [FlowCard] = []
    /// The cash-flow Sankey of the month on screen, for the PERSONA filter,
    /// `nil` when the month earned and spent nothing.
    private(set) var sankeyMonth: CashFlowSankey?
    /// The same for the year so far.
    private(set) var sankeyYear: CashFlowSankey?
    /// What the recurring expenses commit a month, `nil` without any.
    private(set) var fixedCosts: FixedCosts?
    /// The strip of things to do; empty, it is not drawn.
    private(set) var summaryTodo: [SummaryTodoItem] = []
    /// The year's category totals as the core gave them, for the strip's
    /// count of rows without a category when the strip is redone without a
    /// load (a role that changed).
    @ObservationIgnored private var yearCategoryTotals: [CategoryTotals] = []
    /// The year's heaviest expenses, largest first.
    private(set) var topExpenses: [TopExpense] = []
    /// A row the Mastro's grid scrolls to (`reveal`), and then sets back to
    /// `nil`: not `private(set)`, the grid consumes it. It does so only once
    /// the row is among `rows`; a load of the list on screen that does not
    /// hold it (voided, past the first page, another month by now) sets it
    /// back to `nil` itself, and so does another vault.
    var revealedRow: Uuid?

    /// Active and archived categories, for the Categories table;
    /// `categories` above stays active-only, for pickers.
    private(set) var windowCategories: [CategoryView] = []
    private(set) var categoryAliases: [AliasView] = []

    /// The categories used in the last 90 days, most recent first: the tier
    /// the CATEGORY cells' list puts first (`CategoryCompletion`).
    private(set) var recentCategoryIds: [Uuid] = []
    /// Whether a write may have changed what is recent since the last load
    /// (`loadCategoryCompletion`).
    @ObservationIgnored private var completionIsStale = true

    // MARK: Recurring

    /// Periods still waiting for a decision, refreshed on every `reload()`
    /// so the top bar's due pill (`DuePill`, `Views/Chrome/TopBar.swift`), the
    /// Ricorrenze tab and the Mastro's pending rows stay current without a
    /// separate poll.
    private(set) var pendingRecurringItems: [PendingRecurring] = []
    /// Every template, active and archived, refreshed on every `reload()`.
    private(set) var recurringTemplates: [RecurringView] = []
    /// The periods of the next days, soonest first, for the Ricorrenze tab's
    /// agenda. Written only by that tab's loader (`AppStore+Recurring.swift`),
    /// hence not `private(set)`: an extension in another file has to set it.
    var upcomingRecurring: [DuePeriod] = []

    // MARK: Allocation

    /// The vault's allocation plan, `nil` until one is made; with the period
    /// waiting for a decision and the incomes it would share out, refreshed
    /// on every `reload()` like the due recurring periods, so the Riparto
    /// tab's count and card follow a sync.
    private(set) var allocationPlan: AllocationPlanView?
    private(set) var pendingAllocation: PendingAllocation?
    private(set) var allocationBase = AllocationBase(total: 0, incomes: [])

    // MARK: Loans

    /// Every loan of the vault, archived included, by name, refreshed on
    /// every `reload()` like the plan: the Patrimonio tab.
    private(set) var loans: [LoanView] = []
    /// Every active loan as of today: residual, progress, next installment.
    private(set) var loanOverview: [LoanOverview] = []
    /// The amount a linked template's due date is recorded with, by template
    /// and due date: what `execution()` sends as `ExecuteRecurring.amount`.
    private(set) var linkedInstallments: [LinkedInstallment] = [] {
        didSet { installmentsByPeriod = LinkedInstallment.index(linkedInstallments) }
    }
    /// `linkedInstallments` by template and month (`LinkedInstallment.key`),
    /// for `installmentAmount`, which every due row asks.
    private(set) var installmentsByPeriod: [String: Int64] = [:]

    // MARK: Homes and net worth

    /// Every home of the vault, archived included, by name. Written only by
    /// the loader in `AppStore+Assets.swift`, hence not `private(set)`.
    var assets: [AssetView] = []
    /// The Patrimonio figures as of today, for the household and each
    /// person; `nil` until loaded. Written like `assets`.
    var wealthSummary: WealthSummary?

    /// The plan's decided periods, most recent first. Written only by the
    /// loader in `AppStore+Allocation.swift`, hence not `private(set)`.
    var allocationRuns: [AllocationRunView] = []
    /// The last Distribuisci, while its toast offers to undo it.
    var allocationUndo: AllocationUndo?
    /// A reopen on its way: the toast's Annulla and the history's go one at
    /// a time, so the second never reaches a period the first reopened.
    var allocationReopening = false
    /// The history is asking before a reopen; the toast steps aside meanwhile.
    var allocationConfirmingReopen = false
    /// The last move between flows or wallets, while its toast offers to
    /// undo it (`AppStore+Move.swift`).
    var moveUndo: MoveUndo?
    /// The last kind change that took rows out of the list on screen, while
    /// its toast offers to show them (`AppStore+KindChange.swift`).
    var kindMoveNotice: KindMoveNotice?

    /// Rows per category id over the last 12 months, voided excluded: the
    /// usage column of the SETUP categories. Written only by its loader
    /// (`AppStore+Usage.swift`), so not `private(set)` for the same reason.
    var categoryUsage: [Uuid: Int] = [:]

    // MARK: Filters and view state

    /// The month the ledger reads and writes. Changing
    /// it reloads the rows and every aggregate together, so the panel never
    /// describes a different month from the table.
    ///
    /// A `didSet` cannot await, so it queues the reload; `settle()` is how a
    /// caller waits for the queue to drain.
    ///
    /// The Mastro's cell being typed into is saved first, while the rows it
    /// belongs to are still the ones loaded, and its new line registered if
    /// it has an amount (`LedgerEditor.finish`); the new line then starts
    /// over on the new month. A save refused is lost, its error on the alert.
    var month = MonthKey(Date()) {
        willSet { if newValue != month { ledgerEditor.finish() } }
        didSet {
            if month != oldValue {
                ledgerEditor.reset()
                filtersChanged()
            }
        }
    }

    /// ⌥⌘← and ⌥⌘→, and the palette: `months` back (negative) or forward.
    func stepMonth(by months: Int) {
        month = month.adding(months: months)
    }

    /// The palette's Current Month: the month `today` falls in.
    func showCurrentMonth(today: Date = Date()) {
        month = MonthKey(today)
    }

    /// Nuova ricorrenza…: the Ricorrenze tab, its inspector on a new
    /// template (`newRecurringRequested`). Nothing for a vault only read.
    func requestNewRecurring() {
        guard canWrite else { return }
        newRecurringRequested = true
        tab = .recurring
    }

    /// «Apri ricorrenza»: the Ricorrenze tab, its inspector on the template
    /// with `id` (`recurringFocus`).
    func openRecurring(_ id: Uuid) {
        recurringFocus = id
        tab = .recurring
    }
    /// USCITE or ENTRATE. The Mastro's cell is saved first and the new line
    /// starts over, as with the month.
    var direction: LedgerDirection = .expenses {
        willSet { if newValue != direction { ledgerEditor.finish() } }
        didSet {
            if direction != oldValue {
                ledgerEditor.reset()
                filtersChanged()
            }
        }
    }
    /// The PERSONA filter: `nil` is everybody. The Mastro's cell is saved
    /// first and the new line starts over, as with the month, when the user
    /// changes it. A filter the reload clears, because a sync took the
    /// person's last row away, leaves the cell being typed into alone: the
    /// rows that went are `LedgerEditor.rowsChanged`'s to deal with.
    var person: String? {
        willSet { if newValue != person, !clearingStaleFilter { ledgerEditor.finish() } }
        didSet {
            if person != oldValue {
                if !clearingStaleFilter { ledgerEditor.reset() }
                filtersChanged()
            }
        }
    }
    /// The Mastro's flow filter: `nil` is every flow. Like PERSONA, a change
    /// saves the cell first and starts the new line over, which then lands
    /// on the flow picked (`RowDraft.blank`). The moves to and from the flow
    /// are listed in either direction, whatever the Trasferimenti chip says
    /// (`filter`). Not remembered: flow ids belong to one vault, and a vault
    /// switch clears it; so does a reload that no longer finds the flow
    /// among the active ones.
    var flowFilter: Uuid? {
        willSet { if newValue != flowFilter, !clearingStaleFilter { ledgerEditor.finish() } }
        didSet {
            if flowFilter != oldValue {
                if !clearingStaleFilter { ledgerEditor.reset() }
                filtersChanged()
            }
        }
    }
    /// Which of the two views is on screen; no reload, the data is the same.
    /// The window opens on the RIEPILOGO.
    ///
    /// Leaving the Mastro saves its cell and registers its new line, as a
    /// click outside the grid does. A cell that refuses to save stays as it
    /// was typed, being edited, for when the Mastro comes back.
    var tab: LedgerTab = .summary {
        willSet { if tab == .ledger, newValue != .ledger { ledgerEditor.finish() } }
        didSet { if tab != oldValue { tabFilter = "" } }
    }
    /// Nuova ricorrenza… was asked for (Vault menu, palette, the tab's add
    /// button): the Ricorrenze tab opens its inspector on a new template,
    /// when it appears or at once if it is on screen, and sets this back
    /// (`RecurringTab`).
    var newRecurringRequested = false
    /// The template «Apri ricorrenza» asked for: the Ricorrenze tab selects
    /// it, when it appears or at once if it is on screen, and sets this back
    /// (`RecurringTab`).
    var recurringFocus: Uuid?
    /// What the top bar's search field holds on the Ricorrenze and the Setup
    /// tabs, which filter their tables locally. Apart from `searchText` so
    /// that typing there never reloads the ledger; cleared with the tab and
    /// the vault, since it named rows of the table that is gone.
    var tabFilter = ""
    /// The deleted rows, struck through. Hiding them, like showing or hiding
    /// the transfers, can take the row of the Mastro's cell off screen, so
    /// the cell is saved first; the cursor goes with its row, if it goes
    /// (`LedgerEditor.rowsChanged`). Remembered, as the menu's toggle is.
    var showVoided: Bool {
        willSet { if newValue != showVoided { ledgerEditor.saveEditedCell() } }
        didSet {
            guard showVoided != oldValue else { return }
            defaults.set(showVoided, forKey: Self.showVoidedKey)
            filtersChanged()
        }
    }
    /// Transfers are in neither direction, so the Ledger menu opts into them.
    var showTransfers: Bool {
        willSet { if newValue != showTransfers { ledgerEditor.saveEditedCell() } }
        didSet {
            guard showTransfers != oldValue else { return }
            defaults.set(showTransfers, forKey: Self.showTransfersKey)
            filtersChanged()
        }
    }
    /// The optional WALLET column. Display only: it
    /// changes what the grid draws and what ⌥⌘E writes, never what is loaded,
    /// so it does not reload.
    var showWalletColumn: Bool {
        didSet {
            guard showWalletColumn != oldValue else { return }
            defaults.set(showWalletColumn, forKey: Self.walletColumnKey)
            ledgerEditor.walletColumnChanged()
        }
    }
    /// The ledger's column widths, dragged in its header. Display only, as the
    /// WALLET column is; saved when a drag ends (`saveLedgerColumns`), not at
    /// every step of it.
    var ledgerColumns = LedgerColumnWidths()
    /// Debounced by the view; call `reload()` when it settles. The selection
    /// goes at the first keystroke, not with the reload: it named rows of the
    /// list being narrowed.
    var searchText = "" { didSet { if searchText != oldValue { selection.clear() } } }
    /// How far the search looks. Past the month, what it finds is
    /// `searchResults`, shown in the grid's place (`AppStore+Search.swift`).
    var searchScope: SearchScope = .month { didSet { if searchScope != oldValue { filtersChanged() } } }
    /// Written only by the loader in `AppStore+Search.swift`, hence not
    /// `private(set)`; `nil` while no search goes past the month.
    var searchResults: SearchResults?
    /// Which search may write `searchResults`, as `loadGeneration` does for
    /// the month.
    @ObservationIgnored var searchGeneration = 0
    var quickAddText = ""

    /// The rows picked for a bulk action, with the gestures and the actions
    /// in `AppStore+Selection.swift` (which is why the setter is not private).
    /// It names rows of one list, so the month, the vault and every filter
    /// clear it.
    var selection = RowSelection()

    /// The Mastro's cursor and the cell being typed into: here rather than in
    /// the grid, so a tab switch keeps it and a change of month, list or
    /// vault saves it first (`LedgerEditor.finish`).
    @ObservationIgnored let ledgerEditor = LedgerEditor()

    // MARK: Transient

    private(set) var pendingUndo: PendingUndo?
    @ObservationIgnored private(set) var undoTask: Task<Void, Never>?
    var presentedError: AppError?

    /// Sticky quick-add defaults: the wallet and envelope last written to.
    private(set) var lastWalletId: Uuid?
    private(set) var lastFlowId: Uuid?

    @ObservationIgnored private let loads = SerialQueue()
    /// Which reload may write the state: a slower one that started earlier
    /// must not overwrite a newer month with what it found. Readable, with
    /// the one whose rows are on screen, so the Mastro's editor can tell a
    /// load that started after one of its writes landed from one that did
    /// not (`LedgerEditor.shown`).
    @ObservationIgnored private(set) var loadGeneration = 0
    /// The reload whose rows are on screen, by its `loadGeneration`.
    @ObservationIgnored private(set) var deliveredGeneration = 0
    /// A PERSONA or flow filter the reload found stale is being cleared: the
    /// store's doing, not the user's, so the Mastro's cell is left as it is.
    @ObservationIgnored private var clearingStaleFilter = false
    /// The filter the rows on screen were loaded with. The next page has to
    /// continue that query, not whatever the search field says now.
    @ObservationIgnored private var loadedFilter: TransactionFilter?
    /// The next page on its way, if any (`loadMore`).
    @ObservationIgnored private var pageLoad: Task<Void, Never>?

    init(
        core: CoreActor,
        defaults: UserDefaults = .standard,
        undoWindow: Duration = .seconds(5),
        sleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        defaultCategories: [DefaultCategory] = []
    ) {
        self.core = core
        self.defaults = defaults
        self.undoWindow = undoWindow
        self.sleeper = sleeper
        self.defaultCategories = defaultCategories
        showVoided = defaults.bool(forKey: Self.showVoidedKey)
        showTransfers = defaults.bool(forKey: Self.showTransfersKey)
        showWalletColumn = defaults.bool(forKey: Self.walletColumnKey)
        ledgerColumns = LedgerColumnWidths(stored: defaults.dictionary(forKey: Self.ledgerColumnsKey))
        currentAuthor = core.initialAuthor
        ledgerEditor.attach(self)
    }

    /// Keeps the widths dragged in the ledger's header for the next launch.
    func saveLedgerColumns() {
        defaults.set(ledgerColumns.stored, forKey: Self.ledgerColumnsKey)
    }

    /// View > Reset Column Widths: every column back to the width it opens at.
    func resetLedgerColumns() {
        ledgerColumns = LedgerColumnWidths()
        saveLedgerColumns()
    }

    /// The engine calls this on login and logout, and when Settings change
    /// the local name: the core stamps it on every command from now on.
    func setAuthor(_ name: String) async {
        let previous = currentAuthor
        await core.setAuthor(name)
        currentAuthor = name
        // The Mastro's new line is for the author unless its PERSONA cell
        // was set to someone else: it follows the new name.
        if ledgerEditor.newLine.person == previous { ledgerEditor.newLine.person = name }
    }

    // MARK: - Derived

    var currency: Currency { snapshot?.currency ?? .eur }

    /// Who the log will credit the next command to: the PERSONA of a new row.
    /// Stored rather than read off the actor, so the empty line redraws when
    /// the engine or Settings change the name (`setAuthor`).
    private(set) var currentAuthor: String

    /// Active wallets, for the pickers.
    var wallets: [WalletView] { snapshot?.wallets.filter { !$0.archived } ?? [] }

    /// Active envelopes, Unallocated first (the core already orders them).
    var flows: [FlowView] { snapshot?.flows.filter { !$0.archived } ?? [] }

    /// The archived rows at the bottom of the SETUP tables, where they can be
    /// restored.
    var archivedWallets: [WalletView] { snapshot?.wallets.filter { $0.archived } ?? [] }

    /// Unallocated is never archived, so it never needs to appear here.
    var archivedFlows: [FlowView] { snapshot?.flows.filter { $0.archived && !$0.isUnallocated } ?? [] }

    /// Loaded rows minus those waiting on the undo toast.
    var rows: [TransactionRow] { withoutPendingVoid(allRows) }

    /// `rows` minus those waiting on the undo toast.
    func withoutPendingVoid(_ rows: [TransactionRow]) -> [TransactionRow] {
        guard let pending = pendingUndo, pending.vaultId == currentVault?.id else { return rows }
        let hidden = Set(pending.ids)
        return rows.filter { !hidden.contains($0.id) }
    }

    func flowName(_ flow: FlowView) -> String {
        flow.isUnallocated ? NameBook.unallocatedLabel : flow.name
    }

    // MARK: - The load queue

    /// A filter changed: what is selected belonged to the old list, and the
    /// new one has to be loaded.
    private func filtersChanged() {
        selection.clear()
        scheduleReload()
    }

    /// Queues a reload behind whatever is already loading. The filters are
    /// plain properties so the views can bind to them, and a `didSet` cannot
    /// await.
    ///
    /// Not private: `reveal` queues one when only the search changed, which
    /// reloads nothing by itself (the window debounces it).
    func scheduleReload() {
        loads.enqueue { [weak self] in await self?.reload() }
    }

    /// Waits until every queued reload has finished, including any a reload
    /// queued itself (a stale PERSONA being cleared). The views never need
    /// this; anything that reads the store straight after writing a filter
    /// does. The Mastro's cells saved and an undo or redo pressed before are
    /// written first.
    func settle() async {
        await ledgerEditor.settle()
        await history.settle()
        await loads.settle()
    }

    // MARK: - Lifecycle

    /// Loads the vault list and restores the last selected vault, or flags
    /// that onboarding is needed.
    func bootstrap() async {
        await guarded {
            vaults = try await core.read { try $0.vaults() }
            guard !vaults.isEmpty else {
                needsOnboarding = true
                return
            }
            needsOnboarding = false
            let stored = defaults.string(forKey: Self.lastVaultKey)
            await select(vaults.first { $0.id == stored } ?? vaults[0])
        }
    }

    /// Re-reads everything after the log changed underneath the window: a
    /// sync that rebased the projection, a vault joined from the server, or
    /// a login that relabelled the outbox.
    func refreshAfterSync() async {
        await guarded { try await adoptVaultList() }
    }

    /// Re-reads the vault list and keeps the selection where it can: the
    /// same vault when it still exists (fresh, so a rename shows), the
    /// remembered one or the first otherwise, onboarding when none is left.
    private func adoptVaultList() async throws {
        vaults = try await core.read { try $0.vaults() }
        // A pull can delete the vault a void is waiting in. Its rows went
        // with it, so the void has nothing left to do, and flushing it on
        // the way to another vault would only bring back a "Not found".
        if let pending = pendingUndo, !vaults.contains(where: { $0.id == pending.vaultId }) {
            undo()
        }
        guard !vaults.isEmpty else {
            needsOnboarding = true
            currentVault = nil
            history.clear()
            // The Mastro's cell went with its vault: nowhere to save it.
            ledgerEditor.reset()
            await reload()
            return
        }
        needsOnboarding = false
        if let current = currentVault, let fresh = vaults.first(where: { $0.id == current.id }) {
            currentVault = fresh
            await reload()
        } else {
            let stored = defaults.string(forKey: Self.lastVaultKey)
            await select(vaults.first { $0.id == stored } ?? vaults[0])
        }
    }

    func select(_ vault: VaultView) async {
        // The Mastro's cell being typed into, and its new line, belong to the
        // vault being left: written there, and waited for, before the vault
        // on screen changes under the write. A vault a sync deleted has
        // nowhere to write them.
        if let leaving = currentVault, vaults.contains(where: { $0.id == leaving.id }) {
            ledgerEditor.finish()
            await ledgerEditor.settle()
        }
        currentVault = vault
        defaults.set(vault.id, forKey: Self.lastVaultKey)
        lastWalletId = nil
        lastFlowId = nil
        // The vault being left's: the tabs load their own lists again, and
        // the templates come with the reload below.
        windowCategories = []
        categoryAliases = []
        recentCategoryIds = []
        recurringTemplates = []
        upcomingRecurring = []
        allocationRuns = []
        categoryUsage = [:]
        selection.clear()
        // It names a flow of the vault being left; the reload below fetches
        // the whole month, so the queued one only repeats it.
        clearingStaleFilter = true
        flowFilter = nil
        clearingStaleFilter = false
        // It names a row of the vault being left.
        revealedRow = nil
        searchResults = nil
        tabFilter = ""
        // A void still counting down is not undone by leaving: it carries its
        // own vault, so it lands where its rows are, and the vault it left
        // is not reloaded for nothing.
        await flushPendingUndo()
        // The steps name rows of the vault being left: ⌘Z here must not
        // reach back into it.
        history.clear()
        await reload()
        // After the load, so the new line starts on this vault's envelope.
        ledgerEditor.reset()
    }

    /// Snapshot, categories, the summary aggregates and the first page of
    /// transactions: one visit to the core, one consistent window.
    func reload() async {
        guard let vault = currentVault else {
            snapshot = nil
            categories = []
            transactions = []
            allRows = []
            nextCursor = nil
            loadedFilter = nil
            peopleInRows = []
            hasActivity = false
            summary = nil
            year = nil
            yearCategories = []
            categoryHeat = nil
            envelopeYear = nil
            flowCards = []
            sankeyMonth = nil
            sankeyYear = nil
            fixedCosts = nil
            summaryTodo = []
            yearCategoryTotals = []
            topExpenses = []
            pendingRecurringItems = []
            recurringTemplates = []
            allocationPlan = nil
            pendingAllocation = nil
            allocationBase = AllocationBase(total: 0, incomes: [])
            loans = []
            loanOverview = []
            linkedInstallments = []
            clearWealth()
            searchResults = nil
            ledgerEditor.rowsChanged()
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        completionIsStale = true
        let request = loadRequest(vaultId: vault.id)
        await guarded {
            let loaded = try await core.load(request)
            // A newer month asked for its own load while this one was in the
            // air: the answer on the table is the stale one, so drop it.
            guard generation == loadGeneration else { return }
            deliveredGeneration = generation
            snapshot = loaded.snapshot
            categories = loaded.categories
            transactions = loaded.page.items
            nextCursor = loaded.page.nextCursor
            loadedFilter = request.filter
            peopleInRows = loaded.people
            // More than a page of openings alone is no vault starting out.
            hasActivity = loaded.latest.nextCursor != nil || loaded.latest.items.contains {
                !TransactionRow.isOpening($0.category, isSystem: $0.categoryIsSystem)
            }
            // Before the due list, which leaves out the periods of a zero part.
            linkedInstallments = loaded.linkedInstallments
            pendingRecurringItems = recordable(loaded.pendingRecurring)
            // Every template, archived included, as the Ricorrenze tab lists
            // them: a sync that brings one keeps that tab current too.
            recurringTemplates = loaded.recurringTemplates
            allocationPlan = loaded.allocationPlan
            pendingAllocation = loaded.pendingAllocation
            allocationBase = loaded.allocationBase
            loans = loaded.loans
            loanOverview = loaded.loanOverview
            takeWealth(from: loaded)
            summary = Self.summary(month: month, from: loaded)
            let year = Self.year(month: month, from: loaded, person: person, today: MonthKey(Date()))
            self.year = year
            loadYearExtras(from: loaded, year: year)
            rebuildRows()
            // A sync or a void can take selected rows away: they must not
            // ride along, unseen, in the next bulk action.
            selection.retain(Set(rows.map(\.id)))
            // Nor may the Mastro's cursor stay on a row that is gone.
            ledgerEditor.rowsChanged()
            selectRevealedRow()
            // The list on screen came back without the row asked for: voided,
            // past the first page, or another month by now. Kept, the id
            // would select the row under the user on a later load of its
            // month. A load that answered filters changed since (one in the
            // air when the row was asked for) says nothing about it.
            if let id = revealedRow, request.filter == filter, !rows.contains(where: { $0.id == id }) {
                revealedRow = nil
            }
            // A person who has left the vault's history must not stay
            // selected, or the ledger shows an empty month with no way back.
            // Clearing it queues the reload that fetches the whole month.
            if let person, !peopleInRows.contains(person) {
                clearingStaleFilter = true
                self.person = nil
                clearingStaleFilter = false
            }
            // The same for a flow archived or deleted since it was picked.
            if let flowFilter, !flows.contains(where: { $0.id == flowFilter }) {
                clearingStaleFilter = true
                self.flowFilter = nil
                clearingStaleFilter = false
            }
        }
        await loadSearchResults()
    }

    /// The window on screen, as the core wants it.
    private func loadRequest(vaultId: Uuid) -> VaultLoadRequest {
        let bounds = month.bounds()
        let trailing = month.trailingYear()
        let epoch = CoreDate.utcString(Date(timeIntervalSince1970: 0))
        let yearBounds = MonthKey.yearBounds(month.year)
        return VaultLoadRequest(
            vaultId: vaultId,
            filter: filter,
            limit: Self.pageSize,
            monthFrom: bounds.from,
            monthTo: bounds.to,
            previousStart: CoreDate.utcString(month.adding(months: -1).start()),
            trailingBounds: trailing.bounds,
            yearBounds: [epoch] + yearBounds,
            previousYearBounds: MonthKey.yearBounds(month.year - 1),
            yearFrom: yearBounds[0],
            yearTo: bounds.to,
            person: person,
            today: CoreDate.day(Date())
        )
    }

    /// The panel's six aggregates, as they came back from one visit.
    private static func summary(month: MonthKey, from loaded: VaultLoad) -> LedgerSummary {
        let empty = PeriodTotals(income: 0, expense: 0, refund: 0, netExpense: 0)
        return LedgerSummary(
            month: month,
            flowPerson: loaded.flowPerson,
            categories: loaded.categoryTotals,
            totals: loaded.monthPair.count > 1 ? loaded.monthPair[1] : empty,
            previous: loaded.monthPair.first ?? empty,
            trailing: loaded.trailing,
            trailingMonths: month.trailingYear().months
        )
    }

    /// The RIEPILOGO's year: the `year_breakdown` rows of the same visit,
    /// folded into the table the view draws. `today` is a parameter, not the
    /// clock, so the function stays pure.
    ///
    /// Every wallet goes in, archived ones too: one emptied in March still
    /// held money in January, and its column says so.
    private static func year(
        month: MonthKey,
        from loaded: VaultLoad,
        person: String?,
        today: MonthKey
    ) -> YearSummary {
        YearSummary.build(
            year: month.year,
            upTo: month,
            rows: loaded.year,
            previousRows: loaded.previousYear,
            vaultPeople: loaded.people,
            person: person,
            today: today
        )
    }

    /// Everything the RIEPILOGO draws besides its table, from the same visit
    /// and for the same month and person. After `pendingRecurringItems`,
    /// which the strip of things to do counts.
    private func loadYearExtras(from loaded: VaultLoad, year: YearSummary) {
        yearCategories = SummaryCategories.rows(loaded.yearCategories)
        categoryHeat = CategoryHeat.build(buckets: loaded.categoryBuckets, shares: yearCategories, upTo: month)
        // The envelopes are the family's whatever PERSONA says, in the table
        // and on the cards: their figures come from the unfiltered matrices,
        // and so do the table's columns, every person of the vault's rows in
        // the core's order.
        envelopeYear = EnvelopeYear.build(
            flows: flows,
            flowPerson: loaded.yearFlowPerson,
            transfers: loaded.yearFlowTransfers,
            balances: loaded.flowBalances,
            upTo: month,
            people: loaded.people
        )
        flowCards = FlowCard.cards(
            flows: flows,
            month: EnvelopeYear.build(
                flows: flows,
                flowPerson: loaded.flowPerson,
                transfers: loaded.flowTransfers,
                balances: loaded.flowBalances,
                upTo: month,
                people: []
            )
        )
        // Archived flows included: one archived in the year still spent in it.
        let allFlows = loaded.snapshot.flows
        sankeyMonth = CashFlowSankey.build(
            income: loaded.categoryTotals,
            expenses: loaded.monthFlowCategories,
            flows: allFlows
        )
        sankeyYear = CashFlowSankey.build(
            income: loaded.yearCategories,
            expenses: loaded.yearFlowCategories,
            flows: allFlows
        )
        // Under PERSONA, `year.person` keeps the templates to that person's.
        fixedCosts = FixedCosts.build(templates: Self.counted(loaded.recurringTemplates, idle: idlePayers()), year: year)
        yearCategoryTotals = loaded.yearCategories
        rebuildSummaryTodo()
        topExpenses = loaded.yearTopExpenses
    }

    /// The strip from what is loaded: only what this account can act on, so
    /// a vault it only reads has no periods to decide, recurring or of the
    /// allocation plan. The rows without a category follow PERSONA, like the
    /// lookup their chip opens (`revealFirstUncategorized`).
    private func rebuildSummaryTodo() {
        summaryTodo = SummaryTodo.items(
            dueRecurring: actionableDueCount,
            pendingAllocation: isReadOnly ? nil : pendingAllocation,
            yearCategories: yearCategoryTotals
        )
    }

    /// The row `reveal` asked for, selected alone once its month is on
    /// screen. Left to the grid to scroll to and clear; a vault only read
    /// has no selection to make. Not private: `reveal` calls it straight
    /// away when the row's list is the one already on screen.
    func selectRevealedRow() {
        guard let id = revealedRow, canWrite, rows.contains(where: { $0.id == id }) else { return }
        selection.clear()
        selection.toggle(id)
    }

    /// Appends the next page, if any: the grid asks when its last row comes
    /// into view. A caller that arrives while a page is already on its way
    /// waits for that one instead of asking twice for the same cursor.
    func loadMore() async {
        if let inFlight = pageLoad {
            await inFlight.value
            return
        }
        guard let vault = currentVault, let cursor = nextCursor, let filter = loadedFilter else { return }
        let generation = loadGeneration
        let load = Task { [weak self] in
            guard let self else { return }
            await guarded {
                let page = try await core.read { [limit = Self.pageSize] in
                    try $0.listTransactions(vaultId: vault.id, filter: filter, limit: limit, cursor: cursor)
                }
                // A reload landed meanwhile: its first page replaced the rows
                // this one would continue.
                guard generation == loadGeneration, cursor == nextCursor else { return }
                transactions.append(contentsOf: page.items)
                nextCursor = page.nextCursor
                rebuildRows()
            }
        }
        pageLoad = load
        await load.value
        pageLoad = nil
    }

    /// Every remaining page of the month, for what must see all of it and
    /// not just what has been scrolled to: the ⌥⌘E export.
    func loadAll() async {
        while let cursor = nextCursor {
            await loadMore()
            // A refused page (the alert is up) or a reload that took over:
            // stop rather than ask for the same cursor for ever.
            if nextCursor == cursor { return }
        }
    }

    private var filter: TransactionFilter {
        let bounds = month.bounds()
        return listFilter(from: bounds.from, to: bounds.to, ascending: true)
    }

    /// What the Mastro's filters and its search ask for, between two moments;
    /// `nil` for no limit on that side.
    func listFilter(from: UtcDateTime?, to: UtcDateTime?, ascending: Bool) -> TransactionFilter {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Transfers belong to neither direction; the View menu adds them to
        // whichever one is showing rather than replacing it. Under a flow
        // filter the moves in and out of the flow are always there: they are
        // half of what its card counts. A wallet move never has a flow leg,
        // so it could not match anyway.
        let kinds: [TransactionKind] = if showTransfers {
            direction.kinds + [.transferWallet, .transferFlow]
        } else if flowFilter != nil {
            direction.kinds + [.transferFlow]
        } else {
            direction.kinds
        }
        return TransactionFilter(
            from: from,
            to: to,
            kinds: kinds,
            includeVoided: showVoided,
            includeTransfers: showTransfers || flowFilter != nil,
            flowId: flowFilter,
            text: text.isEmpty ? nil : text,
            person: person,
            ascending: ascending
        )
    }

    private func rebuildRows() {
        allRows = transactions.map { TransactionRow(view: $0, names: names) }
    }

    // MARK: - Vault and entity creation

    /// Onboarding: a vault, then what it starts with (`firstContents`) as one
    /// batch.
    func createVault(name: String, walletName: String, openingBalance: Int64) async {
        await guarded {
            let receipt = try await core.createVault(name: name)
            guard let vaultId = receipt.resultId else {
                throw DomainError.InvalidCommand(message: "the vault command returned no id")
            }
            try await core.executeBatch(
                envelopes: await firstContents(of: vaultId, walletName: walletName, openingBalance: openingBalance)
            )
            vaults = try await core.read { try $0.vaults() }
            needsOnboarding = false
            if let created = vaults.first(where: { $0.id == vaultId }) {
                await select(created)
            }
        }
    }

    /// The first wallet, when the sheet named one, and `defaultCategories`
    /// with their aliases. Minted up front: an alias names its category by
    /// id, and the id is the command's.
    private func firstContents(of vaultId: Uuid, walletName: String, openingBalance: Int64) async -> [CommandEnvelope] {
        var envelopes: [CommandEnvelope] = []
        let wallet = walletName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wallet.isEmpty {
            let command = Command.createWallet(
                name: wallet,
                openingBalance: openingBalance,
                occurredAt: CoreDate.offset(Date())
            )
            envelopes.append(await core.envelope(vaultId: vaultId, command))
        }
        for category in defaultCategories {
            let created = await core.envelope(vaultId: vaultId, .createCategory(name: category.name))
            envelopes.append(created)
            for alias in category.aliases {
                envelopes.append(await core.envelope(vaultId: vaultId, .addAlias(categoryId: created.id, alias: alias)))
            }
        }
        return envelopes
    }

    // MARK: - Vault management

    /// Renames a vault everywhere its name shows: the picker, the title, the
    /// palette. The name is a label, so two vaults may share it, and the
    /// currency never changes.
    func renameVault(_ vaultId: Uuid, name: String) async {
        await written(in: vaultId, showing: adoptVaultList) { try await core.execute(vaultId: vaultId, .renameVault(name: name)) }
    }

    /// Deletes a vault with everything in it, for every member and on every
    /// device once the command has synced. Only the
    /// owner may; the core refuses anyone else. The window moves to another
    /// vault, or back to onboarding when it was the last one.
    func deleteVault(_ vaultId: Uuid) async {
        // A row waiting on the undo toast dies with its vault: voiding it
        // now would only be refused.
        if pendingUndo?.vaultId == vaultId { undo() }
        // Nor is the Mastro's cell being typed into to be saved there, and
        // what it already sent lands before the vault goes rather than
        // after, where it could only be refused.
        if vaultId == currentVault?.id {
            ledgerEditor.reset()
            await ledgerEditor.settle()
        }
        await written(in: vaultId, showing: adoptVaultList) { try await core.execute(vaultId: vaultId, .deleteVault) }
    }

    /// `true` when the core took it. A refusal (a name already taken) is up
    /// as the alert and the caller keeps what was typed.
    @discardableResult
    func createWallet(name: String, openingBalance: Int64) async -> Bool {
        await command(.createWallet(name: name, openingBalance: openingBalance, occurredAt: CoreDate.offset(Date()))) != nil
    }

    /// `true` when the core took it. A refusal (a name already taken, an
    /// allocation larger than Unallocated) is up as the alert and the caller
    /// keeps what was typed.
    @discardableResult
    func createEnvelope(name: String, mode: FlowMode, allowNegative: Bool, openingAllocation: Int64) async -> Bool {
        await command(
            .createFlow(
                name: name,
                mode: mode,
                allowNegative: allowNegative,
                openingAllocation: openingAllocation,
                occurredAt: CoreDate.offset(Date())
            )
        ) != nil
    }

    // MARK: - Wallet and envelope management
    //
    // Each says whether the core took it, as the creations do; a refusal is
    // up as the alert.

    @discardableResult
    func renameWallet(_ walletId: Uuid, name: String) async -> Bool {
        await command(.renameWallet(walletId: walletId, name: name)) != nil
    }

    /// Requires a zero balance in the core; the error surfaces as-is, with no
    /// check of the app's own before it.
    @discardableResult
    func archiveWallet(_ walletId: Uuid) async -> Bool {
        await command(.archiveWallet(walletId: walletId)) != nil
    }

    @discardableResult
    func restoreWallet(_ walletId: Uuid) async -> Bool {
        await command(.restoreWallet(walletId: walletId)) != nil
    }

    /// Only the given fields change; Unallocated cannot be updated
    /// (`.updateFlow`).
    @discardableResult
    func updateEnvelope(
        _ flowId: Uuid,
        name: String? = nil,
        mode: FlowMode? = nil,
        allowNegative: Bool? = nil
    ) async -> Bool {
        await command(.updateFlow(flowId: flowId, name: name, mode: mode, allowNegative: allowNegative)) != nil
    }

    /// Requires a zero balance in the core; the error surfaces as-is.
    @discardableResult
    func archiveEnvelope(_ flowId: Uuid) async -> Bool {
        await command(.archiveFlow(flowId: flowId)) != nil
    }

    @discardableResult
    func restoreEnvelope(_ flowId: Uuid) async -> Bool {
        await command(.restoreFlow(flowId: flowId)) != nil
    }

    /// One command against the vault on screen, then the reload that shows
    /// what it did. `nil` when nothing was written.
    @discardableResult
    private func command(_ command: Command) async -> Receipt? {
        guard let vault = currentVault, !refusedAsReadOnly() else { return nil }
        return await written(in: vault.id) { try await core.execute(vaultId: vault.id, command) }
    }

    /// `work` written to `vaultId`, then shown: by the reload when that vault
    /// is on screen, or by `show`. Every write goes through here, so every
    /// one that goes through moves "saved at". `nil` when the core refused
    /// it, with the alert up.
    @discardableResult
    private func written<T>(
        in vaultId: Uuid,
        showing show: (() async throws -> Void)? = nil,
        _ work: () async throws -> T
    ) async -> T? {
        var result: T?
        await guarded {
            result = try await work()
            savedAt = Date()
            if let show {
                try await show()
            } else if vaultId == currentVault?.id {
                await reload()
            }
        }
        return result
    }

    /// `command` run under an id minted for it, which comes back as the id of
    /// what it created: undo voids that row, redo adds it back as a new one.
    private func executeMinted(_ command: Command, in vaultId: Uuid) async throws -> Uuid {
        let minted = await core.envelope(vaultId: vaultId, command)
        return try await core.execute(envelope: minted).resultId ?? minted.id
    }

    // MARK: - Category management (the SETUP tab)

    /// Loads both the management list (archived included) and the aliases;
    /// called when the SETUP tab appears.
    func loadCategoryManagement() async {
        guard let vault = currentVault else {
            windowCategories = []
            categoryAliases = []
            return
        }
        await guarded {
            let management = try await core.categoryManagement(vaultId: vault.id)
            windowCategories = management.categories
            categoryAliases = management.aliases
        }
    }

    /// What the CATEGORY cells complete from besides `categories`: the aliases,
    /// and the categories used in the last 90 days.
    /// Loaded when a cell takes the caret, and only again after a reload:
    /// most reloads are never followed by typing a category.
    ///
    /// Silent on failure, like `similarCategories`: the list is a hint, and a
    /// cell without it still takes any name.
    func loadCategoryCompletion() async {
        guard completionIsStale, let vault = currentVault else { return }
        completionIsStale = false
        let since = Calendar.current.date(byAdding: .day, value: -90, to: Date()) ?? Date()
        let from = CoreDate.utcString(since)
        guard let usage = await quietly("recentUsage", {
                  try await core.read { try $0.recentUsage(vaultId: vault.id, since: from, limit: 50) }
              }),
              let aliases = await quietly("aliases", {
                  try await core.read { try $0.aliases(vaultId: vault.id) }
              }),
              currentVault?.id == vault.id
        else {
            completionIsStale = true
            return
        }
        recentCategoryIds = usage.categories
        categoryAliases = aliases
    }

    /// The category the vault's history files `note` under, learned by the
    /// core from past notes over the last year (`suggest_categories`); `nil`
    /// when it has nothing to say. Only ever offered, never applied unseen.
    func suggestedCategory(forNote note: String) async -> String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let vault = currentVault, !trimmed.isEmpty else { return nil }
        let since = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        let suggestions = await quietly("suggestCategories") {
            try await core.suggestCategories(
                vaultId: vault.id,
                notes: [trimmed],
                since: CoreDate.utcString(since)
            )
        }
        return suggestions?.first.flatMap { $0?.name }
    }

    /// Active categories near `name`, nearest first; empty on a blank name
    /// or any core error. Used as a live, non-blocking hint while typing
    /// (suggest, don't block).
    func similarCategories(name: String) async -> [CategoryView] {
        guard let vault = currentVault, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let similar = await quietly("similarCategories") {
            try await core.read { try $0.similarCategories(vaultId: vault.id, name: name) }
        }
        return similar ?? []
    }

    /// What `mergeCategory` would refuse, without changing anything.
    func previewCategoryMerge(sourceId: Uuid, targetId: Uuid) async -> MergePreview? {
        guard let vault = currentVault else { return nil }
        return await quietly("previewMerge") {
            try await core.read { try $0.previewMerge(vaultId: vault.id, sourceId: sourceId, targetId: targetId) }
        }
    }

    @discardableResult
    func createCategory(name: String) async -> Bool {
        await categoryCommand(.createCategory(name: name))
    }

    /// System categories cannot be renamed; the core refuses it.
    @discardableResult
    func renameCategory(_ categoryId: Uuid, name: String) async -> Bool {
        await categoryCommand(.renameCategory(categoryId: categoryId, name: name))
    }

    @discardableResult
    func archiveCategory(_ categoryId: Uuid) async -> Bool {
        await categoryCommand(.archiveCategory(categoryId: categoryId))
    }

    @discardableResult
    func restoreCategory(_ categoryId: Uuid) async -> Bool {
        await categoryCommand(.restoreCategory(categoryId: categoryId))
    }

    @discardableResult
    func addAlias(categoryId: Uuid, alias: String) async -> Bool {
        await categoryCommand(.addAlias(categoryId: categoryId, alias: alias))
    }

    @discardableResult
    func removeAlias(categoryId: Uuid, alias: String) async -> Bool {
        await categoryCommand(.removeAlias(categoryId: categoryId, alias: alias))
    }

    /// Refused when `previewCategoryMerge` reports conflicts; repoints every
    /// transaction of `sourceId` to `targetId` and deletes the source.
    @discardableResult
    func mergeCategory(sourceId: Uuid, targetId: Uuid) async -> Bool {
        await categoryCommand(.mergeCategory(sourceId: sourceId, targetId: targetId))
    }

    /// A category command, then the refresh of the picker list and the
    /// management table together; says whether the core took it. A full
    /// `reload()` because a rename propagates its denormalized name onto
    /// transactions and a merge repoints them: the loaded transactions page
    /// can be stale, not just the category lists.
    private func categoryCommand(_ command: Command) async -> Bool {
        guard let vault = currentVault, await self.command(command) != nil else { return false }
        // A failed refetch leaves the lists as they were until the tab
        // loads them again: the write itself went through.
        let refetched = await quietly("categoryManagement") {
            try await core.categoryManagement(vaultId: vault.id)
        }
        if let management = refetched {
            windowCategories = management.categories
            categoryAliases = management.aliases
        }
        return true
    }

    // MARK: - Recurring

    /// Returns the new template's id, from the core's receipt, or `nil` when
    /// it was refused: the inspector selects what it created by that id, not
    /// by what the list gained, which a sync landing at the same time could
    /// also have added to.
    @discardableResult
    func createRecurring(
        kind: TransactionKind,
        amount: Int64,
        walletId: Uuid?,
        flowId: Uuid?,
        category: String?,
        note: String?,
        schedule: Schedule,
        owner: String? = nil,
        toWalletId: Uuid? = nil
    ) async -> Uuid? {
        await command(
            .createRecurring(
                transactionKind: kind,
                amount: amount,
                walletId: walletId,
                flowId: flowId,
                category: category,
                note: note,
                schedule: schedule,
                // The author is the core's default owner: said by leaving it
                // out, like a row's person.
                owner: explicitPerson(owner),
                toWalletId: toWalletId
            )
        )?.resultId
    }

    /// An empty patch writes nothing, and nothing was refused.
    @discardableResult
    func updateRecurring(_ recurringId: Uuid, patch: RecurringPatch) async -> Bool {
        guard !patch.isEmpty else { return true }
        return await command(.updateRecurring(recurringId: recurringId, patch: patch)) != nil
    }

    @discardableResult
    func archiveRecurring(_ recurringId: Uuid) async -> Bool {
        await command(.archiveRecurring(recurringId: recurringId)) != nil
    }

    /// Puts an archived template back on the schedule; the periods it missed
    /// while archived come back as due.
    @discardableResult
    func restoreRecurring(_ recurringId: Uuid) async -> Bool {
        await command(.restoreRecurring(recurringId: recurringId)) != nil
    }

    /// Every period waiting for a decision, oldest first: what the due sheet
    /// lists and what Execute All runs, in that order.
    var duePeriods: [DuePeriod] {
        pendingRecurringItems
            .flatMap { item in item.due.map { DuePeriod(template: item.template, date: $0) } }
            .sorted { $0.date < $1.date }
    }

    /// Materializes `periodDate` as a transaction; `occurredAt` is the due
    /// date at the current time of day, in the system offset. The row is for
    /// the template's owner, whoever presses Registra: the mortgage stays
    /// Matteo's when Elisa records it.
    ///
    /// An owner who left the vault is refused here, before the core: the
    /// buttons are off for such a template (`ownerHasLeft`), and a period
    /// recorded anyway would be refused by the server and fall due again.
    func executeRecurring(_ recurringId: Uuid, periodDate: NaiveDate) async {
        let owner = owner(ofTemplate: recurringId)
        if let owner, !isTransferTemplate(recurringId),
           Self.ownerHasLeft(owner, members: currentMembers, author: currentAuthor) {
            presentedError = AppError(
                code: "not_a_member",
                message: Self.ownerLeftExplanation,
                headline: String(localized: "\(owner) is not a member of this vault")
            )
            return
        }
        await command(execution(recurringId, owner: owner, periodDate: periodDate, now: Date()))
    }

    func skipRecurring(_ recurringId: Uuid, periodDate: NaiveDate) async {
        await command(.skipRecurring(recurringId: recurringId, periodDate: periodDate))
    }

    /// Executes every period on the due list as one batch: all of them are
    /// written or, when one is refused (an envelope that would go below zero,
    /// a wallet archived since), none is, and the alert says which. Half a
    /// backlog applied would leave the user working out what is still due.
    ///
    /// The periods of a template whose owner left the vault stay out of the
    /// batch and on the list (`ownerHasLeft`), and the alert counts them:
    /// the server would refuse each, and refusing the lot over them would
    /// hold back periods nothing is wrong with.
    func executeAllDueRecurring() async {
        guard let vault = currentVault, !refusedAsReadOnly() else { return }
        let now = Date()
        let periods = duePeriods
        let held = periods.filter { ownerHasLeft($0.template) }
        let commands = periods.filter { !ownerHasLeft($0.template) }.map {
            execution($0.template.id, owner: $0.template.owner, periodDate: $0.date, now: now)
        }
        var refused = false
        if !commands.isEmpty {
            refused = await written(in: vault.id) { try await core.executeBatch(vaultId: vault.id, commands) } == nil
        }
        // A refused batch has its own alert, and recorded nothing either.
        guard !held.isEmpty, !refused else { return }
        presentedError = AppError(
            code: "not_a_member",
            message: Self.ownerLeftExplanation,
            headline: Self.periodsNotRecorded(held.count)
        )
    }

    /// Whether the template with `id` moves money between two wallets.
    private func isTransferTemplate(_ id: Uuid) -> Bool {
        (pendingRecurringItems.first { $0.template.id == id }?.template
            ?? recurringTemplates.first { $0.id == id })?.kind == .transferWallet
    }

    /// The owner of a template, from the due list or the templates, both of
    /// which `reload()` keeps fresh.
    func owner(ofTemplate id: Uuid) -> String? {
        pendingRecurringItems.first { $0.template.id == id }?.template.owner
            ?? recurringTemplates.first { $0.id == id }?.owner
    }

    /// The command that records one period, for `owner`. The owner goes in
    /// the command rather than being read when it is applied: a later change
    /// of owner must not rewrite on replay what was recorded before it. The
    /// author is left out, as on any row of theirs.
    ///
    /// A loan's template records the schedule's installment for that due
    /// date (`installmentAmount`), carried in the command for the same
    /// reason; any other period, the template's amount (`nil`).
    ///
    /// A transfer names no person: the core refuses one, and its row is the
    /// author's, whoever recorded it.
    private func execution(_ recurringId: Uuid, owner: String?, periodDate: NaiveDate, now: Date) -> Command {
        .executeRecurring(
            recurringId: recurringId,
            periodDate: periodDate,
            occurredAt: Self.stamp(day: CoreDate.localDay(periodDate) ?? now, likeTimeOf: now),
            person: isTransferTemplate(recurringId) ? nil : explicitPerson(owner),
            amount: installmentAmount(recurringId: recurringId, periodDate: periodDate)
        )
    }

    /// The calendar day of `day` with the clock time of `reference`: moving a
    /// row to another day must not silently move it to midnight, and a
    /// recorded period lands on its day at the time it was recorded.
    static func stamp(day: Date, likeTimeOf reference: Date, calendar: Calendar = .current) -> OffsetDateTime {
        let time = calendar.dateComponents([.hour, .minute, .second], from: reference)
        let combined = calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: day
        )
        return CoreDate.offset(combined ?? day)
    }

    // MARK: - Ledger writes
    //
    // The grid writes the same commands the quick-add line does; the only
    // difference is where the fields come from.

    /// The wallet a new row lands on. The core reads `nil` as "the only
    /// active wallet", which is exactly right for a one-wallet vault and an
    /// error for any other, so a vault with several falls back to the last
    /// one written to, then to the first.
    var defaultWalletId: Uuid? {
        if let lastWalletId, wallets.contains(where: { $0.id == lastWalletId }) { return lastWalletId }
        return wallets.count == 1 ? nil : wallets.first?.id
    }

    /// The name of the wallet a new row would land on, for the WALLET cell of
    /// the empty line. `defaultWalletId` is `nil` in a one-wallet vault (the
    /// core resolves it), which still has a name to show.
    var defaultWalletName: String? {
        if let lastWalletId, let wallet = wallets.first(where: { $0.id == lastWalletId }) { return wallet.name }
        return wallets.first?.name
    }

    /// The envelope a new row lands on: the last one written to, else the
    /// first that is not Unallocated, else Unallocated.
    var defaultFlowId: Uuid? {
        if let lastFlowId, flows.contains(where: { $0.id == lastFlowId }) { return lastFlowId }
        return flows.first { !$0.isUnallocated }?.id ?? flows.first?.id
    }

    /// The last row of the loaded month that ⌘D can copy into the new line.
    /// Transfers are passed over: the empty line has one wallet and one
    /// envelope, and a transfer's two ends fit neither.
    var lastRow: TransactionRow? { rows.last { !$0.isTransfer } }

    /// Appends the row typed in the grid's empty last line. `day` carries the
    /// calendar day the DATA cell shows; the time of day comes from the clock,
    /// so rows entered on the same day keep their typing order.
    ///
    /// A `nil` envelope means "the sticky default", not Unallocated: an empty
    /// ENVELOPE cell has to behave like the last row, not like a system envelope
    /// the user never picked. A `nil` kind is the direction on screen's; a
    /// duplicate passes its source's, so a refund copied stays a refund.
    ///
    /// `person` is who the row is for, already one of `assignablePeople`.
    /// The author is sent as no person at all: the core reads that as the
    /// author, and the command reads exactly as one from before rows could
    /// be for someone else.
    ///
    /// A row of a kind the list it was typed in (`typedIn`, the one on
    /// screen when `nil`) does not hold, an income signed `+` in USCITE,
    /// puts up the toast that says where it went, as a kind change does: the
    /// line blanks, and without it the row would seem lost. A line
    /// registered on its way out of its own list went where it was typed.
    func addRow(
        day: Date,
        flowId: Uuid?,
        category: String?,
        note: String,
        amount: Int64,
        walletId: Uuid? = nil,
        kind: TransactionKind? = nil,
        person: String? = nil,
        typedIn list: LedgerDirection? = nil
    ) async {
        guard let vault = currentVault, amount > 0, !refusedAsReadOnly() else { return }
        let rowKind = kind ?? direction.newRowKind
        let typedIn = list ?? direction
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = flowId ?? defaultFlowId
        let entry = Entry(
            amount: amount,
            walletId: walletId ?? defaultWalletId,
            flowId: envelope,
            category: category?.trimmingCharacters(in: .whitespacesAndNewlines),
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            occurredAt: Self.stamp(day: day, likeTimeOf: Date()),
            person: explicitPerson(person)
        )
        let command: Command
        switch rowKind {
        case .expense: command = .expense(entry)
        case .income: command = .income(entry)
        case .refund: command = .refund(entry)
        // Two ends, not a wallet and an envelope: the grid never writes one.
        case .transferWallet, .transferFlow: return
        }
        let created = await written(in: vault.id) {
            // Minted first, so undo knows which row to void.
            let created = try await executeMinted(command, in: vault.id)
            recordAddedRow(command, id: created, vaultId: vault.id)
            lastWalletId = entry.walletId ?? lastWalletId
            lastFlowId = envelope ?? lastFlowId
            return created
        }
        if let created, !typedIn.kinds.contains(rowKind) {
            noticeMove(to: rowKind, first: created, occurredAt: entry.occurredAt, count: 1, in: vault.id)
        }
    }

    /// What a command says for `person`: nothing for the author, or a blank,
    /// the name otherwise. Shared by the rows the grid adds, the quick-add
    /// line's `!name` and the periods a template records for its owner.
    ///
    /// The author in any case is the author: logged out, the local name
    /// "Matteo" and the username "matteo" of the synced rows are one person,
    /// and the line resolves `!Matteo` to the username (`folded`).
    func explicitPerson(_ person: String?) -> String? {
        guard let trimmed = person?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.lowercased() != currentAuthor.lowercased()
        else { return nil }
        return trimmed
    }

    /// `command` with its entry's person as `explicitPerson` says it. The
    /// core hands back the name `!name` matched, the author's included; the
    /// grid sends the author as no person, and so does the line.
    private func withExplicitPerson(_ command: Command) -> Command {
        switch command {
        case .income(var entry):
            entry.person = explicitPerson(entry.person)
            return .income(entry)
        case .expense(var entry):
            entry.person = explicitPerson(entry.person)
            return .expense(entry)
        case .refund(var entry):
            entry.person = explicitPerson(entry.person)
            return .refund(entry)
        default:
            return command
        }
    }

    /// Resolves what was typed in the WALLET cell to a wallet, with the same
    /// precedence the core's quick-add resolver uses: exact, then unique
    /// prefix, then unique substring (`core/src/quick_add.rs`). Returns `nil`
    /// for blank text, meaning "leave the default".
    ///
    /// Synchronous on purpose: the names come from the loaded snapshot, not
    /// from the core, so a cell can be validated while it is being typed.
    func resolveWallet(named text: String) throws -> Uuid? {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        if let exact = wallets.first(where: { $0.name.lowercased() == needle }) { return exact.id }
        let match = try Self.uniqueMatch(needle, in: wallets, by: { $0.name.lowercased() }) {
            DomainError.InvalidCommand(message: String(localized: "More than one wallet matches \u{201C}\(text)\u{201D}"))
        }
        guard let match else {
            throw DomainError.NotFound(message: String(localized: "No wallet named \u{201C}\(text)\u{201D}"))
        }
        return match.id
    }

    /// The one candidate whose `name` starts with `needle`, else the one
    /// that contains it; `nil` when none does, `ambiguous()` thrown when
    /// several tie. The quick-add resolver's precedence past an exact match.
    static func uniqueMatch<Candidate>(
        _ needle: String,
        in candidates: [Candidate],
        by name: (Candidate) -> String,
        ambiguous: () -> Error
    ) throws -> Candidate? {
        for matches in [
            candidates.filter { name($0).hasPrefix(needle) },
            candidates.filter { name($0).contains(needle) },
        ] {
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { throw ambiguous() }
        }
        return nil
    }

    // MARK: - Quick add

    /// Pure parse, for the live preview line. No database access.
    func preview(quickAdd input: String) -> Result<QuickAdd, QuickAddError> {
        do {
            return .success(try parseQuickAdd(input: input, currency: currency))
        } catch let error as QuickAddError {
            return .failure(error)
        } catch {
            return .failure(.Domain(code: "unexpected", message: error.localizedDescription))
        }
    }

    /// Parses, resolves names against the vault, executes, reloads; says
    /// whether the row was written. A refused line stays, with the alert up.
    @discardableResult
    func submit(quickAdd input: String) async -> Bool {
        guard let vault = currentVault else { return false }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // The line stays as typed, and nothing is resolved against the core:
        // a viewer is told, not left wondering why the row never came.
        guard !trimmed.isEmpty, !refusedAsReadOnly() else { return false }
        var saved = false
        await guarded {
            let parsed = try parseQuickAdd(input: trimmed, currency: currency)
            let resolved: ResolvedQuickAdd
            do {
                // A `!name` picks among the people a row may be for, each
                // once whatever the case of its spellings.
                resolved = try await core.resolveQuickAdd(
                    vaultId: vault.id,
                    parsed: parsed,
                    now: Date(),
                    defaults: QuickAddDefaults(walletId: lastWalletId, flowId: lastFlowId),
                    people: Self.folded(assignablePeople)
                )
            } catch let error as QuickAddError {
                // The line knows which marker a name came from.
                presentedError = AppError(error, line: trimmed)
                return
            }
            // A row like one typed in the grid, and undone the same way.
            let command = withExplicitPerson(resolved.command)
            saved = await written(in: vault.id) {
                let created = try await executeMinted(command, in: vault.id)
                recordAddedRow(command, id: created, vaultId: vault.id)
                // The core reports what the names resolved to, so the sticky
                // defaults never depend on the shape of the command.
                lastWalletId = resolved.walletId ?? lastWalletId
                lastFlowId = resolved.flowId ?? lastFlowId
                quickAddText = ""
                return created
            } != nil
        }
        return saved
    }

    /// Called from the error alert's candidate buttons after an
    /// `ambiguous_name` quick-add error: rewrites the marker that carried
    /// the ambiguous fragment with the chosen name and resubmits.
    ///
    /// Takes the error the alert showed rather than reading `presentedError`:
    /// the alert sets that to `nil` as it closes, before the button's task
    /// gets to run.
    func resolveAmbiguous(_ error: AppError, choosing candidate: String) async {
        guard let fragment = error.ambiguousFragment else { return }
        if presentedError == error { presentedError = nil }
        let rewritten = Self.rewrite(quickAddText, fragment: fragment, with: candidate)
        quickAddText = rewritten
        await submit(quickAdd: rewritten)
    }

    /// Swaps `chosen` in for `fragment` behind the marker that carried it,
    /// preserving the marker.
    nonisolated static func rewrite(_ text: String, fragment: String, with chosen: String) -> String {
        guard let found = marker(carrying: fragment, in: text) else { return text }
        return text.replacingCharacters(in: found.range, with: found.marker + chosen)
    }

    /// Which marker (`#`, `@`, `>`, `!`) carried `fragment` in `text`, and
    /// where: the grammar allows at most one of each,
    /// so one match per marker is all
    /// there is. A whole token wins over the start of a longer one: in
    /// `#elisir !eli` the person is `!eli`, not the `#eli` of the category.
    nonisolated static func marker(carrying fragment: String, in text: String) -> (marker: String, range: Range<String.Index>)? {
        let markers = ["#", "@", ">", "!"]
        var partial: (marker: String, range: Range<String.Index>)?
        for marker in markers {
            var start = text.startIndex
            while let range = text.range(of: marker + fragment, options: .caseInsensitive, range: start..<text.endIndex) {
                let opens = range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isWhitespace
                let closes = range.upperBound == text.endIndex || text[range.upperBound].isWhitespace
                if opens, closes { return (marker, range) }
                if opens, partial == nil { partial = (marker, range) }
                start = range.upperBound
            }
        }
        return partial
    }

    // MARK: - Void with deferred undo

    /// Hides the row and starts the undo window. The command is only sent
    /// when the window elapses or another destructive action starts.
    func void(transactionId: Uuid) async {
        await void(transactionIds: [transactionId])
    }

    /// Hides the rows and starts one undo window for all of them; the voids
    /// go out together, as one batch, when it elapses.
    func void(transactionIds ids: [Uuid]) async {
        guard let vault = currentVault, !isReadOnly, !ids.isEmpty else { return }
        await flushPendingUndo()
        pendingUndo = PendingUndo(ids: ids, vaultId: vault.id, span: span(of: ids), startedAt: Date(), duration: undoWindow)
        // The rows are hidden now, the cursor with them if it was on one.
        ledgerEditor.rowsChanged()
        // ⌘Z while the toast is up is the toast's own Undo; afterwards it
        // writes the rows again (`recordDeletion`).
        history.recordPendingVoid(name: String(localized: "Delete Transactions")) { [weak self] in self?.undo() }
        let window = undoWindow
        let sleep = sleeper
        undoTask = Task { [weak self] in
            try? await sleep(window)
            guard !Task.isCancelled else { return }
            await self?.flushPendingUndo()
        }
    }

    /// When the rows with `ids` happened, first to last; `nil` unless all of
    /// them are loaded.
    private func span(of ids: [Uuid]) -> DateInterval? {
        let wanted = Set(ids)
        let dates = transactions.filter { wanted.contains($0.id) }.compactMap { CoreDate.date($0.occurredAt) }
        guard dates.count == wanted.count, let first = dates.min(), let last = dates.max() else { return nil }
        return DateInterval(start: first, end: last)
    }

    /// Cancels the pending void; nothing was ever executed. Edit ▸ Undo has
    /// nothing left to cancel either, however the toast was dismissed.
    func undo() {
        undoTask?.cancel()
        undoTask = nil
        pendingUndo = nil
        history.forgetPendingVoid()
    }

    /// Applies a pending void now, in the vault it was made in: the one on
    /// screen may have changed since. Also what quitting awaits
    /// (`AppDelegate`), so the toast never outlives the app with its rows
    /// still live.
    ///
    /// A vault that no longer exists takes its rows with it, so the void is
    /// dropped without a word rather than refused with a "Not found".
    ///
    /// There is no un-void, so ⌘Z loses every earlier step about the rows,
    /// which could only be refused now; the delete stays on the stack, and
    /// undoing it writes the rows again as new ones (`recordDeletion`).
    func flushPendingUndo() async {
        guard let pending = pendingUndo else { return }
        pendingUndo = nil
        undoTask?.cancel()
        undoTask = nil
        let waiting = history.takePendingVoid()
        var deleted = false
        await guarded {
            guard try await core.read({ try $0.vaults() }).contains(where: { $0.id == pending.vaultId }) else { return }
            // Another vault's void changes nothing on screen: after a switch
            // `select` reloads the vault it moved to by itself.
            await written(in: pending.vaultId) {
                try await core.executeBatch(
                    vaultId: pending.vaultId,
                    pending.ids.map { .voidTransaction(transactionId: $0) }
                )
                deleted = true
                history.forget(rows: Set(pending.ids))
                forgetMoveUndo(rows: Set(pending.ids))
                await recordDeletion(pending, waiting: waiting)
            }
        }
        if !deleted { history.drop(waiting) }
    }

    // MARK: - Editing

    /// Sends only the fields that changed, and makes the edit undoable.
    func update(transactionId: Uuid, patch: TransactionPatch) async {
        // Read before the write: undo puts back what is stored now.
        await update(transactionId: transactionId, patch: patch, inverse: storedInverse(of: patch, for: transactionId))
    }

    /// `update` with the undo step's inverse read by the caller when the
    /// edit was made (`storedInverse`): the ledger's cells queue their
    /// writes (`LedgerEditor`), and a cell saved on the way to another month
    /// gets its turn after that month's rows have replaced its own.
    func update(transactionId: Uuid, patch: TransactionPatch, inverse: TransactionPatch?) async {
        guard let vault = currentVault, !patch.isEmpty, !refusedAsReadOnly() else { return }
        await written(in: vault.id) {
            try await core.execute(vaultId: vault.id, .updateTransaction(transactionId: transactionId, patch: patch))
            if let inverse {
                recordPatches(
                    [RowPatch(id: transactionId, patch: patch)],
                    inverse: [RowPatch(id: transactionId, patch: inverse)],
                    vaultId: vault.id,
                    name: String(localized: "Edit Row")
                )
            }
        }
    }

    // MARK: - Writes without a step
    //
    // What the bulk actions write, and what undo and redo replay: the callers
    // record their own step, or are one.

    /// Applies `commands` to `vaultId` as one batch, all of them or none, then
    /// reloads. Says whether it went through; a refusal is already on the
    /// alert.
    @discardableResult
    func apply(_ commands: [Command], in vaultId: Uuid) async -> Bool {
        guard !commands.isEmpty, !refusedAsReadOnly() else { return false }
        return await written(in: vaultId) { try await core.executeBatch(vaultId: vaultId, commands) } != nil
    }

    /// Applies `command` under an id minted for it and returns the id of what
    /// it created: redo adds a row back as a new one, and has to know which.
    func applyMinted(_ command: Command, in vaultId: Uuid) async -> Uuid? {
        guard !refusedAsReadOnly() else { return nil }
        return await written(in: vaultId) { try await executeMinted(command, in: vaultId) }
    }

    /// Envelopes minted with `core.envelope(vaultId:_:)`, as one batch, all of
    /// them or none, then reloads: for a batch whose later commands name what
    /// an earlier one creates, or whose caller needs the new ids up front.
    /// Says whether it went through; a refusal is already on the alert.
    @discardableResult
    func apply(envelopes: [CommandEnvelope], in vaultId: Uuid) async -> Bool {
        guard !envelopes.isEmpty, !refusedAsReadOnly() else { return false }
        return await written(in: vaultId) { try await core.executeBatch(envelopes: envelopes) } != nil
    }

    // MARK: - Errors

    /// Says no to a write on a read-only vault before anything reaches the
    /// core, through the same alert a refused command gets. The views already
    /// hide what would write; this catches what they cannot, like a quick-add
    /// line typed and sent.
    func refusedAsReadOnly() -> Bool {
        guard isReadOnly else { return false }
        presentedError = AppError(
            code: "forbidden",
            message: String(localized: "This vault is shared with you to read, not to change.")
        )
        return true
    }

    /// Runs a piece of work, turning any core error into `presentedError`.
    private func guarded(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            report(error)
        }
    }

    /// Runs a read whose failure shows no alert: `nil` stands for it on
    /// screen, and the error goes to the log under `read` (`CoreLog`).
    func quietly<T: Sendable>(_ read: String, _ work: () async throws -> T) async -> T? {
        do {
            return try await work()
        } catch {
            CoreLog.failed(read, error)
            return nil
        }
    }

    /// Puts `error` on the alert: what the core refused, and what a cell or
    /// a sheet found wrong itself, so a bad cell reads like a refused command.
    func report(_ error: Error) {
        switch error {
        case let error as AppError: presentedError = error
        case let error as DomainError: presentedError = AppError(error)
        case let error as QuickAddError: presentedError = AppError(error)
        default: presentedError = AppError(code: "unexpected", message: error.localizedDescription)
        }
    }
}
