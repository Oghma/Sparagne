//! Invariants of `RestoreTransaction`: it takes a void back exactly, table by
//! table, or it is refused and changes nothing.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{
    sync::{ALL, exec, projection, runs_of, sync, vault_of},
    *,
};
use jiff::ToSpan;
use rusqlite::{Connection, types::Value};
use sparagne_core::{
    Command, CommandEnvelope, Core, Currency, DomainError, FlowMode, TransactionPatch,
    loan::{LoanPayer, PayerPart},
    sync::{PullResponse, SyncRecord},
};
use uuid::Uuid;

fn void(transaction_id: Uuid) -> Command {
    Command::VoidTransaction { transaction_id }
}

fn restore(transaction_id: Uuid) -> Command {
    Command::RestoreTransaction { transaction_id }
}

/// Every row of every table but the log, rowids included.
fn tables(db: &TempDb) -> Vec<String> {
    let conn = Connection::open(db.path()).unwrap();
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
            let values: Vec<Value> = (0..columns).map(|i| row.get(i).unwrap()).collect();
            out.push(format!("{name} {values:?}"));
        }
    }
    out
}

fn ids(db: &TempDb, sql: &str) -> Vec<Uuid> {
    let conn = Connection::open(db.path()).unwrap();
    let mut stmt = conn.prepare(sql).unwrap();
    stmt.query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect()
}

fn count(db: &TempDb, sql: &str, id: Option<Uuid>) -> i64 {
    let conn = Connection::open(db.path()).unwrap();
    match id {
        Some(id) => conn.query_row(sql, [id], |r| r.get(0)).unwrap(),
        None => conn.query_row(sql, [], |r| r.get(0)).unwrap(),
    }
}

const LIVE: &str = "SELECT id FROM transactions WHERE voided_at IS NULL ORDER BY rowid";
const VOIDED: &str = "SELECT id FROM transactions WHERE voided_at IS NOT NULL ORDER BY rowid";

/// The wallets and flows of a row that already break a rule: money in an
/// archived one, an overdrawn or overfull envelope. Voids, which pass no
/// check, are what leaves them so.
const BROKEN_TARGETS: &str = "
    SELECT COUNT(*) FROM legs l
    LEFT JOIN wallets w ON w.id = l.target_id
    LEFT JOIN flows f ON f.id = l.target_id
    WHERE l.transaction_id = ?1
      AND ((w.archived = 1 AND w.balance <> 0)
        OR (f.archived = 1 AND f.balance <> 0)
        OR (f.system_kind IS NULL AND f.allow_negative = 0 AND f.balance < 0)
        OR (f.cap IS NOT NULL AND f.income_total IS NULL AND f.balance > f.cap))";

/// Wallets, flows and income totals that are not the sum of their live legs.
const DRIFTED: &str = "
    WITH live AS (SELECT l.* FROM legs l JOIN transactions t ON t.id = l.transaction_id
                  WHERE t.voided_at IS NULL)
    SELECT (SELECT COUNT(*) FROM wallets w WHERE w.balance <>
              (SELECT COALESCE(SUM(amount), 0) FROM live WHERE target_id = w.id))
         + (SELECT COUNT(*) FROM flows f WHERE f.balance <>
              (SELECT COALESCE(SUM(amount), 0) FROM live WHERE target_id = f.id))
         + (SELECT COUNT(*) FROM flows f WHERE f.income_total <>
              (SELECT COALESCE(SUM(amount), 0) FROM live WHERE target_id = f.id AND amount > 0))";

/// A vault on file with wallets, an envelope of each mode, a template that
/// pays a loan, an allocation plan and a few categories.
struct World {
    db: TempDb,
    fx: Fx,
    wallets: Vec<Uuid>,
    flows: Vec<Uuid>,
    template: Uuid,
    loan: Uuid,
    plan: Uuid,
    /// The next period of the template and of the plan, months from January.
    months: [i32; 2],
}

fn world() -> World {
    let db = TempDb::new("restore");
    let mut core = Core::open(db.path()).unwrap();
    let vault = core
        .execute(CommandEnvelope::create_vault(
            "alice",
            "Main",
            Currency::Eur,
        ))
        .unwrap()
        .command_id;
    let unallocated = core.snapshot(vault).unwrap().unallocated_flow_id;
    let mut fx = Fx {
        core,
        vault,
        wallet: vault,
        unallocated,
    };
    fx.wallet = fx.id(wallet_cmd("Cash", 50_000));
    let wallets = vec![fx.wallet, fx.id(wallet_cmd("Bank", 0))];
    let flows = vec![
        unallocated,
        fx.id(flow_cmd("Open", FlowMode::Unlimited, false, 2_000)),
        fx.id(flow_cmd(
            "Net",
            FlowMode::NetCapped { cap: 5_000 },
            false,
            0,
        )),
        fx.id(flow_cmd(
            "Income",
            FlowMode::IncomeCapped { cap: 8_000 },
            true,
            500,
        )),
    ];
    let template = fx.id(Command::CreateRecurring {
        transaction_kind: sparagne_core::TransactionKind::Expense,
        amount: 700,
        wallet_id: Some(fx.wallet),
        flow_id: None,
        category: Some("Loan".to_string()),
        note: None,
        schedule: monthly_from(1, day(2026, 1, 1)),
        owner: None,
        to_wallet_id: None,
    });
    let loan = fx.id(loan_cmd(
        "Car",
        loan_terms(100_000, 0, 60, day(2026, 1, 31)),
    ));
    fx.run(Command::SetLoanPayers {
        loan_id: loan,
        payers: vec![LoanPayer {
            recurring_id: template,
            part: PayerPart::Rest,
        }],
    });
    let plan = fx.id(plan_cmd(
        monthly_from(1, day(2026, 1, 1)),
        vec![fixed(flows[1], 100)],
    ));
    World {
        db,
        fx,
        wallets,
        flows,
        template,
        loan,
        plan,
        months: [0, 0],
    }
}

impl World {
    /// One random command, which the vault may refuse on its merits.
    fn step(&mut self, rng: &mut Gen) {
        let period = |months: i32| day(2026, 1, 1).checked_add(months.months()).unwrap();
        let amount = rng.range(1, 3_000);
        let wallet = *rng.pick(&self.wallets);
        let flow = *rng.pick(&self.flows);
        let category = *rng.pick(&["Food", "Fun", "Trips"]);
        let row = entry(
            amount,
            Some(wallet),
            Some(flow),
            Some(category),
            T0 + rng.range(0, 9_999),
        );
        let any_category = {
            let categories = self.fx.core.categories(self.fx.vault, true).unwrap();
            rng.pick(&categories).id
        };
        let live = ids(&self.db, LIVE);
        let voided = ids(&self.db, VOIDED);
        if live.is_empty() || voided.is_empty() {
            // Something to void and to restore first.
            let _ = self.fx.try_run(Command::RestoreWallet {
                wallet_id: self.fx.wallet,
            });
            let made = self.fx.run(Command::Income(entry(
                1,
                Some(self.fx.wallet),
                None,
                None,
                T0,
            )));
            self.fx.run(void(made.command_id));
            self.fx.run(Command::Income(entry(
                1,
                Some(self.fx.wallet),
                None,
                None,
                T0,
            )));
            return;
        }
        let (template, plan) = (self.template, self.plan);
        let cmd = match rng.below(26) {
            0..=3 => Command::Income(row),
            4..=7 => Command::Expense(row),
            8 => Command::Refund(row),
            9 => Command::TransferWallet {
                amount,
                from_wallet_id: self.wallets[0],
                to_wallet_id: self.wallets[1],
                note: None,
                occurred_at: at(T0),
            },
            10 | 11 => Command::TransferFlow {
                amount,
                from_flow_id: flow,
                to_flow_id: *rng.pick(&self.flows),
                note: None,
                occurred_at: at(T0),
            },
            12 => Command::UpdateTransaction {
                transaction_id: *rng.pick(&live),
                patch: TransactionPatch {
                    amount: Some(amount),
                    ..TransactionPatch::default()
                },
            },
            13..=15 => void(*rng.pick(&live)),
            16 | 17 => restore(*rng.pick(&voided)),
            18 => Command::ArchiveWallet { wallet_id: wallet },
            19 => Command::RestoreWallet { wallet_id: wallet },
            20 => {
                if rng.chance(50) {
                    Command::ArchiveFlow { flow_id: flow }
                } else {
                    Command::RestoreFlow { flow_id: flow }
                }
            }
            21 => Command::UpdateFlow {
                flow_id: flow,
                name: None,
                mode: Some(*rng.pick(&[
                    FlowMode::Unlimited,
                    FlowMode::NetCapped { cap: 4_000 },
                    FlowMode::IncomeCapped { cap: 9_000 },
                ])),
                allow_negative: Some(rng.chance(50)),
            },
            22 => {
                if rng.chance(50) {
                    Command::ArchiveCategory {
                        category_id: any_category,
                    }
                } else {
                    Command::MergeCategory {
                        source_id: any_category,
                        target_id: self.fx.core.categories(self.fx.vault, true).unwrap()[0].id,
                    }
                }
            }
            23 => execute_recurring_cmd(template, period(self.months[0]), Some(amount)),
            24 => execute_cmd(plan, period(self.months[1]), amount, &[(flow, amount)]),
            _ => reopen_cmd(plan, period((self.months[1] - 1).max(0))),
        };
        let kind = cmd.kind_name();
        match self.fx.try_run(cmd) {
            Ok(_) => match kind {
                "execute_recurring" => self.months[0] += 1,
                "execute_allocation" => self.months[1] += 1,
                "reopen_allocation" => self.months[1] -= 1,
                _ => {}
            },
            Err(err) => assert_ne!(err.code(), "storage_error", "{kind}: {err}"),
        }
        assert_eq!(count(&self.db, DRIFTED, None), 0, "after {kind}");
    }
}

/// A void taken back at once leaves every table as it was. The one refusal
/// is for a row whose wallet or envelope broke a rule already before the
/// void: putting it back would break it anew.
#[test]
fn a_void_and_its_restore_leave_every_table_as_it_was() {
    let mut rng = Gen::new(0x000B_AC0F);
    let (mut restored, mut refusals) = (0, 0);
    for case in 0..25 {
        let mut world = world();
        for step in 0..60 {
            world.step(&mut rng);
            if !rng.chance(40) {
                continue;
            }
            let what = format!("case {case} step {step}");
            let id = *rng.pick(&ids(&world.db, LIVE));
            let before = tables(&world.db);
            let sound = count(&world.db, BROKEN_TARGETS, Some(id)) == 0;
            world.fx.run(void(id));
            assert_ne!(tables(&world.db), before, "{what}");
            if sound {
                world.fx.run(restore(id));
                assert_eq!(tables(&world.db), before, "{what}");
                let again = refused(&mut world.fx, restore(id));
                assert_eq!(
                    again.to_string(),
                    "invalid command: transaction is not voided"
                );
                restored += 1;
            } else {
                refused_case(&mut world.fx, &what, restore(id));
                refusals += 1;
            }
        }
        // The log says as much as the tables.
        let copy = replayed(&world.fx.core, world.fx.vault);
        assert_eq!(
            vault_state(&copy, world.fx.vault),
            vault_state(&world.fx.core, world.fx.vault)
        );
    }
    assert!(restored > 300 && refusals > 0, "{restored} {refusals}");
}

/// `log` in a fresh file, at the times it says, as another device pulls it.
fn pulled(vault: Uuid, log: &[SyncRecord]) -> Result<TempDb, DomainError> {
    let db = TempDb::new("restore-log");
    let commands: Vec<SyncRecord> = (1..)
        .zip(log)
        .map(|(seq, record)| SyncRecord {
            seq,
            ..record.clone()
        })
        .collect();
    let last_seq = i64::try_from(commands.len()).unwrap();
    Core::open(db.path())?.integrate_pull(vault, &PullResponse { commands, last_seq })?;
    Ok(db)
}

/// A void taken back after other work: the vault ends as the same history
/// without the void and the restore, when that history holds at all.
#[test]
fn a_restored_row_is_as_if_it_had_never_been_voided() {
    let mut rng = Gen::new(0x5EED);
    let mut compared = 0;
    for case in 0..60 {
        let mut world = world();
        for _ in 0..15 {
            world.step(&mut rng);
        }
        let id = *rng.pick(&ids(&world.db, LIVE));
        world.fx.run(void(id));
        let voided_at = world.fx.core.last_seq(world.fx.vault).unwrap();
        for _ in 0..8 {
            world.step(&mut rng);
        }
        let _ = world.fx.try_run(restore(id));
        if count(
            &world.db,
            "SELECT voided_at IS NULL FROM transactions WHERE id = ?1",
            Some(id),
        ) == 0
        {
            continue;
        }
        let log = world
            .fx
            .core
            .serve_pull(world.fx.vault, 0, ALL)
            .unwrap()
            .commands;
        let without: Vec<SyncRecord> = log
            .iter()
            .filter(|record| {
                record.seq < voided_at
                    || (record.envelope.command != void(id)
                        && record.envelope.command != restore(id))
            })
            .cloned()
            .collect();
        assert!(without.len() < log.len());
        let Ok(never) = pulled(world.fx.vault, &without) else {
            continue;
        };
        let with = pulled(world.fx.vault, &log).unwrap();
        assert_eq!(tables(&with), tables(&never), "case {case}");
        compared += 1;
    }
    assert!(compared > 20, "{compared}");
}

/// What stands in the way of a restore, and that taking it out of the way is
/// enough.
#[test]
fn a_restore_is_refused_where_the_row_can_no_longer_stand() {
    let mut fx = setup();
    let bank = fx.id(wallet_cmd("Bank", 0));
    let net = fx.id(flow_cmd(
        "Net",
        FlowMode::NetCapped { cap: 1_000 },
        false,
        0,
    ));
    let on_net = |amount| entry(amount, Some(bank), Some(net), Some("Food"), T0);

    let err = refused(&mut fx, restore(Uuid::now_v7()));
    assert_eq!(err.to_string(), "transaction not found");

    // An archived wallet, then an archived envelope, holds nothing.
    let income = fx.id(Command::Income(on_net(600)));
    fx.run(void(income));
    fx.run(Command::ArchiveWallet { wallet_id: bank });
    let err = refused(&mut fx, restore(income));
    assert_eq!(err.to_string(), "invalid command: wallet is archived");
    fx.run(Command::RestoreWallet { wallet_id: bank });
    fx.run(Command::ArchiveFlow { flow_id: net });
    let err = refused(&mut fx, restore(income));
    assert_eq!(err.to_string(), "invalid command: flow is archived");
    fx.run(Command::RestoreFlow { flow_id: net });

    // The cap, taken up meanwhile.
    let other = fx.id(Command::Income(on_net(500)));
    refused_as(&mut fx, "cap", "max_balance_reached", restore(income));
    fx.run(void(other));
    fx.run(restore(income));

    // The floor.
    let expense = fx.id(Command::Expense(on_net(600)));
    fx.run(void(expense));
    fx.run(void(income));
    refused_as(&mut fx, "floor", "insufficient_funds", restore(expense));
    fx.run(restore(income));
    fx.run(restore(expense));

    // A row deleted from an archived wallet goes back to it: the wallet then
    // holds nothing again.
    fx.run(Command::ArchiveWallet { wallet_id: bank });
    fx.run(void(expense));
    fx.run(restore(expense));
    assert_eq!(wallet_balance(&fx.core, fx.vault, bank), 0);

    // A category archived since keeps its rows, this one too.
    let food = category_id(&fx, "Food");
    fx.run(void(income));
    fx.run(void(expense));
    fx.run(Command::RestoreWallet { wallet_id: bank });
    fx.run(Command::ArchiveCategory { category_id: food });
    fx.run(restore(income));
    let row = fx.core.transaction(fx.vault, income).unwrap();
    assert_eq!((row.voided, row.category_id), (false, food));
}

/// Rows voided together come back together, whichever of them the others
/// need; what is live or unknown is left out, and one that cannot come back
/// keeps them all out.
#[test]
fn rows_restored_together_find_their_order() {
    let mut fx = setup();
    let net = fx.id(flow_cmd(
        "Net",
        FlowMode::NetCapped { cap: 1_000 },
        false,
        0,
    ));
    let wallet = fx.wallet;
    let on_net = |amount| entry(amount, Some(wallet), Some(net), None, T0);
    // 1000, 200, 900, 100: the two incomes do not fit together.
    let rows = [
        fx.id(Command::Income(on_net(1_000))),
        fx.id(Command::Expense(on_net(800))),
        fx.id(Command::Income(on_net(700))),
        fx.id(Command::Expense(on_net(800))),
    ];
    let before = balances(&fx.core, fx.vault);
    for order in [[3, 2, 1, 0], [1, 3, 0, 2], [0, 2, 1, 3], [2, 1, 3, 0]] {
        for id in rows {
            fx.run(void(id));
        }
        let mut asked: Vec<Uuid> = order.iter().map(|index| rows[*index]).collect();
        asked.extend([rows[0], Uuid::now_v7()]);
        let restored = fx
            .core
            .restore_transactions(fx.vault, "bob", &asked)
            .unwrap();
        assert_eq!(restored.len(), 4, "{order:?}");
        assert_eq!(balances(&fx.core, fx.vault), before);
        let again = fx.core.restore_transactions(fx.vault, "bob", &rows);
        assert_eq!(again.unwrap(), Vec::new());
    }

    let bank = fx.id(wallet_cmd("Bank", 0));
    let stuck = fx.id(Command::Income(entry(5, Some(bank), None, None, T0)));
    for id in [stuck, rows[2]] {
        fx.run(void(id));
    }
    fx.run(Command::ArchiveWallet { wallet_id: bank });
    let state = vault_state(&fx.core, fx.vault);
    let refused = fx
        .core
        .restore_transactions(fx.vault, "bob", &[rows[2], stuck]);
    assert_eq!(
        refused.unwrap_err().to_string(),
        "invalid command: wallet is archived"
    );
    assert_eq!(vault_state(&fx.core, fx.vault), state);

    // Written the other way round, over money since gone: the income first.
    let open = fx.id(flow_cmd("Open", FlowMode::Unlimited, false, 500));
    let on_open = |amount| entry(amount, Some(wallet), Some(open), None, T0);
    let late = [
        fx.id(Command::Expense(on_open(500))),
        fx.id(Command::Income(on_open(500))),
    ];
    for id in late {
        fx.run(void(id));
    }
    fx.run(Command::Expense(on_open(500)));
    let restored = fx.core.restore_transactions(fx.vault, "bob", &late);
    assert_eq!(restored.unwrap().len(), 2);
    assert_eq!(flow_balance(&fx.core, fx.vault, open), 0);
}

/// An opening balance and an opening allocation are rows like any other.
#[test]
fn an_opening_balance_comes_back() {
    let mut fx = setup();
    fx.id(wallet_cmd("Bank", 7_000));
    fx.id(flow_cmd("Trips", FlowMode::Unlimited, false, 1_000));
    let before = balances(&fx.core, fx.vault);
    let opening: Vec<Uuid> = list(&fx.core, fx.vault, &all())
        .iter()
        .map(|row| row.id)
        .collect();
    assert_eq!(opening.len(), 2);
    for id in opening {
        fx.run(void(id));
        assert_ne!(balances(&fx.core, fx.vault), before);
        fx.run(restore(id));
        assert_eq!(balances(&fx.core, fx.vault), before);
    }
}

/// A transfer of a decided period comes back into it; one the reopening of
/// the period undid does not, even once the period is decided again.
#[test]
fn a_reopened_allocation_keeps_its_transfers_undone() {
    let mut world = world();
    let period = day(2026, 1, 1);
    let flow = world.flows[1];
    let decide = |world: &mut World| {
        let run = execute_cmd(world.plan, period, 300, &[(flow, 300)]);
        move_id(world.fx.run(run).command_id, flow)
    };
    let first = decide(&mut world);
    let decided = tables(&world.db);
    world.fx.run(void(first));
    assert!(runs_of(&world.fx)[0].moves[0].voided);
    world.fx.run(restore(first));
    assert_eq!(tables(&world.db), decided);

    world.fx.run(reopen_cmd(world.plan, period));
    let refusal = "invalid command: the allocation period of the transaction was reopened";
    assert_eq!(refused(&mut world.fx, restore(first)).to_string(), refusal);
    let second = decide(&mut world);
    assert_eq!(refused(&mut world.fx, restore(first)).to_string(), refusal);
    world.fx.run(void(second));
    world.fx.run(restore(second));
}

/// The loan counts an installment deleted and restored, whose period never
/// falls due again meanwhile.
#[test]
fn a_restored_installment_is_counted_again() {
    let mut world = world();
    let today = day(2026, 1, 31);
    let overview = |world: &World| {
        world
            .fx
            .core
            .loan_overview(world.fx.vault, today)
            .unwrap()
            .into_iter()
            .find(|overview| overview.loan_id == world.loan)
            .unwrap()
    };
    let run = execute_recurring_cmd(world.template, day(2026, 1, 1), None);
    let installment = world.fx.id(run);
    let recorded = overview(&world);
    assert_eq!(recorded.payers[0].registered_count, 1);
    world.fx.run(void(installment));
    assert_eq!(overview(&world).payers[0].registered_count, 0);
    world.fx.run(restore(installment));
    assert_eq!(overview(&world), recorded);
}

/// Two devices void and restore the same row in every order of pushing, and
/// all agree with the server at the end; a restore the other one's got ahead
/// of comes back refused.
#[test]
fn two_devices_converge_on_a_restored_row() {
    for alice_first in [true, false] {
        for alice_restores in [true, false] {
            for bob_voids_again in [true, false] {
                let mut server = Core::open_in_memory().unwrap();
                let (mut alice, vault) = vault_of("alice", "Casa");
                let wallet = exec(&mut alice, vault, "alice", wallet_cmd("Cash", 10_000));
                let row = Command::Expense(entry(1_000, Some(wallet), None, Some("Food"), T0));
                let row = exec(&mut alice, vault, "alice", row);
                exec(&mut alice, vault, "alice", void(row));
                sync(&mut alice, &mut server, vault);
                let mut bob = Core::open_in_memory().unwrap();
                sync(&mut bob, &mut server, vault);

                if alice_restores {
                    exec(&mut alice, vault, "alice", restore(row));
                }
                exec(&mut bob, vault, "bob", restore(row));
                if bob_voids_again {
                    exec(&mut bob, vault, "bob", void(row));
                }
                let mut devices = [&mut alice, &mut bob];
                if !alice_first {
                    devices.reverse();
                }
                for _ in 0..2 {
                    for device in &mut devices {
                        sync(device, &mut server, vault);
                    }
                }
                let what = format!("{alice_first} {alice_restores} {bob_voids_again}");
                let expected = projection(&server, vault);
                assert_eq!(projection(&alice, vault), expected, "{what}");
                assert_eq!(projection(&bob, vault), expected, "{what}");
                let live = !server.transaction(vault, row).unwrap().voided;
                assert_eq!(
                    server.snapshot(vault).unwrap().wallets[0].balance,
                    if live { 9_000 } else { 10_000 },
                    "{what}"
                );
                let rejected = |core: &Core| core.rejected_commands(vault).unwrap().len();
                // Voided again before alice's restore arrives, both hold.
                let clash = alice_restores && !(bob_voids_again && !alice_first);
                assert_eq!(
                    rejected(&alice) + rejected(&bob),
                    usize::from(clash),
                    "{what}"
                );
            }
        }
    }
}
