import SwiftUI
import SparagneCore

/// The Patrimonio tab: the wallets' money, the homes and the investments
/// against what the loans and mortgages still owe, each in its table, and the
/// selected loan or investment in an inspector. Everything is as of today: the
/// tab ignores the month. With a PERSONA picked, the figures are that
/// person's, each thing at their share of it.
struct WealthTab: View {
    let store: AppStore
    @Environment(WindowCommands.self) private var commands
    private let preferences = AppPreferences.shared

    /// The user's pick in the tables. `nil` until there is one, and then the
    /// inspector shows the first loan (`WealthSelection`), so the layout never
    /// jumps.
    @State private var picked: Uuid?
    /// Every pick, the same row again included (`SidePanelLayout.picks`).
    @State private var picks = 0
    /// The day the figures count from, taken again at midnight.
    @State private var today = CoreDate.day(Date())
    /// The schedules of the archived loans, which the core's overview leaves
    /// out: their rows still say how they ended.
    @State private var archivedSchedules: [Uuid: LoanSchedule] = [:]

    static var inspectorWidth: CGFloat { Metrics.scaled(340) }

    var body: some View {
        let rows = LoanRow.rows(
            loans: store.loans,
            overview: store.loanOverview,
            schedules: archivedSchedules,
            today: today
        )
        let wealth = WealthShown.pick(store.wealthSummary, person: store.person)
        let visible = Self.visible(rows, loans: store.loans, shown: wealth)
        let holdings = HoldingTable.rows(store, shown: wealth, today: today)
        let selection = WealthSelection(picked: picked, loans: visible.map(\.id), holdings: holdings.map(\.id))
        SidePanelLayout(width: Self.inspectorWidth, picks: picks) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    WealthCards(
                        figures: WealthFigures.build(
                            wallets: store.snapshot?.wallets ?? [],
                            loans: store.loans,
                            overview: store.loanOverview
                        ),
                        shown: wealth
                    )
                    HouseTable(store: store, shown: wealth, today: today)
                    HoldingTable(
                        store: store, shown: wealth, today: today, selection: selection?.holdingId, select: pick
                    )
                    LoanTable(
                        store: store, rows: visible, shown: wealth, today: today, selection: selection?.loanId, select: pick
                    )
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } side: {
            if let row = holdings.first(where: { $0.id == selection?.holdingId }) {
                HoldingInspector(store: store, row: row, today: today)
                    .id(row.id)
            } else {
                inspector(selection?.loanId, wealth: wealth)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: store.loans.filter(\.archived)) {
            var loaded: [Uuid: LoanSchedule] = [:]
            for loan in store.loans where loan.archived {
                loaded[loan.id] = await store.loanSchedule(loan.id)
            }
            archivedSchedules = loaded
        }
        .task {
            for await _ in NotificationCenter.default.messages(of: Calendar.self, for: .calendarDayChanged) {
                today = CoreDate.day(Date())
            }
        }
        // Opening the tab, a coin or a listing linked, another vault or a new
        // day asks for the prices whose turn it is.
        .onChange(of: PriceRound(store: store, today: today, isOn: preferences.updatesHoldingPrices), initial: true) { _, round in
            if round.isOn { Task { await store.updateHoldingPrices(isAsked: false) } }
        }
        .onAppear { today = CoreDate.day(Date()) }
        // Another vault: the pick named a row of the vault that is gone.
        .onChange(of: store.currentVault?.id) { _, _ in picked = nil }
    }

    private func pick(_ id: Uuid) {
        picked = id
        picks += 1
    }

    /// The loans of the table: all of them, or under PERSONA the ones the
    /// person owes a share of (an archived one by its owners, which the
    /// summary no longer counts).
    static func visible(_ rows: [LoanRow], loans: [LoanView], shown: WealthShown) -> [LoanRow] {
        guard let person = shown.person else { return rows }
        let owned = Set(loans.filter { loan in
            shown.loanParts[loan.id] != nil || (loan.archived && loan.owners.contains { $0.person == person })
        }.map(\.id))
        return rows.filter { owned.contains($0.id) }
    }

    @ViewBuilder
    private func inspector(_ id: Uuid?, wealth: WealthShown) -> some View {
        if let id, let loan = store.loans.first(where: { $0.id == id }) {
            LoanInspector(
                store: store,
                loan: loan,
                overview: store.loanOverview.first { $0.loanId == id },
                today: today,
                shown: wealth
            )
            .id(id)
        } else {
            InspectorEmptyState(
                title: String(localized: "No loans"),
                text: String(localized: "Add a loan or a mortgage to follow its debt: the bank charges the installments, Sparagne keeps count of what is left.")
            ) {
                if store.canWrite {
                    Button(String(localized: "New loan\u{2026}")) {
                        commands.send(.newLoan)
                    }
                }
            }
        }
    }
}

/// What makes the tab ask for the investments' prices again.
private struct PriceRound: Equatable {
    let vaultId: Uuid?
    let prices: [PriceKey]
    let today: NaiveDate
    let isOn: Bool

    init(store: AppStore, today: NaiveDate, isOn: Bool) {
        vaultId = store.currentVault?.id
        prices = store.holdings.filter { !$0.archived }.compactMap(\.details.priceKey)
        self.today = today
        self.isOn = isOn
    }
}

// MARK: - The cards

/// Liquidità, Investimenti when there are any, Debito residuo and Patrimonio
/// netto, side by side: from the core's summary, the household's or the
/// PERSONA's, with «liquido» under the net worth; until the store has a
/// summary, the wallets less the loans.
struct WealthCards: View {
    /// The wallets and the loans' overview, as the tab had them before homes.
    let figures: WealthFigures
    let shown: WealthShown

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let totals = shown.totals {
                    summaryCards(totals)
                } else {
                    plainCards
                }
            }
            if let person = shown.person, let household = shown.household {
                Text(String(localized: "\(person)'s part: homes, investments and loans at their shares \u{00B7} together \(LedgerMoney.bare(household.netWorth))"))
                    .font(Face.ui(11.5))
                    .foregroundStyle(Ink.text3)
                    .padding(.leading, 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Wealth as of today"))
    }

    @ViewBuilder
    private func summaryCards(_ totals: WealthTotals) -> some View {
        let loans = shown.isPerson
            ? shown.loanParts.values.filter { $0.residualPart > 0 }.count
            : figures.activeLoans
        WealthCard(
            title: String(localized: "Liquidity"),
            value: LedgerMoney.bare(totals.liquidity),
            caption: shown.isPerson
                ? String(localized: "their part of the liquidity")
                : (figures.wallets.isEmpty ? nil : WealthText.wallets(figures.wallets)),
            help: String(localized: "What the wallets hold as of today, whatever month is shown")
        )
        if totals.investments > 0 || totals.invested > 0 {
            WealthCard(
                title: String(localized: "Investments"),
                value: LedgerMoney.bare(totals.investments),
                caption: HoldingRow.summary(totals),
                help: WealthHint.investments
            )
        }
        WealthCard(
            title: String(localized: "Remaining debt"),
            value: LedgerMoney.bare(totals.debt),
            caption: debtCaption(loans: loans, houseDebt: totals.houseDebt),
            help: WealthHint.remainingDebt
        )
        WealthCard(
            title: String(localized: "Net worth"),
            value: LedgerMoney.bare(totals.netWorth),
            tint: totals.netWorth < 0 ? Ink.negative : Ink.text,
            caption: String(localized: "liquid \(LedgerMoney.bare(totals.liquidNetWorth))"),
            help: String(localized: "liquidity + homes + investments \u{2212} debt; liquid: liquidity \u{2212} the loans on no home")
        )
    }

    /// «2 prestiti attivi · di cui mutuo 152.490,96».
    private func debtCaption(loans: Int, houseDebt: Int64) -> String {
        let count = String(localized: "\(loans) active loans")
        guard houseDebt > 0 else { return count }
        return "\(count) \u{00B7} \(String(localized: "of which mortgage \(LedgerMoney.bare(houseDebt))"))"
    }

    @ViewBuilder
    private var plainCards: some View {
        WealthCard(
            title: String(localized: "Liquidity"),
            value: LedgerMoney.bare(figures.liquidity),
            caption: figures.wallets.isEmpty ? nil : WealthText.wallets(figures.wallets)
        )
        WealthCard(
            title: String(localized: "Remaining debt"),
            value: LedgerMoney.bare(figures.debt),
            caption: String(localized: "\(figures.activeLoans) active loans")
        )
        WealthCard(
            title: String(localized: "Net worth"),
            value: LedgerMoney.bare(figures.netWorth),
            tint: figures.netWorth < 0 ? Ink.negative : Ink.text,
            caption: String(localized: "liquidity \u{2212} debt")
        )
    }
}

/// One of the figures: its title, the number, a line under it.
private struct WealthCard: View {
    let title: String
    let value: String
    var tint: Color = Ink.text
    var caption: String?
    /// On hover; the caption when `nil`.
    var help: String?

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Face.footnote)
                    .foregroundStyle(Ink.text3)
                Text(value)
                    .font(Face.display)
                    .foregroundStyle(tint)
                Text(caption ?? " ")
                    .font(Face.row)
                    .foregroundStyle(Ink.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.card(title: title, value: value, caption: caption))
        .help(ifAny: help ?? caption)
    }
}
