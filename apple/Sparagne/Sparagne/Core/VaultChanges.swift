import SparagneCore

/// What a command writes in the core's database, as finely as `VaultSection` needs it told apart.
nonisolated struct VaultFacts: OptionSet, Sendable {
    let rawValue: UInt16

    /// The names of the wallets, apart from the rest: no figure reads them.
    static let walletNames = VaultFacts(rawValue: 1 << 0)
    /// The wallets there are, their balances and which are archived.
    static let wallets = VaultFacts(rawValue: 1 << 1)
    /// Everything about the flows, their balances included.
    static let flows = VaultFacts(rawValue: 1 << 2)
    /// The names of the categories, which every query over the rows joins.
    static let categoryNames = VaultFacts(rawValue: 1 << 3)
    /// The categories there are, which are archived, and the aliases.
    static let categoryList = VaultFacts(rawValue: 1 << 4)
    /// Everything about the rows and their legs but the notes.
    static let transactions = VaultFacts(rawValue: 1 << 5)
    static let notes = VaultFacts(rawValue: 1 << 6)
    static let templates = VaultFacts(rawValue: 1 << 7)
    /// The recurring periods recorded or skipped.
    static let runs = VaultFacts(rawValue: 1 << 8)
    /// The allocation plan and its decided periods.
    static let plan = VaultFacts(rawValue: 1 << 9)
    /// The loans with their events, payers, owners and homes.
    static let loans = VaultFacts(rawValue: 1 << 10)
    /// The homes, and the investments with their prices.
    static let assets = VaultFacts(rawValue: 1 << 11)

    /// What writing, editing or deleting a row can touch: it moves balances,
    /// and a category typed for the first time is created with it.
    static let ledger: VaultFacts = [.wallets, .flows, .categoryList, .transactions, .notes]

    static let everything = VaultFacts(rawValue: .max)
}

nonisolated extension VaultFacts {
    /// Everything a batch changes.
    init(_ changes: [VaultFacts]) {
        self = changes.reduce(into: []) { $0.formUnion($1) }
    }
}

nonisolated extension Command {
    /// The facts this command can change: never fewer than it does, which
    /// `VaultChangesTests` checks against the core for every kind. Read off
    /// what each one writes in `core/src/engine`. No `default`: a new command
    /// has to say.
    var changes: VaultFacts {
        switch self {
        case .createVault, .renameVault, .deleteVault:
            .everything
        case .createWallet(_, let openingBalance, _):
            openingBalance == 0 ? [.walletNames, .wallets] : [.walletNames, .ledger]
        case .renameWallet:
            .walletNames
        case .archiveWallet, .restoreWallet:
            .wallets
        case .createFlow(_, _, _, let openingAllocation, _):
            openingAllocation == 0 ? .flows : .ledger
        case .updateFlow, .archiveFlow, .restoreFlow:
            .flows
        case .createCategory, .archiveCategory, .restoreCategory, .addAlias, .removeAlias:
            .categoryList
        case .renameCategory:
            // The new name may be one of its aliases, which then goes.
            [.categoryNames, .categoryList]
        case .mergeCategory:
            [.categoryNames, .categoryList, .transactions]
        case .income, .expense, .refund, .transferWallet, .transferFlow, .voidTransaction,
             .restoreTransaction:
            .ledger
        case .updateTransaction(_, let patch):
            patch.changesOnlyTheNote ? .notes : .ledger
        case .createRecurring, .updateRecurring, .archiveRecurring, .restoreRecurring:
            .templates
        case .executeRecurring:
            [.runs, .ledger]
        case .skipRecurring:
            .runs
        case .createAllocationPlan, .updateAllocationPlan, .skipAllocation:
            .plan
        case .executeAllocation, .reopenAllocation:
            [.plan, .ledger]
        case .createLoan, .updateLoan, .setLoanRecurring, .archiveLoan, .restoreLoan,
             .addLoanEvent, .removeLoanEvent, .setLoanPayers, .setLoanOwners, .setLoanAsset,
             .deleteLoan, .clearLoanOwners:
            .loans
        case .createAsset, .updateAsset, .archiveAsset, .restoreAsset, .deleteAsset,
             .createHolding, .updateHolding, .archiveHolding, .restoreHolding, .deleteHolding,
             .setHoldingPrice, .removeHoldingPrice,
             .addHoldingOperation, .updateHoldingOperation, .removeHoldingOperation, .restoreHoldingOperation,
             .setHoldingPlan, .skipHoldingInstallment, .reopenHoldingInstallment:
            .assets
        }
    }
}

nonisolated extension SyncReport {
    /// Whether a query over the vault may answer otherwise after the step
    /// reported. Commands the server only confirmed get their place in its
    /// log, which no query reads.
    var movesTheVault: Bool { received > 0 || rebased || !rejected.isEmpty }
}

nonisolated private extension TransactionPatch {
    var changesOnlyTheNote: Bool {
        var rest = self
        rest.note = nil
        return note != nil && rest == TransactionPatch()
    }
}

/// A part of `VaultLoad` read on its own, when something it reads has changed.
nonisolated enum VaultSection: CaseIterable, Sendable {
    /// The wallets and the flows.
    case accounts
    /// The categories and their aliases.
    case categories
    /// The rows of the Mastro, the year's heaviest expenses and the latest
    /// entries: every row read whole, so with its note.
    case rows
    /// Every sum over the rows, of the month and of the year.
    case figures
    case recurring
    case allocation
    /// The Patrimonio: loans, homes, investments and net worth.
    case wealth

    /// What the section's queries read (`VaultLoad`'s parts), so what it is
    /// read again for.
    var reads: VaultFacts {
        switch self {
        case .accounts: [.walletNames, .wallets, .flows]
        case .categories: [.categoryNames, .categoryList]
        case .rows: [.transactions, .notes, .categoryNames]
        case .figures: [.transactions, .categoryNames]
        case .recurring: [.templates, .runs]
        // The incomes to share out are rows, shown as rows.
        case .allocation: [.plan, .transactions, .notes, .categoryNames]
        // The liquidity by person sums the rows on the active wallets, and a
        // loan counts what its payers' recorded periods wrote.
        case .wealth: [.loans, .assets, .runs, .transactions, .wallets]
        }
    }
}

/// When each section of each vault last changed, as `CoreActor` writes: what
/// a load may keep of an earlier one.
nonisolated struct VaultChanges: Sendable {
    /// Counts the changes noted, in any vault.
    private(set) var revision = 0
    private var sections: [Uuid: [VaultSection: Int]] = [:]

    mutating func note(_ facts: VaultFacts, in vaultId: Uuid) {
        revision += 1
        for section in VaultSection.allCases where !section.reads.isDisjoint(with: facts) {
            sections[vaultId, default: [:]][section] = revision
        }
    }

    /// Whether `section` of the vault is still what it was at `revision`.
    func isUnchanged(_ section: VaultSection, of vaultId: Uuid, since revision: Int) -> Bool {
        (sections[vaultId]?[section] ?? 0) <= revision
    }
}
