//! Commands that must be refused, and that a refusal changes nothing.

use sparagne_core::{
    AliasView, AllocationBase, AllocationPlanView, AllocationRunView, AssetView, CategoryView,
    Command, Core, DomainError, HoldingInstallments, HoldingView, PendingAllocation, RecurringView,
    TransactionView, VaultSnapshot,
    loan::{LinkedInstallment, LoanOverview, LoanSchedule, LoanView},
};
use uuid::Uuid;

use super::{Fx, all, day, list};

/// Everything a command can touch in a vault, read back from the core.
#[derive(Debug, PartialEq)]
pub struct VaultState {
    pub snapshot: VaultSnapshot,
    pub transactions: Vec<TransactionView>,
    pub categories: Vec<CategoryView>,
    pub aliases: Vec<AliasView>,
    pub recurring: Vec<RecurringView>,
    pub plan: Option<AllocationPlanView>,
    pub runs: Vec<AllocationRunView>,
    pub base: AllocationBase,
    pub pending: Option<PendingAllocation>,
    pub assets: Vec<AssetView>,
    pub holdings: Vec<HoldingView>,
    pub installments: Vec<HoldingInstallments>,
    pub loans: Vec<LoanView>,
    pub schedules: Vec<(Uuid, Result<LoanSchedule, DomainError>)>,
    pub overview: Vec<LoanOverview>,
    pub linked: Vec<LinkedInstallment>,
    /// `(seq, command id, result id)` of every record.
    pub log: Vec<(i64, Uuid, Option<Uuid>)>,
}

pub fn vault_state(core: &Core, vault: Uuid) -> VaultState {
    let loans = core.loans(vault).unwrap();
    VaultState {
        snapshot: core.snapshot(vault).unwrap(),
        transactions: list(core, vault, &all()),
        categories: core.categories(vault, true).unwrap(),
        aliases: core.aliases(vault).unwrap(),
        recurring: core.list_recurring(vault, true).unwrap(),
        plan: core.allocation_plan(vault).unwrap(),
        runs: core.allocation_runs(vault, 100).unwrap(),
        base: core.allocation_base(vault).unwrap(),
        pending: core.pending_allocation(vault, day(2026, 12, 31)).unwrap(),
        assets: core.assets(vault).unwrap(),
        holdings: core.holdings(vault).unwrap(),
        installments: core.holding_installments(vault, day(2026, 12, 31)).unwrap(),
        schedules: loans
            .iter()
            .map(|l| (l.id, core.loan_schedule(vault, l.id)))
            .collect(),
        loans,
        overview: core.loan_overview(vault, day(2026, 6, 1)).unwrap(),
        linked: core.linked_installments(vault).unwrap(),
        log: core
            .commands_since(vault, 0)
            .unwrap()
            .iter()
            .map(|r| (r.seq, r.envelope.id, r.result_id))
            .collect(),
    }
}

/// Runs `cmd` expecting a refusal on its merits, never a storage error, and
/// checks that the vault is as it was, log included.
#[track_caller]
pub fn refused(fx: &mut Fx, cmd: Command) -> DomainError {
    let what = format!("{cmd:?}");
    refused_case(fx, &what, cmd)
}

/// [`refused`], naming the case `what` when it fails.
#[track_caller]
pub fn refused_case(fx: &mut Fx, what: &str, cmd: Command) -> DomainError {
    let before = vault_state(&fx.core, fx.vault);
    let err = match fx.try_run(cmd) {
        Ok(receipt) => panic!("{what}: accepted: {receipt:?}"),
        Err(err) => err,
    };
    assert_ne!(err.code(), "storage_error", "{what}: {err}");
    assert_eq!(
        vault_state(&fx.core, fx.vault),
        before,
        "{what}: changed something"
    );
    err
}

/// [`refused_case`], with the error code the app relies on.
#[track_caller]
pub fn refused_as(fx: &mut Fx, what: &str, code: &str, cmd: Command) -> DomainError {
    let err = refused_case(fx, what, cmd);
    assert_eq!(err.code(), code, "{what}: {err}");
    err
}

/// [`refused`], with exactly `err`.
#[track_caller]
pub fn refused_with(fx: &mut Fx, cmd: Command, err: &DomainError) {
    assert_eq!(&refused(fx, cmd), err);
}
