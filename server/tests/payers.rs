//! A loan paid by several templates, over sync. The server has no payer
//! code: it runs every pushed command through its own `Core`, so these tests
//! check that two devices and the server end up with the same payers, the
//! same parts and the same rows, whoever edited first, and that the older
//! commands that link a single template still apply.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use axum::http::StatusCode;
use common::{Client, basics, execute_recurring_cmd, loan_cmd, loan_terms, projection};
use jiff::civil::Date;
use sparagne_core::{
    Command, CommandEnvelope, Core, Frequency, Schedule, TransactionKind,
    loan::{LinkedInstallment, LoanOverview, LoanPayer, LoanView, PayerPart},
    sync::PushResponse,
};
use uuid::Uuid;

fn day(y: i16, m: i8, d: i8) -> Date {
    Date::new(y, m, d).unwrap()
}

fn today() -> Date {
    day(2026, 6, 15)
}

/// A monthly expense template, owned by the author, from 2026-01-01.
fn template(amount: i64, on: u8) -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::Expense,
        amount,
        wallet_id: None,
        flow_id: None,
        category: Some("Mutuo".to_string()),
        note: None,
        schedule: Schedule {
            frequency: Frequency::Monthly { day: on },
            interval: 1,
            start_date: day(2026, 1, 1),
            end_date: None,
        },
        owner: None,
        to_wallet_id: None,
    }
}

fn payer(recurring_id: Uuid, part: PayerPart) -> LoanPayer {
    LoanPayer { recurring_id, part }
}

/// 22.800,00 at 6% in 24 months from 2026-01-05: an installment near 1.010,00.
fn terms() -> sparagne_core::loan::LoanTerms {
    loan_terms(2_280_000, 60_000, 24, day(2026, 1, 5))
}

type PayersProjection = (
    Vec<LoanView>,
    Vec<LinkedInstallment>,
    Vec<LoanOverview>,
    Vec<sparagne_core::RecurringView>,
);

fn payers_of(core: &Core, vault: Uuid) -> PayersProjection {
    (
        core.loans(vault).unwrap(),
        core.linked_installments(vault).unwrap(),
        core.loan_overview(vault, today()).unwrap(),
        core.list_recurring(vault, true).unwrap(),
    )
}

fn payers_on(core: &Core, vault: Uuid, loan: Uuid) -> Vec<LoanPayer> {
    core.loans(vault)
        .unwrap()
        .into_iter()
        .find(|l| l.id == loan)
        .unwrap()
        .payers
}

#[tokio::test]
async fn two_devices_converge_on_a_loan_with_two_payers() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;

    // alice pays a fixed 790,00 on the 16th, bob the rest on the 5th.
    let alice_template = alice.exec(vault, template(79_000, 16));
    let bob_template = alice.exec(vault, template(22_020, 5));
    let loan = alice.exec(vault, loan_cmd("Mutuo", terms()));
    alice.exec(
        vault,
        Command::SetLoanPayers {
            loan_id: loan,
            payers: vec![
                payer(alice_template, PayerPart::Fixed { amount: 79_000 }),
                payer(bob_template, PayerPart::Rest),
            ],
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    let expected = payers_of(&api.state.core(), vault);
    assert_eq!(payers_of(&alice.core, vault), expected);
    assert_eq!(payers_of(&bob.core, vault), expected);
    assert_eq!(
        payers_on(&bob.core, vault, loan),
        vec![
            payer(alice_template, PayerPart::Fixed { amount: 79_000 }),
            payer(bob_template, PayerPart::Rest),
        ]
    );

    // The installment is split in two rows, one per payer, and they add up to what the schedule asks.
    let schedule = bob.core.loan_schedule(vault, loan).unwrap();
    let first = schedule.rows.first().unwrap();
    let january: Vec<_> = expected
        .1
        .iter()
        .filter(|row| (row.due_date.year(), row.due_date.month()) == (2026, 1))
        .collect();
    assert_eq!(january.len(), 2);
    assert_eq!(
        january.iter().map(|r| r.amount).sum::<i64>(),
        first.payment + first.fee
    );
    let of = |template: Uuid| {
        **january
            .iter()
            .find(|row| row.recurring_id == template)
            .unwrap()
    };
    let (fixed, rest) = (of(alice_template), of(bob_template));
    assert_eq!(fixed.amount, 79_000);

    // Each payer records its own part on its own template's day; the rows
    // are the same everywhere.
    bob.exec(
        vault,
        execute_recurring_cmd(alice_template, day(2026, 1, 16), Some(fixed.amount)),
    );
    bob.exec(
        vault,
        execute_recurring_cmd(bob_template, day(2026, 1, 5), Some(rest.amount)),
    );
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;
    assert_eq!(projection(&alice.core, vault), projection(&bob.core, vault));
    assert_eq!(
        projection(&bob.core, vault),
        projection(&api.state.core(), vault)
    );
    assert_eq!(
        payers_of(&alice.core, vault),
        payers_of(&api.state.core(), vault)
    );
    for client in [&alice, &bob] {
        let state = client.core.sync_state(vault).unwrap();
        assert_eq!((state.outbox, state.rejected), (0, 0));
    }
}

#[tokio::test]
async fn payers_set_on_two_devices_at_once_settle_in_the_servers_order() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;
    let first = alice.exec(vault, template(50_000, 5));
    let second = alice.exec(vault, template(40_000, 16));
    let loan = alice.exec(vault, loan_cmd("Mutuo", terms()));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    // Neither has seen the other's list; the server's order decides.
    bob.exec(
        vault,
        Command::SetLoanPayers {
            loan_id: loan,
            payers: vec![payer(second, PayerPart::Rest)],
        },
    );
    alice.exec(
        vault,
        Command::SetLoanPayers {
            loan_id: loan,
            payers: vec![
                payer(first, PayerPart::Share { bp: 6_000 }),
                payer(second, PayerPart::Share { bp: 4_000 }),
            ],
        },
    );
    for _ in 0..2 {
        bob.sync(&api, vault).await;
        alice.sync(&api, vault).await;
    }

    let expected = payers_of(&api.state.core(), vault);
    assert_eq!(payers_of(&alice.core, vault), expected);
    assert_eq!(payers_of(&bob.core, vault), expected);
    let payers = &expected.0[0].payers;
    assert!(
        payers.len() == 1 || payers.len() == 2,
        "one of the two lists won whole, never a mix: {payers:?}"
    );
}

#[tokio::test]
async fn the_old_link_commands_still_apply_and_replace_the_payers() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;
    let one = alice.exec(vault, template(50_000, 5));
    let two = alice.exec(vault, template(40_000, 16));
    let three = alice.exec(vault, template(30_000, 20));

    // A loan created with the old field has one payer taking the rest.
    let loan = alice.exec(
        vault,
        Command::CreateLoan {
            name: "Mutuo".to_string(),
            note: None,
            terms: terms(),
            recurring_id: Some(one),
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;
    assert_eq!(
        payers_on(&bob.core, vault, loan),
        vec![payer(one, PayerPart::Rest)]
    );

    // A longer list is replaced by the old command's single payer…
    alice.exec(
        vault,
        Command::SetLoanPayers {
            loan_id: loan,
            payers: vec![
                payer(one, PayerPart::Fixed { amount: 10_000 }),
                payer(two, PayerPart::Rest),
            ],
        },
    );
    alice.exec(
        vault,
        Command::SetLoanRecurring {
            loan_id: loan,
            recurring_id: Some(three),
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;
    for core in [&api.state.core(), &alice.core, &bob.core] {
        assert_eq!(
            payers_on(core, vault, loan),
            vec![payer(three, PayerPart::Rest)]
        );
    }

    // …and `None` takes every payer away.
    bob.exec(
        vault,
        Command::SetLoanRecurring {
            loan_id: loan,
            recurring_id: None,
        },
    );
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;
    for core in [&api.state.core(), &alice.core, &bob.core] {
        assert!(payers_on(core, vault, loan).is_empty());
    }
    assert_eq!(
        payers_of(&alice.core, vault),
        payers_of(&api.state.core(), vault)
    );
}

#[tokio::test]
async fn a_refused_payer_list_does_not_stop_the_push() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, wallet) = basics(&api).await;
    let one = alice.exec(vault, template(50_000, 5));
    let two = alice.exec(vault, template(40_000, 16));
    let loan = alice.exec(vault, loan_cmd("Mutuo", terms()));
    alice.sync(&api, vault).await;

    let send = |command| CommandEnvelope::new(vault, "alice", command);
    let set = |payers| Command::SetLoanPayers {
        loan_id: loan,
        payers,
    };
    let good = send(set(vec![
        payer(one, PayerPart::Share { bp: 5_000 }),
        payer(two, PayerPart::Share { bp: 5_000 }),
    ]));
    // Shares summing to 9.999, the same template twice, no such template, a
    // fixed part without a Rest, and an unknown loan.
    let short = send(set(vec![
        payer(one, PayerPart::Share { bp: 5_000 }),
        payer(two, PayerPart::Share { bp: 4_999 }),
    ]));
    let twice = send(set(vec![
        payer(one, PayerPart::Rest),
        payer(one, PayerPart::Share { bp: 1_000 }),
    ]));
    let stranger = send(set(vec![payer(Uuid::now_v7(), PayerPart::Rest)]));
    let no_rest = send(set(vec![
        payer(one, PayerPart::Fixed { amount: 100 }),
        payer(two, PayerPart::Share { bp: 10_000 }),
    ]));
    let no_loan = send(Command::SetLoanPayers {
        loan_id: Uuid::now_v7(),
        payers: vec![],
    });
    let after = send(common::expense_cmd(
        100,
        wallet,
        None,
        "spesa",
        common::T0 + 60,
    ));

    let before = api.state.core().last_seq(vault).unwrap();
    let res = api
        .push(
            &alice.token,
            vault,
            vec![good, short, twice, stranger, no_rest, no_loan, after],
        )
        .await;
    assert_eq!(res.status, StatusCode::OK, "{:?}", res.body);
    let response: PushResponse = res.json();
    assert_eq!(response.results.len(), 7);
    assert_eq!(common::applied(&response.results[0]), before + 1);
    for refused in &response.results[1..=5] {
        let (code, _) = common::rejection(refused);
        assert!(
            ["invalid_command", "invalid_amount", "not_found"].contains(&code.as_str()),
            "{code}"
        );
    }
    assert_eq!(common::applied(&response.results[6]), before + 2);
    assert_eq!(
        payers_on(&api.state.core(), vault, loan),
        vec![
            payer(one, PayerPart::Share { bp: 5_000 }),
            payer(two, PayerPart::Share { bp: 5_000 }),
        ]
    );
}

#[tokio::test]
async fn a_viewer_cannot_set_payers() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, _wallet) = basics(&api).await;
    let rent = alice.exec(vault, template(50_000, 5));
    let loan = alice.exec(vault, loan_cmd("Mutuo", terms()));
    alice.sync(&api, vault).await;

    let mut carol = Client::register(&api, "carol").await;
    api.add_member(&alice.token, vault, "carol", "viewer").await;
    carol.join(&api, vault).await;

    let before = api.state.core().last_seq(vault).unwrap();
    let res = api
        .push(
            &carol.token,
            vault,
            vec![CommandEnvelope::new(
                vault,
                "carol",
                Command::SetLoanPayers {
                    loan_id: loan,
                    payers: vec![payer(rent, PayerPart::Rest)],
                },
            )],
        )
        .await;
    assert_eq!(res.status, StatusCode::FORBIDDEN);
    assert_eq!(res.code(), "forbidden");
    assert_eq!(api.state.core().last_seq(vault).unwrap(), before);
    assert!(payers_on(&api.state.core(), vault, loan).is_empty());
}
