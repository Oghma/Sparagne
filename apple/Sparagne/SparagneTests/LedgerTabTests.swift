import SparagneCore
import Testing

@testable import Sparagne

/// The sheet tabs at the bottom of the window: their
/// order is the tab bar's and the View menu's ⌘1 to ⌘6, so it is checked
/// without a window.
struct LedgerTabTests {
    @Test("The tabs run Riepilogo, Mastro, Ricorrenze, Riparto, Patrimonio, Setup")
    func order() {
        #expect(LedgerTab.allCases == [.summary, .ledger, .recurring, .allocation, .wealth, .setup])
    }

    @Test("Every tab has a label of its own")
    func labels() {
        let labels = LedgerTab.allCases.map(\.label)
        #expect(labels.allSatisfy { !$0.isEmpty })
        #expect(Set(labels).count == labels.count)
    }

    @Test("⌘1 to ⌘6 select the tabs in the bar's order")
    func shortcuts() {
        #expect(LedgerTab(shortcut: 1) == .summary)
        #expect(LedgerTab(shortcut: 2) == .ledger)
        #expect(LedgerTab(shortcut: 3) == .recurring)
        #expect(LedgerTab(shortcut: 4) == .allocation)
        #expect(LedgerTab(shortcut: 5) == .wealth)
        #expect(LedgerTab(shortcut: 6) == .setup)
        for tab in LedgerTab.allCases {
            #expect(LedgerTab(shortcut: tab.shortcut) == tab)
        }
    }

    @Test("A digit outside the bar selects nothing")
    func shortcutsOutOfRange() {
        #expect(LedgerTab(shortcut: 0) == nil)
        #expect(LedgerTab(shortcut: 7) == nil)
        #expect(LedgerTab(shortcut: -1) == nil)
    }
}

/// The Patrimonio's top bar and the pieces its views split figures with,
/// checked without a window.
struct WealthTabTests {
    @Test("PERSONA shows on the Riepilogo and the Patrimonio, not on the other tabs")
    func peopleOnWealth() {
        let shown = LedgerTab.allCases.filter { TopBar.showsPeople(on: $0) }
        #expect(shown == [.summary, .wealth])
    }

    @Test("Shares read as percentages with two decimals at most, and write back the way they are typed")
    func percentages() {
        #expect(OwnersDraft.basisPoints("50") == 5_000)
        #expect(OwnersDraft.basisPoints("33,33") == 3_333)
        #expect(OwnersDraft.basisPoints("12.5 %") == 1_250)
        #expect(OwnersDraft.basisPoints("100") == 10_000)
        #expect(OwnersDraft.basisPoints("100,01") == nil)
        #expect(OwnersDraft.basisPoints("1,234") == nil)
        #expect(OwnersDraft.basisPoints("") == nil)
        #expect(OwnersDraft.basisPoints("abc") == nil)
        #expect(OwnersDraft.percentText(5_000) == "50")
        #expect(OwnersDraft.percentText(3_334) == "33,34")
        #expect(OwnersDraft.percentText(1_250) == "12,5")
    }

    @Test("An owner's part splits by largest remainder, so the parts make the whole")
    func ownerParts() {
        let halves = [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)]
        let matteo = OwnersText.part(of: 1_370_337, owners: halves, person: "matteo")
        let elisa = OwnersText.part(of: 1_370_337, owners: halves, person: "elisa")
        #expect((matteo ?? 0) + (elisa ?? 0) == 1_370_337)
        // The odd cent goes to the one that sorts first.
        #expect(elisa == 685_169)
        #expect(OwnersText.part(of: 100, owners: halves, person: "giulia") == nil)

        let thirds = [
            OwnerShare(person: "a", shareBp: 3_333),
            OwnerShare(person: "b", shareBp: 3_333),
            OwnerShare(person: "c", shareBp: 3_334),
        ]
        let parts = ["a", "b", "c"].compactMap { OwnersText.part(of: 10_000, owners: thirds, person: $0) }
        #expect(parts.reduce(0, +) == 10_000)
        #expect(OwnersText.part(of: -101, owners: halves, person: "elisa") == -51)
    }

    @Test("Owner lists read as names and percentages")
    func ownerList() {
        #expect(OwnersText.percent(5_000) == "50%")
        #expect(OwnersText.list([]) == TransactionRow.placeholder)
        let list = OwnersText.list([OwnerShare(person: "matteo", shareBp: 7_000), OwnerShare(person: "elisa", shareBp: 3_000)])
        #expect(list == "matteo 70% \u{00B7} elisa 30%")
    }

    @Test("PERSONA picks the person's figures, and a person the summary does not list shows the household")
    func pick() {
        let totals = WealthTotals(
            liquidity: 100, assetsValue: 200, debt: 50, houseDebt: 40, otherDebt: 10, netWorth: 250, liquidNetWorth: 90
        )
        let half = WealthTotals(
            liquidity: 50, assetsValue: 100, debt: 25, houseDebt: 20, otherDebt: 5, netWorth: 125, liquidNetWorth: 45
        )
        let summary = WealthSummary(
            household: totals,
            people: [
                PersonWealth(
                    person: "matteo",
                    totals: half,
                    houses: [PersonPart(assetId: "h", shareBp: 5_000, valuePart: 100, debtPart: 20, equityPart: 80)],
                    loans: [PersonLoanPart(loanId: "l", shareBp: 5_000, residualPart: 20, nextPaymentPart: 3)]
                ),
            ],
            houses: [HouseOverview(assetId: "h", value: 200, debt: 40, equity: 160, loanIds: ["l"])]
        )
        let household = WealthShown.pick(summary, person: nil)
        #expect(!household.isPerson)
        #expect(household.totals == totals)
        #expect(household.houses["h"]?.equity == 160)
        #expect(household.loanParts.isEmpty)

        let matteo = WealthShown.pick(summary, person: "matteo")
        #expect(matteo.person == "matteo")
        #expect(matteo.totals == half)
        #expect(matteo.household == totals)
        #expect(matteo.houseParts["h"]?.equityPart == 80)
        #expect(matteo.loanParts["l"]?.residualPart == 20)

        #expect(!WealthShown.pick(summary, person: "giulia").isPerson)
        #expect(WealthShown.pick(nil, person: "matteo").totals == nil)
    }

    @Test("A house's parts under PERSONA are the core's, which a split of the whole equity can miss by a cent")
    func houseParts() {
        // Value 1.000,00, debt 500,01 at 50/50: the core gives elisa the
        // debt's cent, so matteo's equity is 250,00; a split of 499,99 gives
        // elisa its cent, and matteo 249,99.
        let halves = [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)]
        let none = WealthTotals(
            liquidity: 0, assetsValue: 0, debt: 0, houseDebt: 0, otherDebt: 0, netWorth: 0, liquidNetWorth: 0
        )
        let summary = WealthSummary(
            household: none,
            people: [
                PersonWealth(
                    person: "matteo",
                    totals: none,
                    houses: [PersonPart(assetId: "h", shareBp: 5_000, valuePart: 50_000, debtPart: 25_000, equityPart: 25_000)],
                    loans: []
                ),
            ],
            houses: [HouseOverview(assetId: "h", value: 100_000, debt: 50_001, equity: 49_999, loanIds: ["l"])]
        )
        let matteo = WealthShown.pick(summary, person: "matteo")
        #expect(OwnersText.part(of: 49_999, owners: halves, person: "matteo") == 24_999)
        #expect(matteo.housePart("h", .equity) == 25_000)
        #expect(matteo.housePart("h", .debt) == 25_000)
        #expect(matteo.housePart("h", .value) == 50_000)
        #expect(WealthShown.pick(summary, person: nil).housePart("h", .equity) == nil)
    }
}
