//! Invariants of recurring refunds and wallet transfers, written against
//! the contract (the docs of `CreateRecurring`, `RecurringPatch`,
//! `ExecuteRecurring` and `RecurringView`) before the rules existed: which
//! shapes a template of each kind may have, that an executed period is
//! exactly the row its typed command would make, what an execution refuses,
//! and that the lines the log already holds read and write as they did.
//! Everything goes through the public API.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{sync::other_vault, *};
use jiff::civil::Date;
use sparagne_core::{
    Command, DomainError, Entry, FlowMode, RecurringPatch, RecurringView, RunOutcome, Schedule,
    TransactionKind, TransactionView, VaultSnapshot,
    loan::{LoanPayer, PayerPart},
};
use uuid::Uuid;

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

/// The fields of a `CreateRecurring`, to build one from another.
#[derive(Clone, Debug)]
struct Template {
    kind: TransactionKind,
    amount: i64,
    wallet_id: Option<Uuid>,
    flow_id: Option<Uuid>,
    category: Option<String>,
    note: Option<String>,
    schedule: Schedule,
    owner: Option<String>,
    to_wallet_id: Option<Uuid>,
}

impl Template {
    /// 25,00 on the 1st of every month from 2026-01-01, nothing else said.
    fn of(kind: TransactionKind) -> Self {
        Self {
            kind,
            amount: 2_500,
            wallet_id: None,
            flow_id: None,
            category: None,
            note: None,
            schedule: monthly_from(1, day(2026, 1, 1)),
            owner: None,
            to_wallet_id: None,
        }
    }

    fn transfer(from: Uuid, to: Uuid) -> Self {
        Self {
            wallet_id: Some(from),
            to_wallet_id: Some(to),
            ..Self::of(TransactionKind::TransferWallet)
        }
    }

    fn cmd(&self) -> Command {
        Command::CreateRecurring {
            transaction_kind: self.kind,
            amount: self.amount,
            wallet_id: self.wallet_id,
            flow_id: self.flow_id,
            category: self.category.clone(),
            note: self.note.clone(),
            schedule: self.schedule,
            owner: self.owner.clone(),
            to_wallet_id: self.to_wallet_id,
        }
    }
}

/// alice's vault with three wallets: `fx.wallet` Cash (empty), `conto`
/// (1.000,00) and `risparmi` (empty); an envelope `casa` holding 200,00.
struct Wallets {
    fx: Fx,
    conto: Uuid,
    risparmi: Uuid,
    casa: Uuid,
}

fn wallets() -> Wallets {
    let mut fx = setup();
    let conto = fx.id(wallet_cmd("Conto", 100_000));
    let risparmi = fx.id(wallet_cmd("Risparmi", 0));
    let casa = fx.id(flow_cmd("Casa", FlowMode::Unlimited, false, 20_000));
    Wallets {
        fx,
        conto,
        risparmi,
        casa,
    }
}

fn update(recurring_id: Uuid, patch: RecurringPatch) -> Command {
    Command::UpdateRecurring {
        recurring_id,
        patch,
    }
}

/// `period` executed at its noon, for `person` and with `amount` when
/// given.
fn execute(recurring_id: Uuid, period: Date, person: Option<&str>, amount: Option<i64>) -> Command {
    Command::ExecuteRecurring {
        recurring_id,
        period_date: period,
        occurred_at: noon(period),
        person: person.map(str::to_string),
        amount,
    }
}

fn templates_of(fx: &Fx) -> Vec<RecurringView> {
    fx.core.list_recurring(fx.vault, true).unwrap()
}

fn template_of(fx: &Fx, recurring_id: Uuid) -> RecurringView {
    templates_of(fx)
        .into_iter()
        .find(|template| template.id == recurring_id)
        .unwrap()
}

fn snapshot_of(fx: &Fx) -> VaultSnapshot {
    fx.core.snapshot(fx.vault).unwrap()
}

fn row_of(fx: &Fx, transaction_id: Uuid) -> TransactionView {
    fx.core.transaction(fx.vault, transaction_id).unwrap()
}

/// The periods of `recurring_id` still waiting on `today`.
fn due_on(fx: &Fx, recurring_id: Uuid, today: Date) -> Vec<Date> {
    fx.core
        .pending_recurring(fx.vault, today)
        .unwrap()
        .into_iter()
        .find(|pending| pending.template.id == recurring_id)
        .map(|pending| pending.due)
        .unwrap_or_default()
}

/// The stub every command not written yet answers with.
fn is_stub(err: &DomainError) -> bool {
    *err == DomainError::InvalidCommand("not implemented".to_string())
}

/// Runs `cmd` expecting a refusal on its merits: not the stub's, never a
/// storage error, and leaving the templates, the balances, the rows and the
/// log as they were.
#[track_caller]
fn refused(fx: &mut Fx, cmd: Command) -> DomainError {
    let before = (
        templates_of(fx),
        snapshot_of(fx),
        list(&fx.core, fx.vault, &all()),
    );
    let seq = fx.core.last_seq(fx.vault).unwrap();
    let err = fx
        .try_run(cmd.clone())
        .expect_err(&format!("accepted: {cmd:?}"));
    assert!(!is_stub(&err), "not implemented: {cmd:?}");
    assert!(
        !matches!(err, DomainError::Storage(_)),
        "storage error {err:?} for {cmd:?}"
    );
    assert_eq!(
        (
            templates_of(fx),
            snapshot_of(fx),
            list(&fx.core, fx.vault, &all())
        ),
        before
    );
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
    err
}

// ---------------------------------------------------------------------------
// The wire
// ---------------------------------------------------------------------------

/// A template with no destination serializes without the field, as every
/// line already in a log does, and such a line reads back with none.
#[test]
fn an_entry_template_reads_and_writes_as_it_always_did() {
    let wallet = Uuid::from_u128(7);
    let entry = Template {
        wallet_id: Some(wallet),
        category: Some("Affitto".to_string()),
        ..Template::of(TransactionKind::Expense)
    };
    let mut json = serde_json::to_value(entry.cmd()).unwrap();
    let line = json.as_object_mut().unwrap();
    assert_eq!(line["kind"], "create_recurring");
    assert_eq!(line["transaction_kind"], "expense");
    assert!(!line.contains_key("to_wallet_id"));
    assert!(!line.contains_key("owner"));
    assert_eq!(
        serde_json::from_value::<Command>(json.clone()).unwrap(),
        entry.cmd()
    );

    // The new shapes: the kind's name and the destination.
    let to = Uuid::from_u128(8);
    let transfer = Template::transfer(wallet, to);
    let json = serde_json::to_value(transfer.cmd()).unwrap();
    assert_eq!(json["transaction_kind"], "transfer_wallet");
    assert_eq!(json["wallet_id"], serde_json::json!(wallet));
    assert_eq!(json["to_wallet_id"], serde_json::json!(to));
    assert_eq!(
        serde_json::from_value::<Command>(json).unwrap(),
        transfer.cmd()
    );
    let refund = serde_json::to_value(Template::of(TransactionKind::Refund).cmd()).unwrap();
    assert_eq!(refund["transaction_kind"], "refund");
    assert!(refund.get("to_wallet_id").is_none());

    // A patch says the destination only when it changes it.
    let patch = RecurringPatch {
        amount: Some(1),
        ..RecurringPatch::default()
    };
    assert!(
        serde_json::to_value(&patch)
            .unwrap()
            .get("to_wallet_id")
            .is_none()
    );
    let moved = RecurringPatch {
        to_wallet_id: Some(to),
        ..RecurringPatch::default()
    };
    assert!(!moved.is_empty());
    assert_eq!(
        serde_json::to_value(&moved).unwrap()["to_wallet_id"],
        serde_json::json!(to)
    );
    assert_eq!(
        serde_json::from_value::<RecurringPatch>(serde_json::json!({ "amount": 1 })).unwrap(),
        patch
    );
}

/// A template made by the commands of before has no destination, and its
/// view serializes without one.
#[test]
fn a_template_of_before_has_no_destination() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let view = template_of(&fx, rent);
    assert_eq!(view.to_wallet_id, None);
    assert!(
        serde_json::to_value(&view)
            .unwrap()
            .get("to_wallet_id")
            .is_none()
    );
}

// ---------------------------------------------------------------------------
// Which templates are taken
// ---------------------------------------------------------------------------

#[test]
#[ignore = "needs recurring refunds and transfers"]
fn a_template_is_an_income_an_expense_a_refund_or_a_wallet_transfer() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        casa,
    } = wallets();
    let on_conto = |kind| Template {
        wallet_id: Some(conto),
        ..Template::of(kind)
    };
    let income = fx.id(on_conto(TransactionKind::Income).cmd());
    let expense = fx.id(on_conto(TransactionKind::Expense).cmd());
    let refund = fx.id(on_conto(TransactionKind::Refund).cmd());
    let transfer = fx.id(Template::transfer(conto, risparmi).cmd());
    assert_eq!(
        templates_of(&fx)
            .iter()
            .map(|template| (template.id, template.kind, template.to_wallet_id))
            .collect::<Vec<_>>(),
        vec![
            (income, TransactionKind::Income, None),
            (expense, TransactionKind::Expense, None),
            (refund, TransactionKind::Refund, None),
            (transfer, TransactionKind::TransferWallet, Some(risparmi)),
        ]
    );

    // Never a move between envelopes, whatever else it says.
    for bad in [
        Template::of(TransactionKind::TransferFlow),
        on_conto(TransactionKind::TransferFlow),
        Template {
            kind: TransactionKind::TransferFlow,
            ..Template::transfer(conto, risparmi)
        },
        Template {
            flow_id: Some(casa),
            ..Template::of(TransactionKind::TransferFlow)
        },
    ] {
        refused(&mut fx, bad.cmd());
    }
    // An entry has no destination.
    for kind in [
        TransactionKind::Income,
        TransactionKind::Expense,
        TransactionKind::Refund,
    ] {
        refused(
            &mut fx,
            Template {
                to_wallet_id: Some(risparmi),
                ..on_conto(kind)
            }
            .cmd(),
        );
    }

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.list_recurring(fx.vault, true).unwrap(),
        templates_of(&fx)
    );
}

/// A refund template takes whatever an expense template takes, and reads
/// back the same but for its kind.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn a_refund_template_is_shaped_like_an_expense_template() {
    let Wallets {
        mut fx,
        conto,
        casa,
        ..
    } = wallets();
    let shapes = [
        Template {
            wallet_id: Some(conto),
            ..Template::of(TransactionKind::Expense)
        },
        Template {
            wallet_id: Some(conto),
            flow_id: Some(casa),
            category: Some(" Spesa ".to_string()),
            note: Some(" rimborso mensa ".to_string()),
            owner: Some("bob".to_string()),
            ..Template::of(TransactionKind::Expense)
        },
        // No wallet said: the only active one when the period is executed.
        Template::of(TransactionKind::Expense),
    ];
    for shape in shapes {
        let expense = fx.id(shape.cmd());
        let refund = fx.id(Template {
            kind: TransactionKind::Refund,
            ..shape
        }
        .cmd());
        assert_eq!(
            template_of(&fx, refund),
            RecurringView {
                id: refund,
                kind: TransactionKind::Refund,
                ..template_of(&fx, expense)
            }
        );
    }
    // And refuses what it refuses.
    let refund = |change: fn(&mut Template)| {
        let mut template = Template {
            wallet_id: Some(conto),
            ..Template::of(TransactionKind::Refund)
        };
        change(&mut template);
        template.cmd()
    };
    let archived = fx.id(flow_cmd("Chiusa", FlowMode::Unlimited, false, 0));
    fx.run(Command::ArchiveFlow { flow_id: archived });
    for bad in [
        refund(|t| t.amount = 0),
        refund(|t| t.amount = -1),
        refund(|t| t.wallet_id = Some(Uuid::from_u128(9))),
        refund(|t| t.flow_id = Some(Uuid::from_u128(9))),
        refund(|t| t.schedule.interval = 0),
    ] {
        refused(&mut fx, bad);
    }
    refused(
        &mut fx,
        Template {
            wallet_id: Some(conto),
            flow_id: Some(archived),
            ..Template::of(TransactionKind::Refund)
        }
        .cmd(),
    );
}

/// A transfer template goes from one active wallet of the vault to another,
/// and has no envelope, category or owner.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn a_transfer_template_names_two_different_active_wallets_and_nothing_else() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        casa,
    } = wallets();
    let chiuso = fx.id(wallet_cmd("Chiuso", 0));
    fx.run(Command::ArchiveWallet { wallet_id: chiuso });
    let (elsewhere, _) = other_vault(&mut fx.core);
    let foreign = fx.core.snapshot(elsewhere).unwrap().wallets[0].id;
    let good = Template::transfer(conto, risparmi);
    let with = |change: &dyn Fn(&mut Template)| {
        let mut template = good.clone();
        change(&mut template);
        template.cmd()
    };

    for bad in [
        with(&|t| t.wallet_id = None),
        with(&|t| t.to_wallet_id = None),
        with(&|t| (t.wallet_id, t.to_wallet_id) = (None, None)),
        with(&|t| t.to_wallet_id = Some(conto)),
        with(&|t| t.wallet_id = Some(chiuso)),
        with(&|t| t.to_wallet_id = Some(chiuso)),
        with(&|t| t.wallet_id = Some(foreign)),
        with(&|t| t.to_wallet_id = Some(foreign)),
        with(&|t| t.to_wallet_id = Some(Uuid::from_u128(9))),
        with(&|t| t.flow_id = Some(casa)),
        with(&|t| t.category = Some("Risparmio".to_string())),
        with(&|t| t.owner = Some("bob".to_string())),
        with(&|t| t.amount = 0),
        with(&|t| t.amount = -1),
        with(&|t| t.schedule.interval = 0),
    ] {
        refused(&mut fx, bad);
    }
    assert!(templates_of(&fx).is_empty());

    // A blank category or owner says nothing, like none.
    let made = fx.id(with(&|t| {
        t.category = Some("  ".to_string());
        t.owner = Some(String::new());
        t.note = Some(" giroconto ".to_string());
    }));
    assert_eq!(
        template_of(&fx, made),
        RecurringView {
            id: made,
            kind: TransactionKind::TransferWallet,
            amount: 2_500,
            wallet_id: Some(conto),
            flow_id: None,
            category: None,
            note: Some("giroconto".to_string()),
            schedule: good.schedule,
            enabled: true,
            archived: false,
            // Its creator's, like any template nobody else is named on.
            owner: "alice".to_string(),
            to_wallet_id: Some(risparmi),
        }
    );
}

#[test]
#[ignore = "needs recurring refunds and transfers"]
fn a_patch_keeps_a_template_in_the_shape_of_its_kind() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        casa,
    } = wallets();
    let cash = fx.wallet;
    let chiuso = fx.id(wallet_cmd("Chiuso", 0));
    fx.run(Command::ArchiveWallet { wallet_id: chiuso });
    let transfer = fx.id(Template::transfer(conto, risparmi).cmd());
    let patch = |change: &dyn Fn(&mut RecurringPatch)| {
        let mut patch = RecurringPatch::default();
        change(&mut patch);
        patch
    };

    for bad in [
        patch(&|p| p.wallet_id = Some(risparmi)),
        patch(&|p| p.to_wallet_id = Some(conto)),
        patch(&|p| (p.wallet_id, p.to_wallet_id) = (Some(cash), Some(cash))),
        patch(&|p| p.wallet_id = Some(chiuso)),
        patch(&|p| p.to_wallet_id = Some(chiuso)),
        patch(&|p| p.to_wallet_id = Some(Uuid::from_u128(9))),
        patch(&|p| p.flow_id = Some(casa)),
        patch(&|p| p.category = Some("Risparmio".to_string())),
        patch(&|p| p.owner = Some("bob".to_string())),
        patch(&|p| p.amount = Some(0)),
        // One bad field refuses the whole patch.
        patch(&|p| (p.amount, p.flow_id) = (Some(9_900), Some(casa))),
        RecurringPatch::default(),
    ] {
        refused(&mut fx, update(transfer, bad));
    }

    let created = template_of(&fx, transfer);
    fx.run(update(
        transfer,
        patch(&|p| {
            p.amount = Some(9_900);
            p.note = Some("fondo".to_string());
            p.schedule = Some(monthly_from(27, day(2026, 2, 1)));
            p.enabled = Some(false);
        }),
    ));
    let patched = RecurringView {
        amount: 9_900,
        note: Some("fondo".to_string()),
        schedule: monthly_from(27, day(2026, 2, 1)),
        enabled: false,
        ..created
    };
    assert_eq!(template_of(&fx, transfer), patched);
    // Each wallet alone, then both swapped in one patch.
    fx.run(update(transfer, patch(&|p| p.wallet_id = Some(cash))));
    fx.run(update(transfer, patch(&|p| p.to_wallet_id = Some(conto))));
    assert_eq!(
        template_of(&fx, transfer),
        RecurringView {
            wallet_id: Some(cash),
            to_wallet_id: Some(conto),
            ..patched.clone()
        }
    );
    fx.run(update(
        transfer,
        patch(&|p| (p.wallet_id, p.to_wallet_id) = (Some(conto), Some(cash))),
    ));
    assert_eq!(
        template_of(&fx, transfer),
        RecurringView {
            wallet_id: Some(conto),
            to_wallet_id: Some(cash),
            ..patched
        }
    );

    // An entry never gets a destination, and a refund is patched like an
    // expense.
    for kind in [
        TransactionKind::Income,
        TransactionKind::Expense,
        TransactionKind::Refund,
    ] {
        let entry = fx.id(Template {
            wallet_id: Some(conto),
            ..Template::of(kind)
        }
        .cmd());
        refused(
            &mut fx,
            update(entry, patch(&|p| p.to_wallet_id = Some(risparmi))),
        );
        refused(
            &mut fx,
            update(
                entry,
                patch(&|p| (p.amount, p.to_wallet_id) = (Some(1), Some(risparmi))),
            ),
        );
        fx.run(update(
            entry,
            patch(&|p| {
                p.flow_id = Some(casa);
                p.category = Some("Spesa".to_string());
                p.owner = Some("bob".to_string());
                p.wallet_id = Some(cash);
            }),
        ));
        let view = template_of(&fx, entry);
        assert_eq!(
            (view.kind, view.wallet_id, view.flow_id, view.to_wallet_id),
            (kind, Some(cash), Some(casa), None)
        );
        assert_eq!(
            (view.category.as_deref(), view.owner.as_str()),
            (Some("Spesa"), "bob")
        );
    }
}

// ---------------------------------------------------------------------------
// An executed period is the row its typed command makes
// ---------------------------------------------------------------------------

/// A transfer template's period, executed, is the same row and the same
/// balances as a `TransferWallet` typed with the template's fields: its id
/// the command's, its author's, on no envelope.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn an_executed_transfer_is_the_transfer_typed_by_hand() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        ..
    } = wallets();
    let template = fx.id(Template {
        amount: 25_000,
        note: Some("giroconto".to_string()),
        ..Template::transfer(conto, risparmi)
    }
    .cmd());
    let january = day(2026, 1, 1);
    let flows = snapshot_of(&fx).flows;
    assert_eq!(due_on(&fx, template, january), vec![january]);

    let receipt = fx.run_as("bob", execute(template, january, None, None));
    let executed = receipt.result_id.unwrap();
    assert_eq!(executed, receipt.command_id);
    let typed = fx
        .run_as(
            "bob",
            Command::TransferWallet {
                amount: 25_000,
                from_wallet_id: conto,
                to_wallet_id: risparmi,
                note: Some("giroconto".to_string()),
                occurred_at: noon(january),
            },
        )
        .result_id
        .unwrap();
    let row = row_of(&fx, executed);
    assert_eq!(
        TransactionView {
            id: typed,
            ..row.clone()
        },
        row_of(&fx, typed)
    );
    assert_eq!(row.kind, TransactionKind::TransferWallet);
    assert_eq!((row.from_id, row.to_id), (Some(conto), Some(risparmi)));
    assert_eq!((row.wallet_id, row.flow_id), (None, None));
    assert_eq!(
        (row.person.as_str(), row.created_by.as_str()),
        ("bob", "bob")
    );
    assert_eq!(wallet_balance(&fx.core, fx.vault, conto), 100_000 - 50_000);
    assert_eq!(wallet_balance(&fx.core, fx.vault, risparmi), 50_000);
    assert_eq!(snapshot_of(&fx).flows, flows);

    // The period is decided, with its row.
    let runs = fx.core.recurring_runs(fx.vault, template).unwrap();
    assert_eq!(
        runs.iter()
            .map(|run| (run.period_date, run.outcome, run.transaction_id))
            .collect::<Vec<_>>(),
        vec![(january, RunOutcome::Executed, Some(executed))]
    );
    assert!(due_on(&fx, template, january).is_empty());
    assert!(matches!(
        fx.try_run(execute(template, january, None, None)),
        Err(DomainError::AlreadyExists(_))
    ));

    // The amount a period carries is the row's, not the template's; a
    // skipped period moves nothing.
    let february = fx.id(execute(template, day(2026, 2, 1), None, Some(1_234)));
    assert_eq!(row_of(&fx, february).amount, 1_234);
    fx.run(Command::SkipRecurring {
        recurring_id: template,
        period_date: day(2026, 3, 1),
    });
    assert_eq!(wallet_balance(&fx.core, fx.vault, risparmi), 51_234);
    assert!(due_on(&fx, template, day(2026, 3, 31)).is_empty());

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.recurring_runs(fx.vault, template).unwrap(),
        fx.core.recurring_runs(fx.vault, template).unwrap()
    );
}

/// A transfer is always its author's: an execution that names a person is
/// refused, and the period stays due.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn an_executed_transfer_takes_no_person() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        ..
    } = wallets();
    let template = fx.id(Template::transfer(conto, risparmi).cmd());
    let january = day(2026, 1, 1);
    for person in ["bob", "alice"] {
        refused(&mut fx, execute(template, january, Some(person), None));
    }
    for amount in [0, -1] {
        refused(&mut fx, execute(template, january, None, Some(amount)));
    }
    assert!(
        fx.core
            .recurring_runs(fx.vault, template)
            .unwrap()
            .is_empty()
    );
    assert_eq!(due_on(&fx, template, january), vec![january]);
    fx.run(execute(template, january, None, None));
}

/// What a typed transfer refuses, an executed one refuses the same way: a
/// wallet archived since the template was made. Nothing is recorded, and
/// the period is executed once the wallet is back.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn an_executed_transfer_is_refused_like_the_typed_one_on_an_archived_wallet() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        ..
    } = wallets();
    let cash = fx.wallet;
    let january = day(2026, 1, 1);
    let typed = |from, to| Command::TransferWallet {
        amount: 2_500,
        from_wallet_id: from,
        to_wallet_id: to,
        note: None,
        occurred_at: noon(january),
    };
    let to_archived = fx.id(Template::transfer(conto, risparmi).cmd());
    let from_archived = fx.id(Template::transfer(cash, conto).cmd());
    fx.run(Command::ArchiveWallet {
        wallet_id: risparmi,
    });
    fx.run(Command::ArchiveWallet { wallet_id: cash });

    for (template, from, to) in [(to_archived, conto, risparmi), (from_archived, cash, conto)] {
        let by_hand = fx.try_run(typed(from, to)).unwrap_err();
        assert_eq!(
            refused(&mut fx, execute(template, january, None, None)),
            by_hand
        );
        assert!(
            fx.core
                .recurring_runs(fx.vault, template)
                .unwrap()
                .is_empty()
        );
        assert_eq!(due_on(&fx, template, january), vec![january]);
    }
    fx.run(Command::RestoreWallet {
        wallet_id: risparmi,
    });
    fx.run(execute(to_archived, january, None, None));
    assert_eq!(wallet_balance(&fx.core, fx.vault, risparmi), 2_500);
}

/// A refund template's period, executed, is the same row and the same
/// balances as a `Refund` typed with the template's fields, for the person
/// the command names.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn an_executed_refund_is_the_refund_typed_by_hand() {
    let Wallets {
        mut fx,
        conto,
        casa,
        ..
    } = wallets();
    let january = day(2026, 1, 1);
    let typed = Entry {
        amount: 3_000,
        wallet_id: Some(conto),
        flow_id: Some(casa),
        category: Some(" Mensa ".to_string()),
        note: Some(" rimborso ".to_string()),
        occurred_at: noon(january),
        person: Some("bob".to_string()),
    };
    let template = fx.id(Template {
        amount: typed.amount,
        wallet_id: typed.wallet_id,
        flow_id: typed.flow_id,
        category: typed.category.clone(),
        note: typed.note.clone(),
        owner: Some("bob".to_string()),
        ..Template::of(TransactionKind::Refund)
    }
    .cmd());
    assert_eq!(due_on(&fx, template, january), vec![january]);
    let receipt = fx.run(execute(template, january, Some("bob"), None));
    let executed = receipt.result_id.unwrap();
    assert_eq!(executed, receipt.command_id);
    let by_hand = fx.id(Command::Refund(typed.clone()));

    let row = row_of(&fx, executed);
    assert_eq!(
        TransactionView {
            id: by_hand,
            ..row.clone()
        },
        row_of(&fx, by_hand)
    );
    assert_eq!(row.kind, TransactionKind::Refund);
    assert_eq!((row.wallet_id, row.flow_id), (Some(conto), Some(casa)));
    assert_eq!(
        (row.person.as_str(), row.created_by.as_str()),
        ("bob", "alice")
    );
    // Money back: both the wallet and the envelope go up.
    assert_eq!(wallet_balance(&fx.core, fx.vault, conto), 100_000 + 6_000);
    assert_eq!(flow_balance(&fx.core, fx.vault, casa), 20_000 + 6_000);

    // The person is the command's, never the template's owner; the amount
    // a period carries is the row's.
    let february = fx.id(execute(template, day(2026, 2, 1), None, Some(1_111)));
    let row = row_of(&fx, february);
    assert_eq!((row.person.as_str(), row.amount), ("alice", 1_111));
    assert_eq!(
        fx.core
            .recurring_runs(fx.vault, template)
            .unwrap()
            .iter()
            .map(|run| (run.outcome, run.transaction_id))
            .collect::<Vec<_>>(),
        vec![
            (RunOutcome::Executed, Some(executed)),
            (RunOutcome::Executed, Some(february)),
        ]
    );

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.transaction(fx.vault, executed).unwrap(),
        row_of(&fx, executed)
    );
}

/// Generated templates of the four kinds, executed and typed side by side:
/// the rows match but for their ids, and so do the balances of two vaults
/// that got one each.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn generated_executions_match_their_typed_commands() {
    let kinds = [
        TransactionKind::Income,
        TransactionKind::Expense,
        TransactionKind::Refund,
        TransactionKind::TransferWallet,
    ];
    let mut seed = 0x9E37_79B9_7F4A_7C15_u64;
    let mut next = |n: u64| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed % n
    };
    let mut by_template = wallets();
    let mut by_hand = wallets();
    for case in 0..80 {
        let kind = kinds[usize::try_from(next(4)).unwrap()];
        let amount = i64::try_from(next(5_000)).unwrap() + 1;
        let period = day(2026, i8::try_from(next(12)).unwrap() + 1, 1);
        let note = (next(2) == 0).then(|| format!("nota {case}"));
        let carried = (next(3) == 0).then(|| i64::try_from(next(900)).unwrap() + 1);
        let person = (!kind.is_transfer() && next(2) == 0).then_some("bob");
        let to_casa = !kind.is_transfer() && next(2) == 0;
        let category = (!kind.is_transfer() && next(2) == 0).then(|| "Varie".to_string());

        // The same fixture twice gives different ids: each side uses its own.
        let template = Template {
            kind,
            amount,
            wallet_id: Some(by_template.conto),
            flow_id: to_casa.then_some(by_template.casa),
            category: category.clone(),
            note: note.clone(),
            to_wallet_id: kind.is_transfer().then_some(by_template.risparmi),
            ..Template::of(kind)
        };
        let id = by_template.fx.id(template.cmd());
        let executed = by_template.fx.id(execute(id, period, person, carried));
        let entry = Entry {
            amount: carried.unwrap_or(amount),
            wallet_id: Some(by_hand.conto),
            flow_id: to_casa.then_some(by_hand.casa),
            category,
            note: note.clone(),
            occurred_at: noon(period),
            person: person.map(str::to_string),
        };
        let typed = by_hand.fx.id(match kind {
            TransactionKind::Income => Command::Income(entry),
            TransactionKind::Expense => Command::Expense(entry),
            TransactionKind::Refund => Command::Refund(entry),
            _ => Command::TransferWallet {
                amount: entry.amount,
                from_wallet_id: by_hand.conto,
                to_wallet_id: by_hand.risparmi,
                note,
                occurred_at: noon(period),
            },
        });

        let a = row_of(&by_template.fx, executed);
        let b = row_of(&by_hand.fx, typed);
        let shape = |row: &TransactionView| {
            (
                row.kind,
                row.occurred_at,
                row.amount,
                row.category.clone(),
                row.category_is_system,
                row.note.clone(),
                row.person.clone(),
                row.created_by.clone(),
                row.voided,
                (
                    row.wallet_id.is_some(),
                    row.flow_id.is_some(),
                    row.from_id.is_some(),
                    row.to_id.is_some(),
                ),
            )
        };
        assert_eq!(shape(&a), shape(&b), "case {case}: {template:?}");
        let balances = |w: &Wallets| {
            let s = snapshot_of(&w.fx);
            (
                s.wallets
                    .iter()
                    .map(|x| (x.name.clone(), x.balance))
                    .collect::<Vec<_>>(),
                s.flows
                    .iter()
                    .map(|x| (x.name.clone(), x.balance))
                    .collect::<Vec<_>>(),
            )
        };
        assert_eq!(balances(&by_template), balances(&by_hand), "case {case}");
    }
}

// ---------------------------------------------------------------------------
// Loans
// ---------------------------------------------------------------------------

/// Only an expense template records a loan's installments: a refund or a
/// transfer is refused by the old link.
#[test]
#[ignore = "needs recurring refunds and transfers"]
fn a_refund_or_a_transfer_template_never_links_to_a_loan() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        ..
    } = wallets();
    let refund = fx.id(Template {
        wallet_id: Some(conto),
        ..Template::of(TransactionKind::Refund)
    }
    .cmd());
    let transfer = fx.id(Template::transfer(conto, risparmi).cmd());
    let loan = fx.id(loan_cmd(
        "Mutuo",
        loan_terms(1_000_000, 30_000, 12, day(2026, 1, 31)),
    ));
    for template in [refund, transfer] {
        refused(
            &mut fx,
            Command::SetLoanRecurring {
                loan_id: loan,
                recurring_id: Some(template),
            },
        );
        refused(
            &mut fx,
            Command::CreateLoan {
                name: "Auto".to_string(),
                note: None,
                terms: loan_terms(1_000_000, 30_000, 12, day(2026, 1, 31)),
                recurring_id: Some(template),
            },
        );
    }
    assert!(fx.core.linked_installments(fx.vault).unwrap().is_empty());
}

#[test]
#[ignore = "needs recurring refunds and transfers and set_loan_payers"]
fn a_refund_or_a_transfer_template_never_pays_a_loan() {
    let Wallets {
        mut fx,
        conto,
        risparmi,
        ..
    } = wallets();
    let refund = fx.id(Template {
        wallet_id: Some(conto),
        ..Template::of(TransactionKind::Refund)
    }
    .cmd());
    let transfer = fx.id(Template::transfer(conto, risparmi).cmd());
    let expense = fx.id(Template {
        wallet_id: Some(conto),
        ..Template::of(TransactionKind::Expense)
    }
    .cmd());
    let loan = fx.id(loan_cmd(
        "Mutuo",
        loan_terms(1_000_000, 30_000, 12, day(2026, 1, 31)),
    ));
    let pays = |recurring_id, part| LoanPayer { recurring_id, part };
    for template in [refund, transfer] {
        for payers in [
            vec![pays(template, PayerPart::Rest)],
            vec![
                pays(expense, PayerPart::Fixed { amount: 100 }),
                pays(template, PayerPart::Rest),
            ],
        ] {
            refused(
                &mut fx,
                Command::SetLoanPayers {
                    loan_id: loan,
                    payers,
                },
            );
        }
    }
    fx.run(Command::SetLoanPayers {
        loan_id: loan,
        payers: vec![pays(expense, PayerPart::Rest)],
    });
}
