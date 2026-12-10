import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The home, owners and payers drafts read without a store: what each sheet
/// sends, and what it says is wrong, in the core's own rules.
struct HouseDraftTests {
    // MARK: - Owners

    @Test("One person is 100%; two people 50/50 or 70/30; three people to the cent; percent text round-trips")
    func ownersRead() {
        #expect(OwnersDraft(person: "matteo").shares() == .success([OwnerShare(person: "matteo", shareBp: 10_000)]))
        var draft = OwnersDraft(owners: [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)])
        #expect(draft.rows.map(\.percent) == ["50", "50"])
        draft.rows[0].percent = "70"
        draft.rows[1].percent = "30 %"
        #expect(draft.shares() == .success([
            OwnerShare(person: "matteo", shareBp: 7_000),
            OwnerShare(person: "elisa", shareBp: 3_000),
        ]))
        let three = OwnersDraft(owners: [
            OwnerShare(person: "a", shareBp: 3_333),
            OwnerShare(person: "b", shareBp: 3_333),
            OwnerShare(person: "c", shareBp: 3_334),
        ])
        #expect(three.rows.map(\.percent) == ["33,33", "33,33", "33,34"])
        #expect(three.shares().map { $0.map(\.shareBp) } == .success([3_333, 3_333, 3_334]))
        #expect(OwnersDraft.percentText(2_180) == "21,8")
        #expect(OwnersDraft.basisPoints("12.5") == 1_250)
        #expect(OwnersDraft.basisPoints("33,333") == nil)
        #expect(OwnersDraft.basisPoints("101") == nil)
    }

    @Test("Owners are refused on count, person, percentage and sum, in that order")
    func ownersRefused() {
        var draft = OwnersDraft()
        draft.rows = []
        #expect(draft.shares() == .failure(.count))
        draft.rows = (0..<9).map { OwnersDraft.Row(person: "p\($0)", percent: "1") }
        #expect(draft.shares() == .failure(.count))
        #expect(OwnersDraft(person: " ").shares() == .failure(.person))
        draft.rows = [OwnersDraft.Row(person: "matteo", percent: "50"), OwnersDraft.Row(person: "matteo", percent: "50")]
        #expect(draft.shares() == .failure(.person))
        draft.rows[1].person = "elisa"
        draft.rows[1].percent = "0"
        #expect(draft.shares() == .failure(.percent))
        draft.rows[1].percent = "cinquanta"
        #expect(draft.shares() == .failure(.percent))
        draft.rows[1].percent = "49,99"
        #expect(draft.shares() == .failure(.sum))
        draft.rows[1].percent = "50,01"
        #expect(draft.shares() == .failure(.sum))
    }

    // MARK: - Home

    @Test("A home reads its name, deed price, date and owners; a saved one round-trips and patches only what changed")
    func homeReads() throws {
        var draft = AssetDraft(today: try #require(CoreDate.localDay("2024-02-14")), owner: "matteo")
        draft.name = "  Casa  "
        #expect(draft.valueAmount() == .failure(.value))
        draft.value = "250.000,00"
        #expect(draft.valueAmount() == .success(25_000_000))
        draft.note = "  "
        let fields = try draft.fields().get()
        #expect(fields == AssetFields(
            name: "Casa",
            note: nil,
            value: 25_000_000,
            acquiredOn: "2024-02-14",
            owners: [OwnerShare(person: "matteo", shareBp: 10_000)]
        ))

        let saved = AssetView(
            id: "home",
            kind: .home,
            name: "Casa",
            note: "rogito",
            value: 25_000_000,
            acquiredOn: "2024-02-14",
            owners: [OwnerShare(person: "matteo", shareBp: 5_000), OwnerShare(person: "elisa", shareBp: 5_000)],
            archived: false,
            createdBy: "matteo"
        )
        var edit = AssetDraft(asset: saved)
        #expect(edit.value == "250000,00")
        #expect(edit.patch(of: saved).map(\.isEmpty) == .success(true))
        edit.note = ""
        edit.owners.rows[0].percent = "70"
        edit.owners.rows[1].percent = "30"
        var expected = AssetPatch()
        expected.note = ""
        expected.owners = [OwnerShare(person: "matteo", shareBp: 7_000), OwnerShare(person: "elisa", shareBp: 3_000)]
        #expect(edit.patch(of: saved) == .success(expected))
    }

    @Test("A home is refused on its name, then its price, then its owners")
    func homeRefused() {
        var draft = AssetDraft(today: Date(), owner: "matteo")
        draft.name = " "
        #expect(draft.fields() == .failure(.name))
        draft.name = "Casa"
        draft.value = "0"
        #expect(draft.fields() == .failure(.value))
        draft.value = "1.000,00"
        draft.owners.rows[0].percent = "90"
        #expect(draft.fields() == .failure(.owners(.sum)))
    }

    // MARK: - Payers

    private static func row(_ id: Uuid?, _ kind: PayersDraft.PartKind, _ text: String = "") -> PayersDraft.Row {
        PayersDraft.Row(recurringId: id, kind: kind, text: text)
    }

    @Test("Payers read as the core takes them: a fixed amount and the rest, shares making 100%, one payer for all of it")
    func payersRead() {
        var draft = PayersDraft()
        #expect(draft.payers() == .success([]))
        draft.rows = [Self.row("matteo", .fixed, "790,00"), Self.row("elisa", .rest)]
        #expect(draft.payers() == .success([
            LoanPayer(recurringId: "matteo", part: .fixed(amount: 79_000)),
            LoanPayer(recurringId: "elisa", part: .rest),
        ]))
        draft.rows = [Self.row("a", .share, "33,33"), Self.row("b", .share, "33,33"), Self.row("c", .share, "33,34")]
        #expect(draft.payers().map { $0.map(\.part) } == .success([.share(bp: 3_333), .share(bp: 3_333), .share(bp: 3_334)]))
        draft.rows = [Self.row("a", .fixed, "12")]
        #expect(draft.payers() == .success([LoanPayer(recurringId: "a", part: .rest)]))
    }

    @Test("Payers are refused as the core refuses them")
    func payersRefused() {
        var draft = PayersDraft()
        draft.rows = (0..<9).map { Self.row("t\($0)", .share, "1") }
        #expect(draft.payers() == .failure(.count))
        draft.rows = [Self.row(nil, .rest)]
        #expect(draft.payers() == .failure(.template))
        draft.rows = [Self.row("a", .rest), Self.row("a", .share, "10")]
        #expect(draft.payers() == .failure(.template))
        draft.rows = [Self.row("a", .rest), Self.row("b", .rest)]
        #expect(draft.payers() == .failure(.rest))
        draft.rows = [Self.row("a", .rest), Self.row("b", .share, "0")]
        #expect(draft.payers() == .failure(.part))
        draft.rows = [Self.row("a", .rest), Self.row("b", .fixed, "-5")]
        #expect(draft.payers() == .failure(.part))
        draft.rows = [Self.row("a", .rest), Self.row("b", .share, "100")]
        #expect(draft.payers() == .failure(.sum))
        draft.rows = [Self.row("a", .share, "50"), Self.row("b", .share, "49,99")]
        #expect(draft.payers() == .failure(.sum))
        draft.rows = [Self.row("a", .share, "50"), Self.row("b", .fixed, "100")]
        #expect(draft.payers() == .failure(.sum))
    }

    @Test("The split is the core's: 790,00 and the rest of 1.010,20, thirds by largest remainder, fixed parts cut to a small installment")
    func split() {
        let real = [
            LoanPayer(recurringId: "matteo", part: .fixed(amount: 79_000)),
            LoanPayer(recurringId: "elisa", part: .rest),
        ]
        #expect(PayersDraft.split(101_020, among: real) == [79_000, 22_020])
        // A rate change moves only the rest.
        #expect(PayersDraft.split(98_000, among: real) == [79_000, 19_000])
        // A shorter last installment: the fixed part takes it all.
        #expect(PayersDraft.split(50_000, among: real) == [50_000, 0])
        let thirds = ["a", "b", "c"].map { LoanPayer(recurringId: $0, part: .share(bp: 3_333)) }
            .enumerated().map { $0.offset == 2 ? LoanPayer(recurringId: $0.element.recurringId, part: .share(bp: 3_334)) : $0.element }
        #expect(PayersDraft.split(100, among: thirds) == [33, 33, 34])
        #expect(PayersDraft.split(101, among: thirds).reduce(0, +) == 101)
        // Shares and a rest: the shares round down, the rest takes the cents.
        let mixed = [LoanPayer(recurringId: "a", part: .share(bp: 3_333)), LoanPayer(recurringId: "b", part: .rest)]
        #expect(PayersDraft.split(1_001, among: mixed) == [333, 668])
        // Ties go to the earlier payer.
        let halves = [LoanPayer(recurringId: "a", part: .share(bp: 5_000)), LoanPayer(recurringId: "b", part: .share(bp: 5_000))]
        #expect(PayersDraft.split(101, among: halves) == [51, 50])

        var draft = PayersDraft(payers: real)
        #expect(draft.rows.map(\.text) == [LedgerMoney.bare(79_000), ""])
        #expect(draft.parts(of: 101_020) == [79_000, 22_020])
        draft.rows[0].text = "x"
        #expect(draft.parts(of: 101_020) == [nil, nil])
    }

    @Test("A payer joining is filled in from the templates' amounts when they make the installment, else in an equal share; the other rows stay")
    func prefill() {
        var draft = PayersDraft()
        draft.rows = [Self.row("elisa", .rest), Self.row("matteo", .share)]
        let fits = draft.filling(1, amounts: ["elisa": 22_020, "matteo": 79_000], installment: 101_020)
        #expect(fits.rows.map(\.kind) == [.rest, .fixed])
        #expect(fits.rows.map(\.text) == ["", LedgerMoney.bare(79_000)])
        #expect(fits.payers() == .success([
            LoanPayer(recurringId: "elisa", part: .rest),
            LoanPayer(recurringId: "matteo", part: .fixed(amount: 79_000)),
        ]))
        // 1.010,20 + 790,00 is not the installment: half each.
        let equal = draft.filling(1, amounts: ["elisa": 101_020, "matteo": 79_000], installment: 101_020)
        #expect(equal.rows.map(\.kind) == [.rest, .share])
        #expect(equal.rows.map(\.text) == ["", "50"])
        #expect(equal.parts(of: 101_020) == [50_510, 50_510])

        // A third payer on saved parts: only the new row is filled in.
        var saved = fits
        saved.rows.append(Self.row("giulia", .share))
        let third = saved.filling(2, amounts: ["elisa": 22_020, "matteo": 79_000, "giulia": 5_000], installment: 101_020)
        #expect(third.rows.map(\.kind) == [.rest, .fixed, .share])
        #expect(third.rows.map(\.text) == ["", LedgerMoney.bare(79_000), "33,33"])

        // With nobody else taking the rest, the new row takes it.
        var shares = PayersDraft()
        shares.rows = [Self.row("elisa", .share, "100"), Self.row("matteo", .share)]
        #expect(shares.filling(1, amounts: [:], installment: nil).rows.map(\.kind) == [.share, .rest])
        #expect(shares.filling(1, amounts: [:], installment: nil).rows[0].text == "100")

        // Nothing to do without a template, or alone.
        saved.rows[2].recurringId = nil
        #expect(saved.filling(2, amounts: [:], installment: nil) == saved)
        let alone = PayersDraft(payers: [LoanPayer(recurringId: "elisa", part: .rest)])
        #expect(alone.filling(0, amounts: [:], installment: nil) == alone)
    }

    // MARK: - What a loan's save sends

    private static func mortgage() -> LoanView {
        LoanView(
            id: "loan",
            name: "Mutuo casa",
            note: nil,
            terms: LoanTerms(
                principal: 24_800_000,
                annualRatePpm: 27_000,
                months: 360,
                firstDue: "2025-12-05",
                installment: .contract(amount: 100_770),
                upfrontFees: 0,
                installmentFee: 250
            ),
            events: [],
            payers: [LoanPayer(recurringId: "elisa", part: .rest)],
            archived: false,
            createdBy: "matteo",
            assetId: nil,
            owners: [OwnerShare(person: "matteo", shareBp: 10_000)],
            ownersSet: false
        )
    }

    @Test("An edit sends only what changed; leaving a home or saving owners to confirm sends the owners shown; a new loan sends its home or its owners")
    func links() throws {
        let initial = LoanDraft(loan: Self.mortgage())
        #expect(initial.links(from: initial, isNew: false) == .success(LoanLinks()))

        var draft = initial
        draft.payers.rows.append(Self.row("matteo", .fixed, "790,00"))
        #expect(draft.links(from: initial, isNew: false) == .success(LoanLinks(payers: [
            LoanPayer(recurringId: "elisa", part: .rest),
            LoanPayer(recurringId: "matteo", part: .fixed(amount: 79_000)),
        ])))
        draft.payers.rows[1].text = "0"
        #expect(draft.links(from: initial, isNew: false) == .failure(.payers(.part)))

        draft = initial
        draft.assetId = "home"
        #expect(draft.links(from: initial, isNew: false) == .success(LoanLinks(assetId: .some("home"))))
        var onHome = initial
        onHome.assetId = "home"
        draft = onHome
        draft.assetId = nil
        #expect(draft.links(from: onHome, isNew: false) == .success(LoanLinks(
            assetId: .some(nil),
            owners: [OwnerShare(person: "matteo", shareBp: 10_000)]
        )))

        #expect(initial.links(from: initial, isNew: false, ownersSet: false) == .success(LoanLinks(
            owners: [OwnerShare(person: "matteo", shareBp: 10_000)]
        )))
        #expect(onHome.links(from: onHome, isNew: false, ownersSet: false) == .success(LoanLinks()))

        var new = LoanDraft()
        new.owners = OwnersDraft(person: "matteo")
        #expect(new.links(from: new, isNew: true) == .success(LoanLinks(owners: [OwnerShare(person: "matteo", shareBp: 10_000)])))
        new.assetId = "home"
        #expect(new.links(from: new, isNew: true) == .success(LoanLinks(assetId: .some("home"))))
        new.assetId = nil
        new.owners.rows[0].person = ""
        #expect(new.links(from: new, isNew: true) == .failure(.owners(.person)))
    }

    @Test("Keeping in line gives each payer template its part of the current installment; a template on no list keeps the whole")
    func alignmentByPart() throws {
        let schedule = WealthFixture.schedule([
            WealthFixture.row(1, due: "2026-01-05", payment: 100_770, fee: 250, residual: 100_770),
            WealthFixture.row(2, due: "2026-02-05", payment: 100_770, fee: 250, residual: 0),
        ])
        let payers = [
            LoanPayer(recurringId: "matteo", part: .fixed(amount: 79_000)),
            LoanPayer(recurringId: "elisa", part: .rest),
        ]
        let elisa = RecurringFixture.template("elisa", amount: 101_020, schedule: RecurringFixture.schedule(.monthly(day: 5), from: "2026-01-05", until: "2026-02-05"))
        let matteo = RecurringFixture.template("matteo", amount: 79_000, schedule: RecurringFixture.schedule(.monthly(day: 16), from: "2026-01-16", until: "2026-02-16"))
        #expect(LoanLink.alignment(of: elisa, to: schedule, today: "2026-01-10", payers: payers).amount == 22_020)
        // On the 16th it ends on its period of the last due month.
        #expect(LoanLink.alignment(of: matteo, to: schedule, today: "2026-01-10", payers: payers).isEmpty)
        #expect(LoanLink.alignment(of: elisa, to: schedule, today: "2026-01-10").isEmpty)
    }

    @Test("A loan takes several templates; one paying another loan is not offered")
    func linkableWithSeveralPayers() {
        let schedule = RecurringFixture.schedule(.monthly(day: 5), from: "2026-01-05")
        let templates = ["a", "b", "c"].map { RecurringFixture.template($0, amount: 100, schedule: schedule) }
        var mine = Self.mortgage()
        mine.payers = [LoanPayer(recurringId: "a", part: .rest), LoanPayer(recurringId: "b", part: .share(bp: 1_000))]
        var other = Self.mortgage()
        other.id = "other"
        other.payers = [LoanPayer(recurringId: "c", part: .rest)]
        #expect(LoanLink.linkable(templates, loans: [mine, other], for: mine).map(\.id) == ["a", "b"])
        #expect(LoanLink.linkable(templates, loans: [mine, other], for: nil).isEmpty)
    }

    // MARK: - The status line under PERSONA

    @Test("Under PERSONA the figures are the person's: their liquidity, homes, debt, loans and parts of the installments")
    func figuresOfAPerson() {
        let totals = { (liquidity: Int64, value: Int64, debt: Int64) in
            WealthTotals(
                liquidity: liquidity,
                assetsValue: value,
                debt: debt,
                houseDebt: debt,
                otherDebt: 0,
                netWorth: liquidity + value - debt,
                liquidNetWorth: liquidity
            )
        }
        let summary = WealthSummary(
            household: totals(10_000, 200_000, 150_000),
            people: [PersonWealth(
                person: "elisa",
                totals: totals(4_000, 100_000, 75_000),
                houses: [],
                loans: [PersonLoanPart(loanId: "loan-1", shareBp: 5_000, residualPart: 75_000, nextPaymentPart: 38_594)]
            )],
            houses: []
        )
        let wallets = [WealthFixture.wallet("Conto", 10_000)]
        let loans = [WealthFixture.loan()]
        let overview = [WealthFixture.overview(residual: 150_000, nextPayment: 77_188)]
        let household = WealthFigures.build(wallets: wallets, loans: loans, overview: overview, summary: summary)
        #expect(household.netWorth == 10_000 + 200_000 - 150_000)
        #expect(household.monthlyInstallments == 77_188)
        let elisa = WealthFigures.build(wallets: wallets, loans: loans, overview: overview, summary: summary, person: "elisa")
        #expect(elisa.liquidity == 4_000)
        #expect(elisa.debt == 75_000)
        #expect(elisa.activeLoans == 1)
        #expect(elisa.monthlyInstallments == 38_594)
        #expect(elisa.netWorth == 29_000)
        let stranger = WealthFigures.build(wallets: wallets, loans: loans, overview: overview, summary: summary, person: "giulia")
        #expect(stranger == household)
    }
}
