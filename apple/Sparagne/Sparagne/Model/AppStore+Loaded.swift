import SparagneCore

/// The loaded data by the names the views read: each a field of the group it is stored in (`VaultData`).
///
/// Reading one tracks its group. A group is stored again only when something
/// in it changed, so a write redraws what shows its figures and nothing else.
extension AppStore {
    // MARK: Accounts and categories

    var snapshot: VaultSnapshot? { accounts.snapshot }
    var names: NameBook { accounts.names }
    /// The active categories, for the pickers.
    var categories: [CategoryView] { categoryData.active }
    /// Active and archived categories, for the Categories table.
    var windowCategories: [CategoryView] { categoryData.all }
    var categoryAliases: [AliasView] { categoryData.aliases }
    /// The categories used in the last 90 days, most recent first: the tier
    /// the CATEGORY cells' list puts first (`CategoryCompletion`).
    var recentCategoryIds: [Uuid] { tabLists.recentCategoryIds }
    /// Rows per category id over the last 12 months, voided excluded: the
    /// usage column of the SETUP categories (`loadCategoryUsage`).
    var categoryUsage: [Uuid: Int] { tabLists.categoryUsage }

    // MARK: The Mastro

    var transactions: [TransactionView] { ledger.transactions }
    var nextCursor: String? { ledger.nextCursor }
    var allRows: [TransactionRow] { ledger.rows }
    /// The persons of the vault's live rows (`people()`): the PERSONA
    /// segmented control, and the names the summaries break down by. Who
    /// may be named on a new row is `assignablePeople`, a different list:
    /// a member who never had a row is in that one only, a former member
    /// with rows left behind in this one only.
    var peopleInRows: [String] { figures.people }
    /// The vault has a live income, expense or refund, in any year, besides
    /// the opening balances of its wallets. Without one the Riepilogo shows
    /// the first steps instead of its tables.
    var hasActivity: Bool { figures.hasActivity }
    /// Everything the ledger's summary panel draws.
    var summary: LedgerSummary? { figures.month }

    // MARK: The RIEPILOGO
    //
    // All of the same load, so none of them describes a different month,
    // person or vault from the table.

    /// Everything the RIEPILOGO's table draws: the year of `month`, up to `month`.
    var year: YearSummary? { figures.year }
    /// The year's categories, heaviest first, eight and "other".
    var yearCategories: [CategoryShare] { figures.yearCategories }
    /// The months x categories grid.
    var categoryHeat: CategoryHeat? { figures.categoryHeat }
    /// Every active envelope's year.
    var envelopeYear: EnvelopeYear? { figures.envelopeYear }
    /// Every active flow at the end of the month on screen, in the order its
    /// cards are drawn.
    var flowCards: [FlowCard] { figures.flowCards }
    /// The cash-flow Sankey of the month on screen, for the PERSONA filter,
    /// `nil` when the month earned and spent nothing.
    var sankeyMonth: CashFlowSankey? { figures.sankeyMonth }
    /// The same for the year so far.
    var sankeyYear: CashFlowSankey? { figures.sankeyYear }
    /// What the recurring expenses commit a month, `nil` without any.
    var fixedCosts: FixedCosts? { figures.fixedCosts }
    /// The year's heaviest expenses, largest first.
    var topExpenses: [TopExpense] { figures.topExpenses }
    /// The strip of things to do; empty, it is not drawn. Only what this
    /// account can act on, so a vault it only reads has no periods to
    /// decide, recurring or of the allocation plan. The rows without a
    /// category follow PERSONA, like the lookup their chip opens
    /// (`revealFirstUncategorized`).
    var summaryTodo: [SummaryTodoItem] {
        SummaryTodo.items(
            dueRecurring: actionableDueCount,
            pendingAllocation: isReadOnly ? nil : pendingAllocation,
            dueInstallments: actionableInstallmentCount,
            yearCategories: figures.yearCategoryTotals
        )
    }

    // MARK: Recurring

    /// Periods still waiting for a decision, refreshed with the rest so the
    /// top bar's due pill (`DuePill`, `Views/Chrome/TopBar.swift`), the
    /// Ricorrenze tab and the Mastro's pending rows stay current without a
    /// separate poll.
    var pendingRecurringItems: [PendingRecurring] { recurring.pending }
    /// Every template, active and archived, as the Ricorrenze tab lists them.
    var recurringTemplates: [RecurringView] { recurring.templates }
    /// The periods of the next days, soonest first, for the Ricorrenze tab's
    /// agenda (`loadUpcomingRecurring`).
    var upcomingRecurring: [DuePeriod] { tabLists.upcomingRecurring }

    // MARK: Allocation

    /// The vault's allocation plan, `nil` until one is made; with the period
    /// waiting for a decision and the incomes it would share out, refreshed
    /// like the due recurring periods, so the Riparto tab's count and card
    /// follow a sync.
    var allocationPlan: AllocationPlanView? { allocation.plan }
    var pendingAllocation: PendingAllocation? { allocation.pending }
    var allocationBase: AllocationBase { allocation.base }
    /// The plan's decided periods, most recent first (`loadAllocationRuns`).
    var allocationRuns: [AllocationRunView] { tabLists.allocationRuns }

    // MARK: Loans, homes, investments and net worth

    /// Every loan of the vault, archived included, by name: the Patrimonio tab.
    var loans: [LoanView] { wealth.loans }
    /// Every active loan as of today: residual, progress, next installment.
    var loanOverview: [LoanOverview] { wealth.overview }
    /// The amount a linked template's due date is recorded with, by template
    /// and due date: what `execution()` sends as `ExecuteRecurring.amount`.
    var linkedInstallments: [LinkedInstallment] { wealth.installments }
    /// `linkedInstallments` by template and month (`LinkedInstallment.key`),
    /// for `installmentAmount`, which every due row asks.
    var installmentsByPeriod: [String: Int64] { wealth.installmentsByPeriod }
    /// Every home of the vault, archived included, by name.
    var assets: [AssetView] { wealth.assets }
    /// Every investment of the vault, archived included, by name.
    var holdings: [HoldingView] { wealth.holdings }
    /// The savings plans of the investments not archived, each with the
    /// installments up to today neither recorded nor skipped.
    var holdingInstallments: [HoldingInstallments] { wealth.holdingInstallments }
    /// The Patrimonio figures as of today, for the household and each
    /// person; `nil` until loaded.
    var wealthSummary: WealthSummary? { wealth.summary }
}
