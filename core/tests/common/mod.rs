//! Shared fixtures for the acceptance tests.

#![allow(dead_code, clippy::unwrap_used, clippy::expect_used)]

use jiff::{Timestamp, civil::Date};
use sparagne_core::{
    AllocationLine, AllocationMove, AllocationPlanPatch, AllocationRule, Command, CommandEnvelope,
    Core, Currency, DomainError, Entry, FlowMode, Frequency, OffsetDateTime, OwnerShare, Receipt,
    Schedule, TransactionFilter, TransactionView,
};
use uuid::Uuid;

mod refusal;
mod rng;
pub mod sync;

// Every test binary uses its own share of them.
#[allow(unused_imports)]
pub use refusal::{VaultState, refused, refused_as, refused_case, refused_with, vault_state};
#[allow(unused_imports)]
pub use rng::Gen;

pub const T0: i64 = 1_700_000_000;

/// `(id, balance)` pairs.
pub type Balances = Vec<(Uuid, i64)>;

pub fn at(secs: i64) -> OffsetDateTime {
    OffsetDateTime::from_unix(secs, 0).unwrap()
}

pub struct Fx {
    pub core: Core,
    pub vault: Uuid,
    pub wallet: Uuid,
    pub unallocated: Uuid,
}

pub fn setup() -> Fx {
    let mut core = Core::open_in_memory().unwrap();
    let vault = core
        .execute(CommandEnvelope::create_vault(
            "alice",
            "Main",
            Currency::Eur,
        ))
        .unwrap()
        .result_id
        .unwrap();
    let wallet = run(&mut core, vault, wallet_cmd("Cash", 0))
        .result_id
        .unwrap();
    let unallocated = core.snapshot(vault).unwrap().unallocated_flow_id;
    Fx {
        core,
        vault,
        wallet,
        unallocated,
    }
}

impl Fx {
    /// Executes `cmd` on the fixture's vault as alice; panics on refusal.
    pub fn run(&mut self, cmd: Command) -> Receipt {
        run(&mut self.core, self.vault, cmd)
    }

    /// Executes `cmd` on the fixture's vault as alice, refusal and all.
    pub fn try_run(&mut self, cmd: Command) -> Result<Receipt, DomainError> {
        try_run(&mut self.core, self.vault, cmd)
    }

    /// Executes `cmd` and returns the id of what it created.
    pub fn id(&mut self, cmd: Command) -> Uuid {
        self.run(cmd).result_id.unwrap()
    }
}

/// A fresh core with `vault`'s log replayed into it, checked to agree with
/// `core` on the snapshot, every transaction, the categories and the log
/// itself.
pub fn replayed(core: &Core, vault: Uuid) -> Core {
    let log = core.commands_since(vault, 0).unwrap();
    let mut fresh = Core::open_in_memory().unwrap();
    sparagne_core::replay(&log, &mut fresh).unwrap();
    assert_eq!(
        fresh.snapshot(vault).unwrap(),
        core.snapshot(vault).unwrap()
    );
    assert_eq!(list(&fresh, vault, &all()), list(core, vault, &all()));
    assert_eq!(
        fresh.categories(vault, true).unwrap(),
        core.categories(vault, true).unwrap()
    );
    let key = |r: &sparagne_core::CommandRecord| (r.seq, r.envelope.id, r.result_id);
    assert_eq!(
        fresh
            .commands_since(vault, 0)
            .unwrap()
            .iter()
            .map(key)
            .collect::<Vec<_>>(),
        log.iter().map(key).collect::<Vec<_>>()
    );
    fresh
}

pub fn run(core: &mut Core, vault: Uuid, cmd: Command) -> Receipt {
    core.execute(CommandEnvelope::new(vault, "alice", cmd))
        .unwrap()
}

pub fn try_run(core: &mut Core, vault: Uuid, cmd: Command) -> Result<Receipt, DomainError> {
    core.execute(CommandEnvelope::new(vault, "alice", cmd))
}

pub fn wallet_cmd(name: &str, opening: i64) -> Command {
    Command::CreateWallet {
        name: name.to_string(),
        opening_balance: opening,
        occurred_at: at(T0),
    }
}

pub fn flow_cmd(name: &str, mode: FlowMode, allow_negative: bool, opening: i64) -> Command {
    Command::CreateFlow {
        name: name.to_string(),
        mode,
        allow_negative,
        opening_allocation: opening,
        occurred_at: at(T0),
    }
}

pub fn entry(
    amount: i64,
    wallet: Option<Uuid>,
    flow: Option<Uuid>,
    category: Option<&str>,
    secs: i64,
) -> Entry {
    Entry {
        amount,
        wallet_id: wallet,
        flow_id: flow,
        category: category.map(str::to_string),
        note: None,
        occurred_at: at(secs),
        person: None,
    }
}

pub fn balances(core: &Core, vault: Uuid) -> (Balances, Balances) {
    let s = core.snapshot(vault).unwrap();
    (
        s.wallets.iter().map(|w| (w.id, w.balance)).collect(),
        s.flows.iter().map(|f| (f.id, f.balance)).collect(),
    )
}

pub fn wallet_balance(core: &Core, vault: Uuid, id: Uuid) -> i64 {
    balances(core, vault)
        .0
        .into_iter()
        .find(|(w, _)| *w == id)
        .unwrap()
        .1
}

pub fn flow_balance(core: &Core, vault: Uuid, id: Uuid) -> i64 {
    balances(core, vault)
        .1
        .into_iter()
        .find(|(f, _)| *f == id)
        .unwrap()
        .1
}

pub fn list(core: &Core, vault: Uuid, filter: &TransactionFilter) -> Vec<TransactionView> {
    core.list_transactions(vault, filter, 100, None)
        .unwrap()
        .items
}

pub fn all() -> TransactionFilter {
    TransactionFilter {
        include_voided: true,
        include_transfers: true,
        ..Default::default()
    }
}

// ---------------------------------------------------------------------------
// Allocation plan
// ---------------------------------------------------------------------------

pub fn day(y: i16, m: i8, d: i8) -> Date {
    Date::new(y, m, d).unwrap()
}

/// Noon UTC of `date`: when the fixtures say an execution happened.
pub fn noon(date: Date) -> OffsetDateTime {
    at_utc(date, 12, 0, 0)
}

/// `date` at `hour:minute:second` UTC.
pub fn at_utc(date: Date, hour: i8, minute: i8, second: i8) -> OffsetDateTime {
    OffsetDateTime::from_local(date.at(hour, minute, second, 0), 0).unwrap()
}

/// The day `at` shows on its own clock.
pub fn local_day(at: OffsetDateTime) -> Date {
    at.local_date()
}

/// Every month on `day_of_month`, from `start`, open-ended.
pub fn monthly_from(day_of_month: u8, start: Date) -> Schedule {
    Schedule {
        frequency: Frequency::Monthly { day: day_of_month },
        interval: 1,
        start_date: start,
        end_date: None,
    }
}

pub fn fixed(flow_id: Uuid, amount: i64) -> AllocationLine {
    AllocationLine {
        flow_id,
        rule: AllocationRule::Fixed { amount },
    }
}

pub fn percent(flow_id: Uuid, basis_points: u32) -> AllocationLine {
    AllocationLine {
        flow_id,
        rule: AllocationRule::Percent { basis_points },
    }
}

pub fn fill(flow_id: Uuid) -> AllocationLine {
    AllocationLine {
        flow_id,
        rule: AllocationRule::FillToCap,
    }
}

pub fn plan_cmd(schedule: Schedule, lines: Vec<AllocationLine>) -> Command {
    Command::CreateAllocationPlan { schedule, lines }
}

pub fn update_plan_cmd(plan_id: Uuid, patch: AllocationPlanPatch) -> Command {
    Command::UpdateAllocationPlan { plan_id, patch }
}

/// `moves` as `(flow, amount)` pairs, executed at noon of `period`.
pub fn execute_cmd(plan_id: Uuid, period: Date, total: i64, moves: &[(Uuid, i64)]) -> Command {
    Command::ExecuteAllocation {
        plan_id,
        period_date: period,
        occurred_at: noon(period),
        total,
        moves: moves
            .iter()
            .map(|&(flow_id, amount)| AllocationMove { flow_id, amount })
            .collect(),
        note: None,
    }
}

pub fn skip_cmd(plan_id: Uuid, period: Date) -> Command {
    Command::SkipAllocation {
        plan_id,
        period_date: period,
    }
}

/// The id of the transfer an execution makes to `flow`.
pub fn move_id(command_id: Uuid, flow: Uuid) -> Uuid {
    Uuid::new_v5(&command_id, format!("allocation:{flow}").as_bytes())
}

pub fn reopen_cmd(plan_id: Uuid, period: Date) -> Command {
    Command::ReopenAllocation {
        plan_id,
        period_date: period,
    }
}

/// An income of `amount` into Unallocated on the only wallet, at `secs`;
/// returns the transaction id.
pub fn income_in(fx: &mut Fx, amount: i64, secs: i64) -> Uuid {
    run(
        &mut fx.core,
        fx.vault,
        Command::Income(entry(amount, None, None, None, secs)),
    )
    .result_id
    .unwrap()
}

/// A new envelope with no opening allocation; returns its id.
pub fn envelope(fx: &mut Fx, name: &str, mode: FlowMode) -> Uuid {
    run(&mut fx.core, fx.vault, flow_cmd(name, mode, false, 0))
        .result_id
        .unwrap()
}

impl Fx {
    /// [`Fx::run`] as `author`.
    pub fn run_as(&mut self, author: &str, cmd: Command) -> Receipt {
        self.core
            .execute(CommandEnvelope::new(self.vault, author, cmd))
            .unwrap()
    }
}

pub fn utc(secs: i64) -> Timestamp {
    Timestamp::from_second(secs).unwrap()
}

pub fn create_vault(core: &mut Core, author: &str, name: &str) -> Uuid {
    core.execute(CommandEnvelope::create_vault(author, name, Currency::Eur))
        .unwrap()
        .result_id
        .unwrap()
}

/// Id of the category named `name`, archived included.
pub fn category_id(fx: &Fx, name: &str) -> Uuid {
    fx.core
        .categories(fx.vault, true)
        .unwrap()
        .into_iter()
        .find(|c| c.name == name)
        .unwrap_or_else(|| panic!("no category named '{name}'"))
        .id
}

/// A 25.00 Rent expense on the 1st of every month from 2026-01-01, on the
/// only wallet.
pub fn rent_cmd() -> Command {
    Command::CreateRecurring {
        transaction_kind: sparagne_core::TransactionKind::Expense,
        amount: 2_500,
        wallet_id: None,
        flow_id: None,
        category: Some("Rent".to_string()),
        note: None,
        schedule: monthly_from(1, day(2026, 1, 1)),
        owner: None,
        to_wallet_id: None,
    }
}

/// A database path in the temp directory, removed with its WAL files on drop.
pub struct TempDb(std::path::PathBuf);

impl TempDb {
    pub fn new(label: &str) -> Self {
        Self(std::env::temp_dir().join(format!("sparagne-{label}-{}.sqlite", Uuid::now_v7())))
    }

    pub fn path(&self) -> &std::path::Path {
        &self.0
    }
}

impl Drop for TempDb {
    fn drop(&mut self) {
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", self.0.display()));
        }
    }
}

// ---------------------------------------------------------------------------
// Loans
// ---------------------------------------------------------------------------

/// Every row of every table but the log, rowids included.
pub fn tables(db: &TempDb) -> Vec<String> {
    let conn = rusqlite::Connection::open(db.path()).unwrap();
    let names: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name <> 'commands' ORDER BY name")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    let mut out = Vec::new();
    for name in names {
        let mut stmt = conn
            .prepare(&format!("SELECT rowid, * FROM {name} ORDER BY rowid"))
            .unwrap();
        let columns = stmt.column_count();
        let mut rows = stmt.query([]).unwrap();
        while let Some(row) = rows.next().unwrap() {
            let values: Vec<rusqlite::types::Value> =
                (0..columns).map(|i| row.get(i).unwrap()).collect();
            out.push(format!("{name} {values:?}"));
        }
    }
    out
}

/// `principal` at the yearly `annual_rate_ppm` in `months` from `first_due`,
/// the installment worked out, no fees.
pub fn loan_terms(
    principal: i64,
    annual_rate_ppm: u32,
    months: u32,
    first_due: Date,
) -> sparagne_core::loan::LoanTerms {
    sparagne_core::loan::LoanTerms {
        principal,
        annual_rate_ppm,
        months,
        first_due,
        installment: sparagne_core::loan::LoanInstallment::Computed,
        upfront_fees: 0,
        installment_fee: 0,
    }
}

/// A loan named `name` on `terms`, no note, no template.
pub fn loan_cmd(name: &str, terms: sparagne_core::loan::LoanTerms) -> Command {
    Command::CreateLoan {
        name: name.to_string(),
        note: None,
        terms,
        recurring_id: None,
    }
}

pub fn event_cmd(loan_id: Uuid, event: sparagne_core::loan::LoanEvent) -> Command {
    Command::AddLoanEvent { loan_id, event }
}

/// A new yearly rate from `date` on, the installment worked out again.
pub fn rate_change(date: Date, annual_rate_ppm: u32) -> sparagne_core::loan::LoanEvent {
    sparagne_core::loan::LoanEvent::RateChange {
        date,
        annual_rate_ppm,
        installment: sparagne_core::loan::LoanInstallment::Computed,
    }
}

/// An early repayment of `amount` on `date`, no penalty.
pub fn prepayment(
    date: Date,
    amount: i64,
    mode: sparagne_core::loan::PrepaymentMode,
) -> sparagne_core::loan::LoanEvent {
    sparagne_core::loan::LoanEvent::Prepayment {
        date,
        amount,
        mode,
        fee: 0,
    }
}

pub fn loans_of(fx: &Fx) -> Vec<sparagne_core::loan::LoanView> {
    fx.core.loans(fx.vault).unwrap()
}

/// `(person, basis points)` pairs as the owners of a home or a loan.
pub fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
    list.iter()
        .map(|&(person, share_bp)| OwnerShare {
            person: person.to_string(),
            share_bp,
        })
        .collect()
}

/// `period` of `recurring_id` executed at its noon, with `amount` instead of
/// the template's when given.
pub fn execute_recurring_cmd(recurring_id: Uuid, period: Date, amount: Option<i64>) -> Command {
    Command::ExecuteRecurring {
        recurring_id,
        period_date: period,
        occurred_at: noon(period),
        person: None,
        amount,
    }
}
