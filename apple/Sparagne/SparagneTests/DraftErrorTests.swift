import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// What a sheet's footer says of a draft's error (`DraftNote`): guidance on
/// a field still empty, a mistake on one that holds something wrong.
struct DraftErrorTests {
    @Test("A loan field still empty is guidance; the same field typed wrong is a mistake")
    func loanFields() throws {
        var draft = LoanDraft()
        draft.principal = "1.000"
        draft.duration = "10"
        draft.rate = " "
        guard case .failure(let blank) = draft.terms() else {
            Issue.record("a loan without a rate has no terms")
            return
        }
        #expect(blank.faultyField == .rate)
        #expect(draft.note(on: blank)?.text == LoanText.rateMissing)
        #expect(draft.note(on: blank)?.isMistake == false)

        draft.rate = "abc"
        guard case .failure(let wrong) = draft.terms() else {
            Issue.record("a rate that does not read has no terms")
            return
        }
        #expect(draft.note(on: wrong)?.isMistake == true)
    }

    @Test("A loan event's empty amount is guidance, its date never is; an error without words says nothing")
    func loanEventFields() {
        var draft = LoanEventDraft()
        let missing = LoanDraftError(field: .amount, message: "amount")
        #expect(draft.note(on: missing)?.isMistake == false)
        draft.amount = "0"
        #expect(draft.note(on: missing)?.isMistake == true)
        #expect(draft.note(on: LoanDraftError(field: .date, message: "date"))?.isMistake == true)
        #expect(draft.note(on: LoanDraftError(field: .amount, message: "")) == nil)
    }

    @Test("A home asks for its name and price before it calls the price or the shares wrong")
    func home() {
        var draft = AssetDraft(today: Date(), owner: "matteo")
        draft.name = " "
        #expect(draft.problem()?.text == AssetDraftError.name.message)
        #expect(draft.problem()?.isMistake == false)

        draft.name = "Casa"
        #expect(draft.problem() == DraftNote(String(localized: "Type the deed price")))
        draft.value = "0"
        #expect(draft.problem()?.text == AssetDraftError.value.message)
        #expect(draft.problem()?.isMistake == true)

        draft.value = "250.000"
        #expect(draft.problem() == nil)
        draft.owners.rows[0].percent = "90"
        #expect(draft.problem()?.text == OwnersDraftError.sum.message)
        #expect(draft.problem()?.isMistake == true)
    }

    @Test("A move only incomplete is guided; anything else that stops it is a mistake, on its line")
    func move() {
        func problem(_ blocker: MoveCheck.Blocker) -> MoveProblem {
            MoveProblem(blocker: blocker, side: .flow, name: "Vacanze")
        }
        #expect(problem(.noLines).isGuidance)
        #expect(problem(.noLines).faultyField == nil)
        #expect(problem(.line(targetId: "a", issue: .empty)).isGuidance)
        #expect(problem(.line(targetId: "a", issue: .empty)).message.contains("Vacanze"))
        #expect(!problem(.line(targetId: "a", issue: .notAnAmount)).isGuidance)
        #expect(problem(.line(targetId: "a", issue: .notAnAmount)).faultyField == "a")
        #expect(!problem(.sourceShort(shortfall: 1)).isGuidance)
        #expect(!problem(.sourceGone).isGuidance)
    }

    @Test("A move's problem names the flow of the line that stops it")
    func moveNames() {
        let flow = TestFlow.make("Vacanze", id: "vacanze", balance: 0)
        let source = TestFlow.make("Affitto", id: "affitto", balance: 10_000)
        var draft = MoveDraft(sourceId: "affitto", day: "2026-10-11")
        draft.add("vacanze")
        let targets = [flow, source].map(MoveTarget.init)
        #expect(draft.check(targets: targets, currency: .eur).problem(side: .flow)?.name == "Vacanze")
        draft.setAmount("10", for: "vacanze")
        #expect(draft.check(targets: targets, currency: .eur).problem(side: .flow) == nil)
    }

    @Test("A cell's error is reported as the error under it, any other as itself")
    func reported() {
        let refused = DomainError.InvalidCommand(message: "no")
        let cell: Error = EnvelopeDraftError(field: .cap, underlying: refused)
        #expect(cell.reported as? DomainError == refused)
        #expect((refused as Error).reported as? DomainError == refused)
        #expect(EnvelopeDraftError(field: .cap, underlying: refused).faultyField == .cap)
        #expect(!EnvelopeDraftError(field: .cap, underlying: refused).message.isEmpty)
    }
}
