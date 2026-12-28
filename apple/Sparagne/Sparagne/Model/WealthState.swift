import SparagneCore

/// A command of an undo step, named by first ids (`RenamedIds`).
nonisolated struct UndoableWrite: Equatable, Sendable {
    let command: Command
    /// The id of the row the command makes, the command's own; `nil` when it
    /// makes none.
    let makes: Uuid?

    init(_ command: Command, id: Uuid? = nil) {
        self.command = command
        switch command {
        case .createLoan, .createAsset, .createHolding, .addHoldingOperation, .addLoanEvent, .createRecurring, .expense:
            makes = id
        default: makes = nil
        }
    }

    /// The same write once undone: a template, an investment, an operation of
    /// one or an expense is still there, archived or deleted, and comes back as the row it was.
    var again: UndoableWrite {
        switch (command, makes) {
        case (.createRecurring, let id?): UndoableWrite(.restoreRecurring(recurringId: id))
        case (.createHolding, let id?): UndoableWrite(.restoreHolding(holdingId: id))
        case (.addHoldingOperation(let holding, _, _), let id?):
            UndoableWrite(.restoreHoldingOperation(holdingId: holding, operationId: id))
        case (.expense, let id?): UndoableWrite(.restoreTransaction(transactionId: id))
        default: self
        }
    }
}

nonisolated extension Command {
    /// The command with every loan, loan event and home it names under `id`.
    /// The other ids never change (`UndoableWrite.again`).
    func naming(_ id: (Uuid) -> Uuid) -> Command {
        switch self {
        case .updateLoan(let loan, let patch): .updateLoan(loanId: id(loan), patch: patch)
        case .archiveLoan(let loan): .archiveLoan(loanId: id(loan))
        case .restoreLoan(let loan): .restoreLoan(loanId: id(loan))
        case .deleteLoan(let loan): .deleteLoan(loanId: id(loan))
        case .addLoanEvent(let loan, let event): .addLoanEvent(loanId: id(loan), event: event)
        case .removeLoanEvent(let loan, let event): .removeLoanEvent(loanId: id(loan), eventId: id(event))
        case .setLoanPayers(let loan, let payers): .setLoanPayers(loanId: id(loan), payers: payers)
        case .setLoanOwners(let loan, let owners): .setLoanOwners(loanId: id(loan), owners: owners)
        case .clearLoanOwners(let loan): .clearLoanOwners(loanId: id(loan))
        case .setLoanAsset(let loan, let asset): .setLoanAsset(loanId: id(loan), assetId: asset.map(id))
        case .updateAsset(let asset, let patch): .updateAsset(assetId: id(asset), patch: patch)
        case .archiveAsset(let asset): .archiveAsset(assetId: id(asset))
        case .restoreAsset(let asset): .restoreAsset(assetId: id(asset))
        case .deleteAsset(let asset): .deleteAsset(assetId: id(asset))
        default: self
        }
    }
}

nonisolated extension LoanView {
    /// The loan with itself, its home and its events under `id`.
    func naming(_ id: (Uuid) -> Uuid) -> LoanView {
        var view = self
        view.id = id(view.id)
        view.assetId = view.assetId.map(id)
        view.events = view.events.map { LoanEventView(id: id($0.id), event: $0.event) }
        return view
    }
}

nonisolated extension AssetView {
    /// The home under `id`.
    func naming(_ id: (Uuid) -> Uuid) -> AssetView {
        var view = self
        view.id = id(view.id)
        return view
    }
}

/// The loans, homes, investments and payer templates one write of the Patrimonio tab touches, by id.
nonisolated struct WealthIds: Equatable, Sendable {
    private(set) var loans: Set<Uuid> = []
    private(set) var assets: Set<Uuid> = []
    private(set) var templates: Set<Uuid> = []
    private(set) var holdings: Set<Uuid> = []
    /// The investments whose price the write sets. One can come by itself
    /// too, and stands in the way of no other step.
    private(set) var priced: Set<Uuid> = []
    /// The expenses recorded with an early repayment.
    private(set) var expenses: Set<Uuid> = []
    /// Whether an installment recorded since stands in the undo's way: it
    /// was worked out on a loan, a template or an event the undo takes away
    /// or brings back.
    private var mindsRuns = false

    var all: Set<Uuid> { loans.union(assets).union(templates).union(expenses).union(holdings) }
    var templatesWithRuns: Set<Uuid> { mindsRuns ? templates : [] }

    /// What `writes` name and make, and what the loans among them hold in
    /// `loans` before the write: the home each is on and who pays it.
    init(_ writes: [UndoableWrite], loans saved: [LoanView]) {
        for write in writes {
            switch write.command {
            case .createLoan:
                if let id = write.makes { loans.insert(id) }
                mindsRuns = true
            case .createRecurring:
                if let id = write.makes { templates.insert(id) }
                mindsRuns = true
            case .createAsset:
                if let id = write.makes { assets.insert(id) }
            case .createHolding:
                if let id = write.makes { holdings.insert(id) }
            case .expense:
                if let id = write.makes { expenses.insert(id) }
            case .addLoanEvent(let id, _), .removeLoanEvent(let id, _):
                loans.insert(id)
                mindsRuns = true
            case .updateLoan(let id, _), .archiveLoan(let id), .restoreLoan(let id), .setLoanOwners(let id, _):
                loans.insert(id)
            case .setLoanPayers(let id, let payers):
                loans.insert(id)
                templates.formUnion(payers.map(\.recurringId))
            case .setLoanAsset(let id, let assetId):
                loans.insert(id)
                if let assetId { assets.insert(assetId) }
            case .updateAsset(let id, _), .archiveAsset(let id), .restoreAsset(let id):
                assets.insert(id)
            case .updateRecurring(let id, _):
                templates.insert(id)
            case .updateHolding(let id, _), .archiveHolding(let id), .restoreHolding(let id), .deleteHolding(let id),
                 .addHoldingOperation(let id, _, _), .updateHoldingOperation(let id, _, _),
                 .removeHoldingOperation(let id, _), .restoreHoldingOperation(let id, _),
                 .setHoldingPlan(let id, _), .skipHoldingInstallment(let id, _), .reopenHoldingInstallment(let id, _):
                holdings.insert(id)
            case .setHoldingPrice(let id, _), .removeHoldingPrice(let id, _):
                holdings.insert(id)
                priced.insert(id)
            default:
                break
            }
        }
        for loan in saved where loans.contains(loan.id) {
            templates.formUnion(loan.payers.map(\.recurringId))
            if let assetId = loan.assetId { assets.insert(assetId) }
        }
    }
}

/// What the core holds of those at one moment: the values an undo puts back, and what must still be there for it to run.
nonisolated struct WealthState: Equatable, Sendable {
    /// What a loan sets on its payers' templates. The rest of a template is
    /// the user's, and changing it stands in nobody's way.
    struct Template: Equatable, Sendable {
        let amount: Int64
        let schedule: Schedule
        let enabled: Bool
        let archived: Bool
    }

    let loans: [Uuid: LoanView]
    let assets: [Uuid: AssetView]
    let templates: [Uuid: Template]
    /// Without the price, unless the write sets it. A deleted one is not here.
    let holdings: [Uuid: HoldingView]
    /// The periods decided on `WealthIds.templatesWithRuns`.
    let runs: [Uuid: [RecurringRunView]]

    init(
        _ ids: WealthIds,
        loans: [LoanView],
        assets: [AssetView],
        templates: [RecurringView],
        runs: [Uuid: [RecurringRunView]] = [:],
        holdings: [HoldingView] = []
    ) {
        self.runs = runs
        self.loans = Dictionary(
            loans.filter { ids.loans.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.assets = Dictionary(
            assets.filter { ids.assets.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.holdings = Dictionary(
            holdings.filter { ids.holdings.contains($0.id) }.map { holding in
                var held = holding
                if !ids.priced.contains(holding.id) {
                    held.price = nil
                    held.value = nil
                }
                return (holding.id, held)
            },
            uniquingKeysWith: { first, _ in first }
        )
        self.templates = Dictionary(
            templates.filter { ids.templates.contains($0.id) }.map {
                ($0.id, Template(amount: $0.amount, schedule: $0.schedule, enabled: $0.enabled, archived: $0.archived))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The writes that take `writes`, about to be applied on this state, back
    /// to it: the inverse of each with the value it finds here, last one
    /// first. `nil` when one has no exact inverse, and the write is then not
    /// undoable: payers or a home archived since, which the core links no
    /// more, or owners hidden by those of the loan's home.
    func inverse(of writes: [UndoableWrite]) -> [UndoableWrite]? {
        let made = Set(writes.compactMap(\.makes))
        var undo: [UndoableWrite] = []
        for write in writes.reversed() {
            guard let back = inverse(of: write, made: made) else { return nil }
            undo += back
        }
        return undo.isEmpty ? nil : undo
    }

    /// `made` are the rows the same batch makes: what it then sets on them
    /// goes with them.
    private func inverse(of write: UndoableWrite, made: Set<Uuid>) -> [UndoableWrite]? {
        switch write.command {
        case .createLoan(_, _, _, nil):
            return write.makes.map { [UndoableWrite(.deleteLoan(loanId: $0))] }
        case .createAsset:
            return write.makes.map { [UndoableWrite(.deleteAsset(assetId: $0))] }
        case .createHolding:
            return write.makes.map { [UndoableWrite(.deleteHolding(holdingId: $0))] }
        case .addHoldingOperation(let holding, _, _):
            return write.makes.map { [UndoableWrite(.removeHoldingOperation(holdingId: holding, operationId: $0))] }
        case .createRecurring:
            return write.makes.map { [UndoableWrite(.archiveRecurring(recurringId: $0))] }
        case .expense:
            return write.makes.map { [UndoableWrite(.voidTransaction(transactionId: $0))] }
        case .addLoanEvent(let loan, _):
            return write.makes.map { [UndoableWrite(.removeLoanEvent(loanId: loan, eventId: $0))] }
        case .removeLoanEvent(let loan, let event):
            return loans[loan].flatMap { Self.puttingBack(event, on: $0) }
        case .setLoanPayers(let id, _) where made.contains(id):
            // The core deletes no loan somebody still pays.
            return [UndoableWrite(.setLoanPayers(loanId: id, payers: []))]
        case .setLoanAsset(let id, _) where made.contains(id),
             .setLoanOwners(let id, _) where made.contains(id),
             .setHoldingPrice(let id, _) where made.contains(id),
             .updateRecurring(let id, _) where made.contains(id):
            return []
        default:
            return inverse(of: write.command).map { [UndoableWrite($0)] }
        }
    }

    /// The writes that put the event with `eventId` back on `loan`. The
    /// schedule orders the events of one installment by id, and a new one
    /// comes last: the events added after it are written again behind it.
    private static func puttingBack(_ eventId: Uuid, on loan: LoanView) -> [UndoableWrite]? {
        guard loan.events.contains(where: { $0.id == eventId }) else { return nil }
        let back = loan.events.filter { $0.id >= eventId }.sorted { $0.id < $1.id }
        return back.dropFirst().map { UndoableWrite(.removeLoanEvent(loanId: loan.id, eventId: $0.id)) }
            + back.map { UndoableWrite(.addLoanEvent(loanId: loan.id, event: $0.event), id: $0.id) }
    }

    private func inverse(of command: Command) -> Command? {
        switch command {
        case .updateLoan(let id, let patch):
            return loans[id].map { .updateLoan(loanId: id, patch: Self.inverse(of: patch, from: $0)) }
        case .archiveLoan(let id):
            return .restoreLoan(loanId: id)
        case .restoreLoan(let id):
            return .archiveLoan(loanId: id)
        case .setLoanAsset(let id, _):
            guard let loan = loans[id] else { return nil }
            // The core puts no loan on an archived home.
            if let home = loan.assetId, assets[home]?.archived != false { return nil }
            return .setLoanAsset(loanId: id, assetId: loan.assetId)
        case .setLoanOwners(let id, _):
            // On a home the owners shown are the home's: they do not say
            // what the loan had of its own.
            guard let loan = loans[id], loan.assetId == nil else { return nil }
            guard loan.ownersSet else { return .clearLoanOwners(loanId: id) }
            return .setLoanOwners(loanId: id, owners: loan.owners)
        case .setLoanPayers(let id, let payers):
            guard let loan = loans[id] else { return nil }
            // An archived template cannot be linked again once let go.
            let kept = Set(payers.map(\.recurringId))
            guard loan.payers.allSatisfy({ kept.contains($0.recurringId) || templates[$0.recurringId]?.archived == false }) else {
                return nil
            }
            return .setLoanPayers(loanId: id, payers: loan.payers)
        case .updateAsset(let id, let patch):
            return assets[id].map { .updateAsset(assetId: id, patch: Self.inverse(of: patch, from: $0)) }
        case .archiveAsset(let id):
            return .restoreAsset(assetId: id)
        case .restoreAsset(let id):
            return .archiveAsset(assetId: id)
        case .updateHolding(let id, let patch):
            return holdings[id].map { .updateHolding(holdingId: id, patch: Self.inverse(of: patch, from: $0)) }
        case .archiveHolding(let id):
            return .restoreHolding(holdingId: id)
        case .restoreHolding(let id):
            return .archiveHolding(holdingId: id)
        case .deleteHolding(let id):
            return .restoreHolding(holdingId: id)
        case .setHoldingPrice(let id, let price):
            guard let held = holdings[id]?.price else { return .removeHoldingPrice(holdingId: id, date: price.date) }
            // A day before the last one may have a price this cannot see.
            guard held.date <= price.date else { return nil }
            return held.date == price.date
                ? .setHoldingPrice(holdingId: id, price: held)
                : .removeHoldingPrice(holdingId: id, date: price.date)
        case .updateHoldingOperation(let id, let operationId, _):
            return holdings[id]?.operations.first { $0.id == operationId }.map {
                .updateHoldingOperation(holdingId: id, operationId: operationId, operation: $0.operation)
            }
        case .removeHoldingOperation(let id, let operationId):
            return .restoreHoldingOperation(holdingId: id, operationId: operationId)
        case .restoreHoldingOperation(let id, let operationId):
            return .removeHoldingOperation(holdingId: id, operationId: operationId)
        case .setHoldingPlan(let id, _):
            return holdings[id].map { .setHoldingPlan(holdingId: id, plan: $0.plan) }
        case .skipHoldingInstallment(let id, let date):
            return .reopenHoldingInstallment(holdingId: id, date: date)
        case .reopenHoldingInstallment(let id, let date):
            return .skipHoldingInstallment(holdingId: id, date: date)
        case .updateRecurring(let id, let patch):
            return templates[id].flatMap { Self.inverse(of: patch, from: $0) }
                .map { .updateRecurring(recurringId: id, patch: $0) }
        default:
            return nil
        }
    }

    private static func inverse(of patch: LoanPatch, from loan: LoanView) -> LoanPatch {
        var inverse = LoanPatch()
        if patch.name != nil { inverse.name = loan.name }
        if patch.note != nil { inverse.note = loan.note ?? "" }
        if patch.principal != nil { inverse.principal = loan.terms.principal }
        if patch.annualRatePpm != nil { inverse.annualRatePpm = loan.terms.annualRatePpm }
        if patch.months != nil { inverse.months = loan.terms.months }
        if patch.firstDue != nil { inverse.firstDue = loan.terms.firstDue }
        if patch.installment != nil { inverse.installment = loan.terms.installment }
        if patch.upfrontFees != nil { inverse.upfrontFees = loan.terms.upfrontFees }
        if patch.installmentFee != nil { inverse.installmentFee = loan.terms.installmentFee }
        return inverse
    }

    private static func inverse(of patch: AssetPatch, from asset: AssetView) -> AssetPatch {
        var inverse = AssetPatch()
        if patch.name != nil { inverse.name = asset.name }
        if patch.note != nil { inverse.note = asset.note ?? "" }
        if patch.value != nil { inverse.value = asset.value }
        if patch.acquiredOn != nil { inverse.acquiredOn = asset.acquiredOn }
        if patch.owners != nil { inverse.owners = asset.owners }
        return inverse
    }

    private static func inverse(of patch: HoldingPatch, from holding: HoldingView) -> HoldingPatch {
        let details = holding.details
        var inverse = HoldingPatch()
        if patch.holdingKind != nil { inverse.holdingKind = details.holdingKind }
        if patch.name != nil { inverse.name = details.name }
        if patch.isin != nil { inverse.isin = details.isin ?? "" }
        if patch.symbol != nil { inverse.symbol = details.symbol ?? "" }
        if patch.coinId != nil { inverse.coinId = details.coinId ?? "" }
        if patch.quantity != nil { inverse.quantity = details.quantity }
        if patch.invested != nil { inverse.invested = .some(details.invested) }
        if patch.note != nil { inverse.note = details.note ?? "" }
        if patch.owners != nil { inverse.owners = holding.owners }
        return inverse
    }

    /// `nil` for a patch of anything but what a loan sets.
    private static func inverse(of patch: RecurringPatch, from template: Template) -> RecurringPatch? {
        let driven = RecurringPatch(amount: patch.amount, schedule: patch.schedule, enabled: patch.enabled)
        guard patch == driven else { return nil }
        var inverse = RecurringPatch()
        if patch.amount != nil { inverse.amount = template.amount }
        if patch.schedule != nil { inverse.schedule = template.schedule }
        if patch.enabled != nil { inverse.enabled = template.enabled }
        return inverse
    }
}
