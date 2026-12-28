import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// A purchase or a sale as typed, the savings plan's form and the review of
/// its installments.
struct HoldingOperationDraftTests {
    static let today = "2026-12-28"

    static func operation(
        _ kind: OperationKind, _ quantity: ExactDecimal, on date: NaiveDate, amount: Int64 = 10_000, fee: Int64 = 0
    ) -> HoldingOperation {
        HoldingOperation(operationKind: kind, date: date, quantity: quantity, money: .total(amount: amount), fee: fee)
    }

    static func view(_ id: Uuid, _ operation: HoldingOperation, plan date: NaiveDate? = nil) -> HoldingOperationView {
        HoldingOperationView(
            id: id, operation: operation, planDate: date, unitPrice: "1", amount: 10_000, realised: nil
        )
    }

    private static func fund(
        _ operations: [HoldingOperationView] = [],
        opening: ExactDecimal = "2",
        kind: HoldingKind = .etf,
        listing: String? = "VWCE.DE",
        plan: HoldingPlan? = nil,
        skipped: [NaiveDate] = []
    ) -> HoldingView {
        HoldingView.fixture(
            id: "fund",
            details: HoldingDetails(holdingKind: kind, name: "World", coinId: listing, quantity: opening, invested: 20_000),
            operations: operations, plan: plan, skipped: skipped
        )
    }

    private static func draft(_ day: NaiveDate = "2026-12-01") throws -> HoldingOperationDraft {
        HoldingOperationDraft(date: try TestDay.local(day))
    }

    // MARK: - An operation

    @Test("The total or the price of one is typed, the other follows and takes its place when asked")
    func money() throws {
        var draft = try Self.draft()
        #expect(draft.figures.amount == nil && draft.figures.price == nil)
        draft.quantity = "3"
        draft.money = "100"
        #expect(draft.figures == (10_000, "33.333333333333"))
        draft.fee = "0,99"
        #expect(draft.settled == 10_099)
        draft.kind = .sell
        #expect(draft.settled == 9_901)
        #expect(try draft.operation(of: Self.fund(opening: "3"), today: Self.today).get().money == .total(amount: 10_000))

        draft.basis = .unit
        #expect(draft.money == "33,333333333333")
        #expect(draft.figures.amount == 10_000)
        draft.money = "98,42"
        draft.quantity = "1,5"
        #expect(draft.figures.amount == 14_763)
        #expect(try draft.operation(of: Self.fund(), today: Self.today).get().money == .unit(price: "98.42"))
        draft.basis = .total
        #expect(draft.money == "147,63")
    }

    @Test("What is missing is guidance, what does not read is a mistake, in the sheet's order")
    func problems() throws {
        var draft = try Self.draft("2026-12-29")
        func error() -> HoldingOperationDraftError? {
            guard case .failure(let error) = draft.operation(of: Self.fund(), today: Self.today) else { return nil }
            return error
        }
        #expect(error() == .future)
        draft.date = try TestDay.local(Self.today)
        #expect(error() == .quantity)
        #expect(draft.problem(of: Self.fund(), today: Self.today)?.isMistake == false)
        draft.quantity = "0"
        #expect(error() == .quantity)
        draft.quantity = "1"
        #expect(error() == .amount)
        draft.basis = .unit
        #expect(error() == .price)
        draft.money = "x"
        #expect(draft.problem(of: Self.fund(), today: Self.today)?.isMistake == true)
        draft.money = "10"
        draft.fee = "-1"
        #expect(error() == .fee)
        draft.fee = ""
        #expect(error() == nil)
    }

    @Test("A sale of more than there was that day is refused, a purchase of the same day counted first")
    func short() throws {
        let holding = Self.fund([
            Self.view("a", Self.operation(.sell, "1.5", on: "2026-06-01")),
            Self.view("b", Self.operation(.buy, "4", on: "2026-12-01")),
        ])
        var draft = try Self.draft("2026-11-30")
        draft.kind = .sell
        draft.quantity = "0,6"
        draft.money = "50"
        guard case .failure(let refusal) = draft.operation(of: holding, today: Self.today) else {
            Issue.record("a sale of what is not there")
            return
        }
        #expect(refusal == .short("2026-11-30"))
        #expect(draft.problem(of: holding, today: Self.today)?.isMistake == true)
        draft.date = try TestDay.local("2026-12-01")
        #expect(draft.problem(of: holding, today: Self.today) == nil)
        // In the place of the first sale, not beside it.
        draft.date = try TestDay.local("2026-06-01")
        draft.quantity = "2"
        #expect(draft.problem(of: holding, replacing: holding.operations[0], today: Self.today) == nil)
        #expect(draft.problem(of: holding, today: Self.today) != nil)
    }

    @Test("An operation opened and saved untouched is the same one, its broker's name included")
    func roundTrip() throws {
        var kept = Self.operation(.buy, "0.123456789012", on: "2026-01-02", fee: 99)
        kept.money = .unit(price: "1234.5")
        kept.note = "PAC"
        kept.externalRef = "SCAL-1"
        let old = Self.view("a", kept)
        #expect(try HoldingOperationDraft(kept).operation(of: Self.fund([old]), replacing: old, today: Self.today).get() == kept)
    }

    @Test("What was held before is changed within what was sold since")
    func opening() throws {
        let holding = Self.fund([Self.view("a", Self.operation(.sell, "1.5", on: "2026-06-01"))])
        var draft = HoldingOpeningDraft(holding.details)
        #expect(try draft.patch(of: holding).get() == HoldingPatch())
        draft.quantity = ""
        #expect(draft.patch(of: holding) == .failure(.short("2026-06-01")))
        draft.quantity = "1,5"
        draft.invested = ""
        #expect(try draft.patch(of: holding).get() == HoldingPatch(quantity: "1.5", invested: .some(nil)))
        draft.invested = "x"
        #expect(draft.patch(of: holding) == .failure(.invested))
    }

    @Test("With operations the sheet of the investment shows what they come to, and leaves the totals typed alone")
    func derived() throws {
        var holding = Self.fund([Self.view("a", Self.operation(.buy, "4", on: "2026-06-01"))])
        holding.quantity = "6"
        holding.invested = 30_000
        var draft = HoldingDraft(holding: holding)
        #expect(draft.isDerived && draft.quantity == "6" && draft.invested == "300,00")
        draft.name = "All World"
        draft.owners = OwnersDraft(person: "matteo")
        let patch = try draft.patch(of: holding).get()
        #expect(patch.name == "All World")
        #expect(patch.quantity == nil && patch.invested == nil)
        #expect(!HoldingDraft(holding: Self.fund()).isDerived)
    }

    // MARK: - The plan

    @Test("A new plan starts today, so nothing of the past waits; an earlier start says how much would")
    func plan() throws {
        var draft = HoldingPlanDraft(today: Self.today)
        #expect(draft.problem()?.isMistake == false)
        draft.amount = "100"
        #expect(draft.day == 28)
        #expect(draft.backlog(of: Self.fund(), today: Self.today) == 1)
        draft.day = 5
        #expect(draft.backlog(of: Self.fund(), today: Self.today) == 0)
        draft.start = "2026-09-01"
        #expect(draft.backlog(of: Self.fund(), today: Self.today) == 4)
        // A month recorded, on whatever day, and one skipped wait no more.
        let decided = Self.fund(
            [Self.view("a", Self.operation(.buy, "1", on: "2026-10-07"), plan: "2026-10-07")], skipped: ["2026-11-01"]
        )
        #expect(draft.backlog(of: decided, today: Self.today) == 2)
        draft.day = 0
        #expect(draft.plan() == .failure(.day))
        draft.day = 5
        draft.hasEnd = true
        draft.end = "2026-08-01"
        #expect(draft.plan() == .failure(.end))
        draft.end = "2026-10-31"
        #expect(try draft.plan().get() == HoldingPlan(amount: 10_000, day: 5, startDate: "2026-09-01", endDate: "2026-10-31"))
        draft.amount = "0"
        #expect(draft.problem()?.isMistake == true)

        // A change leaves a paused plan paused.
        let paused = HoldingPlan(amount: 5_000, day: 31, startDate: "2026-01-01", pausedFrom: "2026-03-15")
        #expect(try HoldingPlanDraft(paused).plan().get() == paused)
        #expect(paused.undecided(on: Self.fund(), from: "2026-02-01").prefix(2) == ["2026-02-28", "2026-03-31"])
    }

    // MARK: - The review

    /// Answers with the closes it is given, or not at all, and keeps what it
    /// was asked.
    private actor Closes: PriceSource {
        private(set) var asked: [String] = []
        let closes: [DatedPrice]?

        init(_ closes: [DatedPrice]?) { self.closes = closes }

        func search(_ words: String) async throws -> [PriceCandidate] { [] }
        func prices(of ids: [String], today: NaiveDate) async throws -> PriceAnswer { PriceAnswer() }
        func closes(of id: String, from first: NaiveDate, through last: NaiveDate, today: NaiveDate) async throws -> [DatedPrice] {
            asked.append("\(id) \(first) \(last)")
            guard let closes else { throw ServerError.priceService(status: 429) }
            return closes
        }
    }

    private static func review(_ due: [NaiveDate], of holding: HoldingView) -> InstallmentReview {
        let plan = HoldingPlan(amount: 10_000, day: 25, startDate: due[0])
        return InstallmentReview(holding, HoldingInstallments(holdingId: holding.id, plan: plan, due: due, next: nil))
    }

    @Test("Each installment gets what its amount bought at the price of its day, or of the next with one")
    func estimates() async throws {
        let source = Closes([
            DatedPrice(price: "95", date: "2026-10-26"), DatedPrice(price: "96", date: "2026-11-25"),
            DatedPrice(price: "97", date: "2026-11-26"),
        ])
        let review = Self.review(["2026-10-25", "2026-11-25", "2026-12-25"], of: Self.fund())
        #expect(review.problem?.isMistake == false)
        await review.look(on: [.yahoo: source], isAutomatic: true, today: Self.today)
        await review.look(on: [.yahoo: source], isAutomatic: true, today: Self.today)
        #expect(await source.asked == ["VWCE.DE 2026-10-25 2026-12-28"])
        // Cut, never rounded up: no more than was paid for.
        #expect(review.lines.map(\.quantity) == ["1,052631", "1,041666", ""])
        #expect(review.lines.map(\.isLater) == [true, false, false])
        #expect(Set(review.lines.map(\.priceNote)).count == 3)
        #expect(review.problem == DraftNote(HoldingOperationDraftError.quantity, isGuidance: true))

        // Another amount is another estimate; a quantity typed stays.
        review.lines[0].amount = "50"
        #expect(review.lines[0].quantity == "0,526315")
        review.lines[1].quantity = "1,04"
        review.lines[1].amount = "99,50"
        #expect(review.lines[1].quantity == "1,04")
        review.lines[2].isPicked = false
        #expect(review.problem == nil)
        let made = try review.operations().get()
        #expect(made.map(\.date) == ["2026-10-25", "2026-11-25"])
        #expect(made.map(\.operation) == [
            Self.operation(.buy, "0.526315", on: "2026-10-25", amount: 5_000),
            Self.operation(.buy, "1.04", on: "2026-11-25", amount: 9_950),
        ])
        review.lines[1].amount = "0"
        #expect(review.problem == DraftNote(HoldingOperationDraftError.amount, isGuidance: false))
        for index in review.lines.indices { review.lines[index].isPicked = false }
        #expect(review.problem?.isMistake == false)
    }

    @Test("Without a price the quantity is left to type, and the sheet says why")
    func noPrice() async {
        var notes: Set<String> = []
        let listed = Self.fund()
        for (holding, source) in [
            (Self.fund(listing: nil), Closes([])), (listed, Closes(nil)), (listed, Closes([])),
            (listed, Closes([DatedPrice(price: "95", date: "2026-12-28")])),
        ] {
            let review = Self.review(["2026-12-25"], of: holding)
            await review.look(on: [.yahoo: source], isAutomatic: true, today: Self.today)
            notes.insert(review.note)
        }
        #expect(notes.count == 4)
        // A coin has eight decimals, and a price too far on is not the day's.
        #expect(InstallmentReview.price(on: "2026-12-01", in: [DatedPrice(price: "1", date: "2026-12-09")]) == nil)
        let coin = Self.review(["2026-12-25"], of: Self.fund(kind: .crypto, listing: "bitcoin"))
        await coin.look(on: [.coinGecko: Closes([DatedPrice(price: "80000", date: "2026-12-25")])], isAutomatic: true, today: Self.today)
        #expect(coin.lines[0].quantity == "0,00125")
    }

    @Test("With automatic prices off nothing is asked for, until the user asks, once")
    func automaticPricesOff() async {
        let source = Closes([DatedPrice(price: "100", date: "2026-12-25")])
        let review = Self.review(["2026-12-25"], of: Self.fund())
        #expect(review.askHint == nil)
        await review.look(on: [.yahoo: source], isAutomatic: false, today: Self.today)
        await review.look(on: [.yahoo: source], isAutomatic: false, today: Self.today)
        #expect(await source.asked.isEmpty)
        #expect(review.lookup == .off)
        #expect(review.lines[0].quantity.isEmpty)
        #expect(review.problem?.isMistake == false)
        #expect(review.askHint?.contains("query1.finance.yahoo.com") == true)

        let off = review.note
        await review.look(on: [.yahoo: source], isAutomatic: false, isAsked: true, today: Self.today)
        await review.look(on: [.yahoo: source], isAutomatic: false, isAsked: true, today: Self.today)
        #expect(await source.asked.count == 1)
        #expect(review.lines[0].quantity == "1")
        #expect(review.askHint == nil && review.note != off)

        // The next review starts from the switch again.
        let next = Self.review(["2026-12-25"], of: Self.fund())
        await next.look(on: [.yahoo: source], isAutomatic: false, today: Self.today)
        #expect(await source.asked.count == 1)

        // A price typed by hand has nobody to ask.
        let typed = Self.review(["2026-12-25"], of: Self.fund(listing: nil))
        await typed.look(on: [.yahoo: source], isAutomatic: false, today: Self.today)
        #expect(typed.askHint == nil && typed.lookup == .none)
    }

    // MARK: - Words

    @Test("An operation, a plan and what waits read in one line each")
    func words() {
        var sale = Self.view("a", Self.operation(.sell, "1.5", on: "2026-06-01", fee: 100))
        sale.unitPrice = "66.666666666667"
        sale.realised = 1_900
        let detail = HoldingText.detail(sale)
        #expect(detail.contains("1,5") && detail.contains("66,6667") && detail.contains("+19,00 (+23,8%)"))
        #expect(HoldingText.opening(Self.fund().details).contains("200,00"))
        let plan = HoldingPlan(amount: 10_000, day: 5, startDate: "2026-01-01")
        var paused = plan
        paused.pausedFrom = "2026-06-01"
        let states = [(plan, "2027-01-05"), (plan, nil), (paused, nil)].map { plan, next in
            HoldingText.planState(HoldingInstallments(holdingId: "a", plan: plan, due: [], next: next))
        }
        #expect(Set(states).count == 3)
        #expect(plan.describe().contains("100,00"))

        let holding = Self.fund(plan: plan)
        let due = HoldingInstallments(holdingId: "fund", plan: plan, due: ["2026-11-05", "2026-12-05"], next: nil)
        let row = HoldingRow.rows([holding], person: nil, parts: [], installments: [due], today: Self.today)[0]
        #expect(row.hasPlan && row.due == 2)
        #expect(row.spoken.contains(SummaryText.todo(.dueInstallments(count: 2))))
    }

    @Test("The inspector keeps the loan or the investment picked while it is on screen, else the first loan, else the first investment")
    func selection() {
        func shown(_ picked: Uuid?, _ loans: [Uuid], _ holdings: [Uuid]) -> WealthSelection? {
            WealthSelection(picked: picked, loans: loans, holdings: holdings)
        }
        #expect(shown("h", ["a"], ["g", "h"]) == .holding("h"))
        #expect(shown("b", ["a", "b"], ["h"]) == .loan("b"))
        #expect(shown("gone", ["a"], ["h"]) == .loan("a"))
        #expect(shown(nil, [], ["g", "h"]) == .holding("g"))
        #expect(shown(nil, [], []) == nil)
        #expect(shown("h", ["a"], ["h"])?.holdingId == "h" && shown("h", ["a"], ["h"])?.loanId == nil)
    }

    @Test("A sheet closes when what it is about goes")
    func sheets() {
        let holding = Self.fund([Self.view("a", Self.operation(.buy, "1", on: "2026-06-01"))])
        var archived = holding
        archived.archived = true
        #expect(HoldingSheetRequest.operation("fund", "a").stands(in: [holding]))
        #expect(HoldingSheetRequest.operation("fund", nil).stands(in: [holding]))
        #expect(!HoldingSheetRequest.operation("fund", "b").stands(in: [holding]))
        #expect(!HoldingSheetRequest.plan("fund").stands(in: [archived]))
        #expect(!HoldingSheetRequest.opening("other").stands(in: [holding]))
        #expect(!HoldingSheetRequest.installments("fund").stands(in: [holding]))
    }
}
