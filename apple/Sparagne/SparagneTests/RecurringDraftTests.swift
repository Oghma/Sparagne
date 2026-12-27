import Foundation
import SparagneCore
import Testing

@testable import Sparagne

/// The inspector's fields (`RecurringDraft`): what a new template is
/// created with, and what an edit sends.
struct RecurringDraftTests {
    private static let wallet: Uuid = "wallet-conto"
    private static let otherWallet: Uuid = "wallet-contanti"
    private static let flow: Uuid = "flow-casa"
    private static let otherFlow: Uuid = "flow-cash"

    /// "mutuo": 780,00 a month on the 1st, from 1 Nov 2025, from Conto into
    /// Casa.
    private static let rent = RecurringFixture.template(
        "rent",
        amount: 78_000,
        walletId: wallet,
        flowId: flow,
        category: "Casa",
        note: "mutuo",
        schedule: RecurringFixture.schedule(.monthly(day: 1), from: "2025-11-01")
    )

    /// No wallet, no envelope.
    private static let netflix = RecurringFixture.template(
        "netflix",
        amount: 1_299,
        category: "Abbonamenti",
        note: "Netflix",
        schedule: RecurringFixture.schedule(.monthly(day: 12), from: "2026-01-12")
    )

    private func patch(_ edit: (inout RecurringDraft) -> Void, of template: RecurringView = rent) -> RecurringPatch {
        var draft = RecurringDraft(template: template)
        edit(&draft)
        return draft.patch(against: template, currency: .eur)
    }

    // MARK: - Unchanged

    @Test("An untouched draft sends nothing and has nothing to save")
    func unchanged() {
        let draft = RecurringDraft(template: Self.rent)
        #expect(draft.patch(against: Self.rent, currency: .eur).isEmpty)
        #expect(!draft.isDirty(against: Self.rent, currency: .eur))
        #expect(draft.isValid(currency: .eur))
        #expect(draft.schedule == Self.rent.schedule)
        #expect(draft.amountText == "780,00")
    }

    @Test("A duplicate keeps the fields, runs, and starts today")
    func duplicate() {
        let draft = RecurringDraft(duplicating: Self.rent, today: "2026-10-08")
        #expect(draft.amountText == "780,00")
        #expect(draft.walletId == Self.wallet)
        #expect(draft.flowId == Self.flow)
        #expect(draft.category == "Casa")
        #expect(draft.note == "mutuo")
        #expect(draft.schedule == RecurringFixture.schedule(.monthly(day: 1), from: "2026-10-08"))
        #expect(draft.isValid(currency: .eur))
    }

    @Test("A duplicate of a paused template with an end date behind today has none")
    func duplicateDropsAPastEnd() {
        let old = RecurringFixture.template(
            schedule: RecurringFixture.schedule(.weekly(weekday: 3), from: "2025-01-01", until: "2025-06-01"),
            enabled: false
        )
        let draft = RecurringDraft(duplicating: old, today: "2026-10-08")
        #expect(draft.enabled)
        #expect(draft.schedule == RecurringFixture.schedule(.weekly(weekday: 3), from: "2026-10-08"))
        let ahead = RecurringFixture.template(
            schedule: RecurringFixture.schedule(.daily, from: "2025-01-01", until: "2027-01-01")
        )
        #expect(RecurringDraft(duplicating: ahead, today: "2026-10-08").schedule.endDate == "2027-01-01")
    }

    @Test("Spaces around the category and the note change nothing")
    func whitespaceIsNotAChange() {
        #expect(patch { $0.category = " Casa "; $0.note = "mutuo " }.isEmpty)
    }

    // MARK: - One field at a time

    @Test("The amount alone")
    func amount() {
        #expect(patch { $0.amountText = "800" } == RecurringPatch(amount: 80_000))
        #expect(patch { $0.amountText = "780.00" }.isEmpty)
    }

    @Test("The wallet alone")
    func wallet() {
        #expect(patch { $0.setWallet(Self.otherWallet, template: Self.rent, wallets: 2) } == RecurringPatch(walletId: Self.otherWallet))
    }

    @Test("The envelope alone")
    func envelope() {
        #expect(patch { $0.setFlow(Self.otherFlow, template: Self.rent) } == RecurringPatch(flowId: Self.otherFlow))
    }

    @Test("The category alone, and cleared")
    func category() {
        #expect(patch { $0.category = "Mutuo" } == RecurringPatch(category: "Mutuo"))
        #expect(patch { $0.category = "" } == RecurringPatch(category: ""))
    }

    @Test("The note alone, and cleared")
    func note() {
        #expect(patch { $0.note = "mutuo casa" } == RecurringPatch(note: "mutuo casa"))
        #expect(patch { $0.note = "  " } == RecurringPatch(note: ""))
    }

    @Test("The schedule goes whole, whichever part of it changed")
    func schedule() {
        let day = patch { $0.when.monthDay = 5 }
        #expect(day == RecurringPatch(schedule: RecurringFixture.schedule(.monthly(day: 5), from: "2025-11-01")))

        let interval = patch { $0.when.interval = 2 }
        #expect(interval == RecurringPatch(schedule: RecurringFixture.schedule(.monthly(day: 1), every: 2, from: "2025-11-01")))

        let start = patch { $0.when.startDate = "2026-01-01" }
        #expect(start == RecurringPatch(schedule: RecurringFixture.schedule(.monthly(day: 1), from: "2026-01-01")))

        let end = patch {
            $0.when.hasEndDate = true
            $0.when.shownEndDate = "2045-10-01"
        }
        #expect(end == RecurringPatch(
            schedule: RecurringFixture.schedule(.monthly(day: 1), from: "2025-11-01", until: "2045-10-01")
        ))

        let cadence = patch { $0.when.cadence = .weekly; $0.when.weekday = 3 }
        #expect(cadence == RecurringPatch(schedule: RecurringFixture.schedule(.weekly(weekday: 3), from: "2025-11-01")))
    }

    @Test("Enabled alone")
    func enabled() {
        #expect(patch { $0.enabled = false } == RecurringPatch(enabled: false))
    }

    @Test("Several fields together, each once")
    func several() {
        let several = patch {
            $0.amountText = "790"
            $0.note = "mutuo BPER"
            $0.when.monthDay = 2
        }
        #expect(several == RecurringPatch(
            amount: 79_000,
            note: "mutuo BPER",
            schedule: RecurringFixture.schedule(.monthly(day: 2), from: "2025-11-01")
        ))
    }

    // MARK: - What the patch cannot say

    @Test("The kind is never in the patch")
    func kindNeverSent() {
        var draft = RecurringDraft(template: Self.rent)
        draft.kind = .income
        #expect(draft.patch(against: Self.rent, currency: .eur).isEmpty)
        #expect(!draft.isDirty(against: Self.rent, currency: .eur))
    }

    @Test("A template with a wallet and an envelope cannot be set back to none")
    func noneIsRefused() {
        #expect(!RecurringDraft.mayClearWallet(Self.rent, wallets: 1))
        #expect(!RecurringDraft.mayClearFlow(Self.rent))

        var draft = RecurringDraft(template: Self.rent)
        draft.setWallet(nil, template: Self.rent, wallets: 1)
        draft.setFlow(nil, template: Self.rent)
        #expect(draft.walletId == Self.wallet)
        #expect(draft.flowId == Self.flow)

        // Even forced into the fields, none is not sent.
        draft.walletId = nil
        draft.flowId = nil
        #expect(draft.patch(against: Self.rent, currency: .eur).isEmpty)
    }

    @Test("In a one-wallet vault, a template without a wallet or an envelope may keep none, or get one")
    func noneIsKeptWhereItWas() {
        #expect(RecurringDraft.offersAnyWallet(wallets: 1))
        #expect(RecurringDraft.mayClearWallet(Self.netflix, wallets: 1))
        #expect(RecurringDraft.mayClearFlow(Self.netflix))
        #expect(RecurringDraft.mayClearWallet(nil, wallets: 1))
        #expect(RecurringDraft.mayClearWallet(nil, wallets: 0))

        var draft = RecurringDraft(template: Self.netflix)
        draft.setWallet(Self.wallet, template: Self.netflix, wallets: 1)
        #expect(draft.patch(against: Self.netflix, currency: .eur) == RecurringPatch(walletId: Self.wallet))
        draft.setWallet(nil, template: Self.netflix, wallets: 1)
        #expect(draft.patch(against: Self.netflix, currency: .eur).isEmpty)
    }

    @Test("With two wallets or more, any wallet is not on offer, for a new template or one that has none")
    func anyWalletGoneWithSeveral() {
        #expect(!RecurringDraft.offersAnyWallet(wallets: 2))
        #expect(!RecurringDraft.mayClearWallet(nil, wallets: 2))
        #expect(!RecurringDraft.mayClearWallet(Self.netflix, wallets: 3))

        // A wallet picked on a template that had none stays picked.
        var draft = RecurringDraft(template: Self.netflix)
        draft.setWallet(Self.wallet, template: Self.netflix, wallets: 2)
        draft.setWallet(nil, template: Self.netflix, wallets: 2)
        #expect(draft.walletId == Self.wallet)
        #expect(draft.patch(against: Self.netflix, currency: .eur) == RecurringPatch(walletId: Self.wallet))

        var new = RecurringDraft(today: "2026-10-07", walletId: Self.wallet)
        new.setWallet(nil, template: nil, wallets: 2)
        #expect(new.walletId == Self.wallet)
    }

    // MARK: - Validity

    @Test("An amount of zero, below zero, or not a number is not valid")
    func invalidAmounts() {
        for text in ["0", "0,00", "-5", "", "abc", "1,234"] {
            var draft = RecurringDraft(template: Self.rent)
            draft.amountText = text
            #expect(!draft.isValid(currency: .eur), "\(text)")
            // Left out of the patch, but still something to save or undo.
            #expect(draft.patch(against: Self.rent, currency: .eur).amount == nil)
            #expect(draft.isDirty(against: Self.rent, currency: .eur), "\(text)")
        }
    }

    @Test("An amount reads as the window writes it, with dots between thousands, or plain")
    func amountsAsShown() {
        let amounts: [(String, Int64)] = [
            ("2.448,53", 244_853), ("1.400", 140_000), ("4.250,00", 425_000), ("12,50", 1_250), ("12.50", 1_250),
        ]
        for (text, amount) in amounts {
            var draft = RecurringDraft(template: Self.rent)
            draft.amountText = text
            #expect(draft.isValid(currency: .eur), "\(text)")
            #expect(draft.patch(against: Self.rent, currency: .eur).amount == amount, "\(text)")
        }
    }

    /// Which schedules are refused, the end included, is
    /// `ScheduleDraftTests`: here, that a refused one keeps Salva off.
    @Test("A schedule the core would refuse makes the draft invalid")
    func invalidSchedules() {
        var draft = RecurringDraft(template: Self.rent)
        draft.when.interval = 0
        #expect(!draft.isValid(currency: .eur))
    }

    // MARK: - A new template

    @Test("A new template is a monthly expense from today, on today's day")
    func newTemplateDefaults() {
        let draft = RecurringDraft(today: "2026-10-07")
        #expect(draft.kind == .expense)
        #expect(draft.schedule == RecurringFixture.schedule(.monthly(day: 7), from: "2026-10-07"))
        #expect(draft.walletId == nil)
        #expect(draft.flowId == nil)
        #expect(draft.enabled)
        // No amount yet.
        #expect(!draft.isValid(currency: .eur))
        #expect(draft.creation(currency: .eur) == nil)
    }

    @Test("A new template lands on the vault's default wallet, and is created with it")
    func newTemplateOnTheDefaultWallet() {
        var draft = RecurringDraft(today: "2026-10-07", owner: "matteo", walletId: Self.otherWallet)
        #expect(draft.walletId == Self.otherWallet)
        draft.amountText = "12,99"
        #expect(draft.creation(currency: .eur)?.walletId == Self.otherWallet)
    }

    @Test("A duplicate of a template without a wallet takes the default one; one with a wallet keeps its own")
    func duplicateTakesTheDefaultWallet() {
        #expect(RecurringDraft(duplicating: Self.netflix, today: "2026-10-08", defaultWalletId: Self.wallet).walletId == Self.wallet)
        // A one-wallet vault's default is none, which is that wallet.
        #expect(RecurringDraft(duplicating: Self.netflix, today: "2026-10-08", defaultWalletId: nil).walletId == nil)
        #expect(RecurringDraft(duplicating: Self.rent, today: "2026-10-08", defaultWalletId: Self.otherWallet).walletId == Self.wallet)
    }

    @Test("The End field offers today, or a saved template's end or start, wherever the start moves")
    func endFieldStaysPut() {
        var draft = RecurringDraft(today: "2026-10-07")
        draft.when.startDate = "2026-11-01"
        #expect(draft.when.shownEndDate == "2026-10-07")
        draft.when.hasEndDate = true
        #expect(draft.schedule.endDate == "2026-10-07")

        var saved = RecurringDraft(template: Self.rent)
        saved.when.startDate = "2026-01-01"
        #expect(saved.when.shownEndDate == "2025-11-01")
    }

    @Test("Creating sends what was typed, blank category and note as none")
    func creation() {
        var draft = RecurringDraft(today: "2026-10-07")
        draft.kind = .income
        draft.amountText = "2400,00"
        draft.walletId = Self.wallet
        draft.note = " Stipendio "
        draft.when.monthDay = 27

        #expect(draft.creation(currency: .eur) == RecurringDraft.Creation(
            kind: .income,
            amount: 240_000,
            walletId: Self.wallet,
            flowId: nil,
            category: nil,
            note: "Stipendio",
            schedule: RecurringFixture.schedule(.monthly(day: 27), from: "2026-10-07"),
            owner: nil,
            toWalletId: nil
        ))
    }

    // MARK: - The owner

    @Test("A new template belongs to whoever the inspector starts it with, and says so when created")
    func ownerOnCreation() {
        var draft = RecurringDraft(today: "2026-10-07", owner: "matteo")
        draft.amountText = "780"
        #expect(draft.owner == "matteo")
        #expect(draft.creation(currency: .eur)?.owner == "matteo")

        draft.owner = "elisa"
        #expect(draft.creation(currency: .eur)?.owner == "elisa")

        // Blank is the core's own default, the author: nothing to send.
        draft.owner = " "
        #expect(draft.creation(currency: .eur)?.owner == nil)
    }

    @Test("An edit sends the owner only when it changed, and never a blank")
    func ownerInThePatch() {
        #expect(RecurringDraft(template: Self.rent).owner == "matteo")
        #expect(patch { $0.owner = "elisa" } == RecurringPatch(owner: "elisa"))
        #expect(patch { $0.owner = "matteo" }.isEmpty)
        #expect(patch { $0.owner = "" }.isEmpty)
        #expect(RecurringDraft(template: Self.rent).isDirty(against: Self.elisasRent, currency: .eur))
    }

    @Test("A duplicate keeps its template's owner, and creates the copy for them")
    func duplicateKeepsTheOwner() {
        let draft = RecurringDraft(duplicating: Self.elisasRent, today: "2026-10-08")
        #expect(draft.owner == "elisa")
        #expect(draft.creation(currency: .eur)?.owner == "elisa")
    }

    private static let elisasRent = {
        var template = rent
        template.owner = "elisa"
        return template
    }()

    // MARK: - Refunds and transfers

    private static let saving = RecurringFixture.template(
        "saving",
        kind: .transferWallet,
        amount: 20_000,
        walletId: wallet,
        category: nil,
        note: "risparmio",
        schedule: RecurringFixture.schedule(.monthly(day: 5), from: "2026-01-05"),
        toWalletId: otherWallet
    )

    @Test("A refund draft is valid and creates a refund template like an expense's")
    func refundCreation() throws {
        var draft = RecurringDraft(today: "2026-10-08", owner: "elisa", walletId: Self.wallet)
        draft.setKind(.refund)
        draft.amountText = "50,00"
        draft.flowId = Self.flow
        draft.category = "Casa"
        #expect(draft.isValid(currency: .eur))
        let creation = try #require(draft.creation(currency: .eur))
        #expect(creation.kind == .refund)
        #expect(creation.flowId == Self.flow)
        #expect(creation.category == "Casa")
        #expect(creation.owner == "elisa")
        #expect(creation.toWalletId == nil)
    }

    @Test("A transfer draft needs two different wallets, and creates with no envelope, category or owner")
    func transferCreation() throws {
        var draft = RecurringDraft(today: "2026-10-08", owner: "elisa", walletId: Self.wallet)
        draft.flowId = Self.flow
        draft.category = "Casa"
        draft.amountText = "200,00"
        draft.setKind(.transferWallet)
        #expect(draft.flowId == nil)
        #expect(draft.category.isEmpty)
        #expect(draft.owner.isEmpty)

        // No destination yet, then the source itself.
        #expect(!draft.isValid(currency: .eur))
        draft.toWalletId = Self.wallet
        #expect(!draft.isValid(currency: .eur))
        draft.toWalletId = Self.otherWallet
        #expect(draft.isValid(currency: .eur))
        // No source.
        draft.walletId = nil
        #expect(!draft.isValid(currency: .eur))
        draft.walletId = Self.wallet

        let creation = try #require(draft.creation(currency: .eur))
        #expect(creation.kind == .transferWallet)
        #expect(creation.walletId == Self.wallet)
        #expect(creation.toWalletId == Self.otherWallet)
        #expect(creation.flowId == nil)
        #expect(creation.category == nil)
        #expect(creation.owner == nil)
    }

    @Test("Leaving the transfer kind drops its destination")
    func leavingTransfer() {
        var draft = RecurringDraft(today: "2026-10-08", walletId: Self.wallet)
        draft.setKind(.transferWallet)
        draft.toWalletId = Self.otherWallet
        draft.setKind(.expense)
        #expect(draft.toWalletId == nil)
    }

    @Test("A saved transfer pre-fills its destination, and only a changed destination or wallet is patched")
    func transferPatch() {
        let draft = RecurringDraft(template: Self.saving)
        #expect(draft.toWalletId == Self.otherWallet)
        #expect(draft.isValid(currency: .eur))
        #expect(draft.patch(against: Self.saving, currency: .eur).isEmpty)

        let moved = patch({ $0.toWalletId = Self.wallet }, of: Self.saving)
        #expect(moved == RecurringPatch(toWalletId: Self.wallet))
        let bigger = patch({ $0.amountText = "250,00" }, of: Self.saving)
        #expect(bigger == RecurringPatch(amount: 25_000))
    }

    @Test("A transfer's patch never carries an envelope, a category or an owner")
    func transferPatchSkipsEntryFields() {
        let edited = patch({
            $0.flowId = Self.flow
            $0.category = "Casa"
            $0.owner = "bob"
            $0.note = "fondo"
        }, of: Self.saving)
        #expect(edited == RecurringPatch(note: "fondo"))
    }

    @Test("An entry template's patch never carries a destination")
    func entryPatchSkipsDestination() {
        let edited = patch({ $0.toWalletId = Self.otherWallet }, of: Self.rent)
        #expect(edited.isEmpty)
    }

    @Test("A transfer cannot be left without a wallet, an entry can in a one-wallet vault")
    func transferKeepsItsWallet() {
        #expect(!RecurringDraft.mayClearWallet(Self.saving, wallets: 1))
        #expect(RecurringDraft.mayClearWallet(Self.netflix, wallets: 1))
    }
}
