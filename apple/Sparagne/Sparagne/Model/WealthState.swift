import SparagneCore

/// The loans, homes and payer templates one write of the Patrimonio tab touches, by id.
nonisolated struct WealthIds: Equatable, Sendable {
    private(set) var loans: Set<Uuid> = []
    private(set) var assets: Set<Uuid> = []
    private(set) var templates: Set<Uuid> = []

    var all: Set<Uuid> { loans.union(assets).union(templates) }

    /// What `commands` name, and what the loans among them hold in `loans`
    /// before the write: the home each is on and who pays it.
    init(_ commands: [Command], loans saved: [LoanView]) {
        for command in commands {
            switch command {
            case .updateLoan(let id, _), .archiveLoan(let id), .restoreLoan(let id),
                 .addLoanEvent(let id, _), .removeLoanEvent(let id, _), .setLoanOwners(let id, _):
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

    init(_ ids: WealthIds, loans: [LoanView], assets: [AssetView], templates: [RecurringView]) {
        self.loans = Dictionary(
            loans.filter { ids.loans.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.assets = Dictionary(
            assets.filter { ids.assets.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.templates = Dictionary(
            templates.filter { ids.templates.contains($0.id) }.map {
                ($0.id, Template(amount: $0.amount, schedule: $0.schedule, enabled: $0.enabled, archived: $0.archived))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The commands that take `commands`, about to be applied on this state,
    /// back to it: the inverse of each with the value it finds here, last one
    /// first. `nil` when one has no exact inverse, and the write is then not
    /// undoable: something created (the core deletes neither loans nor
    /// homes), a loan's event (written again it takes another id, which
    /// orders the events of a day), or owners the core cannot be told to
    /// forget.
    func inverse(of commands: [Command]) -> [Command]? {
        var undo: [Command] = []
        for command in commands.reversed() {
            guard let back = inverse(of: command) else { return nil }
            undo.append(back)
        }
        return undo.isEmpty ? nil : undo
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
            // On a home the owners shown are the home's, and those never set
            // cannot be unset: neither says what the loan had of its own.
            guard let loan = loans[id], loan.assetId == nil, loan.ownersSet else { return nil }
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
