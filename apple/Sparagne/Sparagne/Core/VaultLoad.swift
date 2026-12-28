import Foundation
import SparagneCore

/// What `CoreActor.load` needs to know about the window on screen, in one value.
nonisolated struct VaultLoadRequest: Equatable, Sendable {
    let vaultId: Uuid
    /// The month on screen.
    let month: MonthKey
    let filter: TransactionFilter
    let limit: UInt32
    /// `[from, to)` of the month on screen.
    let monthFrom: UtcDateTime
    let monthTo: UtcDateTime
    /// The start of the month before, for the "+4,2% vs luglio" line.
    let previousStart: UtcDateTime
    /// Thirteen boundaries: the twelve months ending with this one.
    let trailingBounds: [UtcDateTime]
    /// Fourteen boundaries: the epoch plus the thirteen month starts, so
    /// bucket 0 is everything before January.
    let yearBounds: [UtcDateTime]
    /// The thirteen month starts of the year before, so bucket 0 is its
    /// January: the last twelve months of any month reach into it.
    let previousYearBounds: [UtcDateTime]
    /// `[January 1st, the end of the month on screen)` of the year on screen:
    /// the range of the RIEPILOGO's categories, top expenses and envelopes.
    let yearFrom: UtcDateTime
    let yearTo: UtcDateTime
    /// The PERSONA filter; `nil` is everybody.
    let person: String?
    /// Today in the system timezone, for the recurring periods that are due.
    let today: NaiveDate
    /// The month today falls in.
    let currentMonth: MonthKey

    init(vaultId: Uuid, month: MonthKey, filter: TransactionFilter, limit: UInt32, person: String?, now: Date = Date()) {
        self.vaultId = vaultId
        self.month = month
        self.filter = filter
        self.limit = limit
        self.person = person
        (monthFrom, monthTo) = month.bounds()
        previousStart = CoreDate.utcString(month.adding(months: -1).start())
        trailingBounds = month.trailingYear().bounds
        let year = MonthKey.yearBounds(month.year)
        yearBounds = [CoreDate.utcString(Date(timeIntervalSince1970: 0))] + year
        previousYearBounds = MonthKey.yearBounds(month.year - 1)
        yearFrom = year[0]
        yearTo = monthTo
        today = CoreDate.day(now)
        currentMonth = MonthKey(now)
    }
}

/// Everything `AppStore` loads for the vault on screen, a part for each `VaultSection`.
///
/// The month and the month before come from a single `bucket_totals` call
/// with three boundaries, which is the only totals query that takes a
/// person, so the whole window honours the PERSONA filter. The envelope x
/// person matrices stay unfiltered on purpose: they *are* the per-person
/// breakdown, and filtering them would blank every column but one.
///
/// The RIEPILOGO's year reads `[yearFrom, yearTo)`, January up to the end
/// of the month on screen, for the categories, the top expenses and the
/// envelopes; the bucketed queries take the same `yearBounds` as the year
/// breakdown, so bucket 0 is everything before January in all of them.
///
/// A query added to a part has to read nothing its section's `reads` leaves
/// out, or the part is kept when it is stale.
nonisolated struct VaultLoad: Equatable, Sendable {
    let request: VaultLoadRequest
    /// `VaultChanges.revision` when it was read.
    let revision: Int
    let snapshot: VaultSnapshot
    let categories: CategoryManagement
    /// `var`: the grid's next pages are added to it as they arrive.
    var rows: Rows
    let figures: Figures
    let recurring: Recurring
    let allocation: Allocation
    let wealth: Wealth

    struct Rows: Equatable, Sendable {
        var page: Page
        /// The year's heaviest expenses, largest first, for the PERSONA filter.
        let yearTopExpenses: [TopExpense]
        /// The latest live entries of any month and person, transfers left out:
        /// whether the vault has more than its wallets' opening balances
        /// (`AppStore.hasActivity`).
        let latest: Page
    }

    struct Figures: Equatable, Sendable {
        /// The persons of the live rows (`people()`), the PERSONA filter's segments.
        let people: [String]
        let flowPerson: [FlowPersonTotals]
        /// The moves between envelopes of the month on screen, by envelope and
        /// person: with `flowPerson`, what the RIEPILOGO's flow cards say came in
        /// and went out.
        let flowTransfers: [FlowTransferTotals]
        let categoryTotals: [CategoryTotals]
        /// `[the month before, the month]`, from the three-bound bucket query.
        let monthPair: [PeriodTotals]
        let trailing: [PeriodTotals]
        let year: [BucketPersonTotals]
        /// `year_breakdown` over `previousYearBounds`: the year before by month
        /// and person, for the rate and the average of the last twelve months.
        let previousYear: [BucketPersonTotals]
        /// The year so far (`[yearFrom, yearTo)`) by category, heaviest first,
        /// for the PERSONA filter: the RIEPILOGO's categories and its count of
        /// rows without one.
        let yearCategories: [CategoryTotals]
        /// The envelope x person matrix of the year so far, unfiltered.
        let yearFlowPerson: [FlowPersonTotals]
        /// The moves between envelopes of the year so far, by envelope and person.
        let yearFlowTransfers: [FlowTransferTotals]
        /// Bucket x category net expense on `yearBounds`, for the PERSONA filter.
        let categoryBuckets: [BucketCategoryTotals]
        /// Bucket x envelope signed movement on `yearBounds`: summed up, each
        /// envelope's balance at the end of every month.
        let flowBalances: [BucketTargetTotals]
        /// Envelope x category net expense of the month on screen, for the
        /// PERSONA filter: the cash-flow Sankey's ribbons from the flows to the
        /// categories.
        let monthFlowCategories: [FlowCategoryTotals]
        /// The same over the year so far (`[yearFrom, yearTo)`).
        let yearFlowCategories: [FlowCategoryTotals]
    }

    struct Recurring: Equatable, Sendable {
        let pending: [PendingRecurring]
        /// Every template, archived included: the fixed costs card reads the
        /// enabled ones, the Ricorrenze tab the lot.
        let templates: [RecurringView]
    }

    struct Allocation: Equatable, Sendable {
        /// The vault's allocation plan, `nil` until one is made.
        let plan: AllocationPlanView?
        /// The plan's period waiting for a decision today, if any.
        let pending: PendingAllocation?
        /// The incomes the next allocation would share out.
        let base: AllocationBase
    }

    struct Wealth: Equatable, Sendable {
        /// Every loan, archived included, by name: the Patrimonio tab.
        let loans: [LoanView]
        /// Every active loan as of `today`: residual, progress, next installment.
        let overview: [LoanOverview]
        /// Each payer template's part of each due date: what its period is
        /// recorded with.
        let installments: [LinkedInstallment]
        /// Every home, archived included, by name.
        let assets: [AssetView]
        /// Every investment, archived included, by name.
        let holdings: [HoldingView]
        /// The savings plans of the ones not archived, with the installments
        /// that wait as of `today`.
        let holdingInstallments: [HoldingInstallments]
        /// The Patrimonio's figures as of `today`, the household's and each
        /// person's; `nil` when the core could not work them out.
        let summary: WealthSummary?
    }

    /// How many of the year's heaviest expenses the RIEPILOGO lists.
    static let topExpensesLimit: UInt32 = 10

    /// How many entries `Rows.latest` holds: more than a new vault has
    /// wallets, each with one opening balance at most.
    private static let latestLimit: UInt32 = 20
}

/// The two lists the Categories table reads together.
nonisolated struct CategoryManagement: Equatable, Sendable {
    /// Archived included.
    let categories: [CategoryView]
    let aliases: [AliasView]
}

// MARK: - Reading a part

nonisolated extension CategoryManagement {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        categories = try core.categories(vaultId: request.vaultId, includeArchived: true)
        aliases = try core.aliases(vaultId: request.vaultId)
    }
}

nonisolated extension VaultLoad.Rows {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        page = try core.listTransactions(
            vaultId: request.vaultId,
            filter: request.filter,
            limit: request.limit,
            cursor: nil
        )
        yearTopExpenses = try core.topExpenses(
            vaultId: request.vaultId,
            from: request.yearFrom,
            to: request.yearTo,
            person: request.person,
            limit: VaultLoad.topExpensesLimit
        )
        latest = try core.listTransactions(
            vaultId: request.vaultId,
            filter: TransactionFilter(),
            limit: VaultLoad.latestLimit,
            cursor: nil
        )
    }
}

nonisolated extension VaultLoad.Figures {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        let vaultId = request.vaultId
        let person = request.person
        let (monthFrom, monthTo) = (request.monthFrom, request.monthTo)
        let (yearFrom, yearTo) = (request.yearFrom, request.yearTo)
        people = try core.people(vaultId: vaultId)
        flowPerson = try core.flowPersonTotals(vaultId: vaultId, from: monthFrom, to: monthTo)
        flowTransfers = try core.flowTransferTotals(vaultId: vaultId, from: monthFrom, to: monthTo)
        categoryTotals = try core.categoryTotals(vaultId: vaultId, from: monthFrom, to: monthTo, person: person)
        monthPair = try core.bucketTotals(
            vaultId: vaultId,
            bounds: [request.previousStart, monthFrom, monthTo],
            person: person
        )
        trailing = try core.bucketTotals(vaultId: vaultId, bounds: request.trailingBounds, person: person)
        year = try core.yearBreakdown(vaultId: vaultId, bounds: request.yearBounds)
        previousYear = try core.yearBreakdown(vaultId: vaultId, bounds: request.previousYearBounds)
        yearCategories = try core.categoryTotals(vaultId: vaultId, from: yearFrom, to: yearTo, person: person)
        yearFlowPerson = try core.flowPersonTotals(vaultId: vaultId, from: yearFrom, to: yearTo)
        yearFlowTransfers = try core.flowTransferTotals(vaultId: vaultId, from: yearFrom, to: yearTo)
        categoryBuckets = try core.categoryBucketTotals(vaultId: vaultId, bounds: request.yearBounds, person: person)
        flowBalances = try core.balanceBreakdown(vaultId: vaultId, bounds: request.yearBounds, target: .flow)
        monthFlowCategories = try core.flowCategoryTotals(vaultId: vaultId, from: monthFrom, to: monthTo, person: person)
        yearFlowCategories = try core.flowCategoryTotals(vaultId: vaultId, from: yearFrom, to: yearTo, person: person)
    }
}

nonisolated extension VaultLoad.Recurring {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        pending = try core.pendingRecurring(vaultId: request.vaultId, today: request.today)
        templates = try core.listRecurring(vaultId: request.vaultId, includeArchived: true)
    }
}

nonisolated extension VaultLoad.Allocation {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        plan = try core.allocationPlan(vaultId: request.vaultId)
        pending = try core.pendingAllocation(vaultId: request.vaultId, today: request.today)
        base = try core.allocationBase(vaultId: request.vaultId)
    }
}

nonisolated extension VaultLoad.Wealth {
    init(_ core: CoreHandle, _ request: VaultLoadRequest) throws {
        loans = try core.loans(vaultId: request.vaultId)
        overview = try core.loanOverview(vaultId: request.vaultId, today: request.today)
        installments = try core.linkedInstallments(vaultId: request.vaultId)
        assets = try core.assets(vaultId: request.vaultId)
        holdings = try core.holdings(vaultId: request.vaultId)
        holdingInstallments = try core.holdingInstallments(vaultId: request.vaultId, today: request.today)
        // The Patrimonio falls back to the loans' own figures
        // without it: a summary the core cannot work out must not
        // blank the whole window.
        summary = CoreLog.attempt("wealthSummary") {
            try core.wealthSummary(vaultId: request.vaultId, today: request.today)
        }
    }
}
