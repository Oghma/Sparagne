import SparagneCore

/// Everything the window shows of a vault, worked out from one `VaultLoad` with nothing of the main actor.
///
/// A value for each group of what is read together: `AppStore` stores each
/// on its own, so a view is redrawn when its group changed and not when
/// another did. `empty` is no vault on screen.
nonisolated struct VaultData: Equatable, Sendable {
    var accounts = Accounts()
    var categories = Categories()
    var ledger = Ledger()
    var figures = Figures()
    var recurring = Recurring()
    var allocation = Allocation()
    var wealth = Wealth()

    static let empty = VaultData()

    struct Accounts: Equatable, Sendable {
        var snapshot: VaultSnapshot?
        /// The snapshot's wallets and envelopes by id, archived ones included:
        /// built once a load, not once a row.
        var names = NameBook(snapshot: nil)
    }

    struct Categories: Equatable, Sendable {
        /// Archived included, for the Categories table.
        var all: [CategoryView] = []
        /// The active ones, for the pickers.
        var active: [CategoryView] = []
        var aliases: [AliasView] = []
    }

    /// The list on screen, page after page.
    struct Ledger: Equatable, Sendable {
        var transactions: [TransactionView] = []
        var nextCursor: String?
        /// `transactions`, their ids resolved to names.
        var rows: [TransactionRow] = []

        mutating func append(_ page: Page, names: NameBook) {
            transactions += page.items
            nextCursor = page.nextCursor
            rows += page.items.map { TransactionRow(view: $0, names: names) }
        }
    }

    /// The Mastro's summary panel and the RIEPILOGO: one month, one year and
    /// one person for all of it.
    struct Figures: Equatable, Sendable {
        /// The persons of the vault's live rows (`people()`).
        var people: [String] = []
        var hasActivity = false
        var month: LedgerSummary?
        var year: YearSummary?
        /// The year's category totals as the core gave them.
        var yearCategoryTotals: [CategoryTotals] = []
        var yearCategories: [CategoryShare] = []
        var categoryHeat: CategoryHeat?
        var envelopeYear: EnvelopeYear?
        var flowCards: [FlowCard] = []
        var sankeyMonth: CashFlowSankey?
        var sankeyYear: CashFlowSankey?
        var fixedCosts: FixedCosts?
        var topExpenses: [TopExpense] = []
    }

    struct Recurring: Equatable, Sendable {
        var pending: [PendingRecurring] = []
        var templates: [RecurringView] = []
    }

    struct Allocation: Equatable, Sendable {
        var plan: AllocationPlanView?
        var pending: PendingAllocation?
        var base = AllocationBase(total: 0, incomes: [])
    }

    struct Wealth: Equatable, Sendable {
        var loans: [LoanView] = []
        var overview: [LoanOverview] = []
        var installments: [LinkedInstallment] = []
        /// `installments` by template and month (`LinkedInstallment.key`).
        var installmentsByPeriod: [String: Int64] = [:]
        var assets: [AssetView] = []
        var holdings: [HoldingView] = []
        var holdingInstallments: [HoldingInstallments] = []
        var summary: WealthSummary?
    }
}

/// The lists a tab or a cell loads for itself: no reload brings them, and another vault empties them.
nonisolated struct TabLists: Equatable, Sendable {
    var upcomingRecurring: [DuePeriod] = []
    var allocationRuns: [AllocationRunView] = []
    var categoryUsage: [Uuid: Int] = [:]
    var recentCategoryIds: [Uuid] = []

    static let empty = TabLists()
}

// MARK: - From a load

nonisolated extension VaultData {
    /// `init(_:)` off the main actor: a thousand rows, their dates parsed,
    /// and the year's tables would otherwise be a stutter at every write.
    @concurrent static func build(_ load: VaultLoad) async -> VaultData {
        VaultData(load)
    }

    init(_ load: VaultLoad) {
        accounts = Accounts(snapshot: load.snapshot, names: NameBook(snapshot: load.snapshot))
        categories = Categories(
            all: load.categories.categories,
            active: load.categories.categories.filter { !$0.archived },
            aliases: load.categories.aliases
        )
        ledger.append(load.rows.page, names: accounts.names)
        wealth = Wealth(load.wealth)
        recurring = Recurring(
            // A period of a zero part has nothing to record.
            pending: LinkedInstallment.recordable(load.recurring.pending, installments: wealth.installmentsByPeriod),
            templates: load.recurring.templates
        )
        allocation = Allocation(
            plan: load.allocation.plan,
            pending: load.allocation.pending,
            base: load.allocation.base
        )
        figures = Figures(load)
    }
}

nonisolated private extension VaultData.Wealth {
    init(_ load: VaultLoad.Wealth) {
        loans = load.loans
        overview = load.overview
        installments = load.installments
        installmentsByPeriod = LinkedInstallment.index(load.installments)
        assets = load.assets
        holdings = load.holdings
        holdingInstallments = load.holdingInstallments
        summary = load.summary
    }
}

nonisolated private extension VaultData.Figures {
    init(_ load: VaultLoad) {
        let request = load.request
        let loaded = load.figures
        let allFlows = load.snapshot.flows
        let flows = allFlows.filter { !$0.archived }

        people = loaded.people
        // More than a page of openings alone is no vault starting out.
        let latest = load.rows.latest
        hasActivity = latest.nextCursor != nil || latest.items.contains {
            !TransactionRow.isOpening($0.category, isSystem: $0.categoryIsSystem)
        }
        month = LedgerSummary(load)
        // Every wallet goes in, archived ones too: one emptied in March still
        // held money in January, and its column says so.
        let year = YearSummary.build(
            year: request.month.year,
            upTo: request.month,
            rows: loaded.year,
            previousRows: loaded.previousYear,
            vaultPeople: loaded.people,
            person: request.person,
            today: request.currentMonth
        )
        self.year = year
        yearCategoryTotals = loaded.yearCategories
        yearCategories = SummaryCategories.rows(loaded.yearCategories)
        categoryHeat = CategoryHeat.build(buckets: loaded.categoryBuckets, shares: yearCategories, upTo: request.month)
        // The envelopes are the family's whatever PERSONA says, in the table
        // and on the cards: their figures come from the unfiltered matrices,
        // and so do the table's columns, every person of the vault's rows in
        // the core's order.
        envelopeYear = EnvelopeYear.build(
            flows: flows,
            flowPerson: loaded.yearFlowPerson,
            transfers: loaded.yearFlowTransfers,
            balances: loaded.flowBalances,
            upTo: request.month,
            people: loaded.people
        )
        flowCards = FlowCard.cards(
            flows: flows,
            month: EnvelopeYear.build(
                flows: flows,
                flowPerson: loaded.flowPerson,
                transfers: loaded.flowTransfers,
                balances: loaded.flowBalances,
                upTo: request.month,
                people: []
            )
        )
        // Archived flows included: one archived in the year still spent in it.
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
        fixedCosts = FixedCosts.build(
            templates: LinkedInstallment.counted(
                load.recurring.templates,
                idle: LinkedInstallment.idle(load.wealth.installments, today: request.today)
            ),
            year: year
        )
        topExpenses = load.rows.yearTopExpenses
    }
}

nonisolated private extension LedgerSummary {
    /// The panel's six aggregates, as they came back from one visit.
    init(_ load: VaultLoad) {
        let loaded = load.figures
        let empty = PeriodTotals(income: 0, expense: 0, refund: 0, netExpense: 0)
        self.init(
            month: load.request.month,
            flowPerson: loaded.flowPerson,
            categories: loaded.categoryTotals,
            totals: loaded.monthPair.count > 1 ? loaded.monthPair[1] : empty,
            previous: loaded.monthPair.first ?? empty,
            trailing: loaded.trailing,
            trailingMonths: load.request.month.trailingYear().months
        )
    }
}
