//! Recurring refunds and transfers over sync. The server has no template
//! code: it runs every pushed command through its own `Core`, so these tests
//! check that a refund template and a wallet-to-wallet transfer template,
//! and the rows they record, are the same on every device and on the server.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use axum::http::StatusCode;
use common::{Client, basics, execute_recurring_cmd, projection, wallet_cmd};
use jiff::civil::Date;
use sparagne_core::{
    Command, CommandEnvelope, Core, Frequency, RecurringPatch, RecurringView, Schedule,
    TransactionKind, sync::PushResponse,
};
use uuid::Uuid;

fn day(y: i16, m: i8, d: i8) -> Date {
    Date::new(y, m, d).unwrap()
}

fn monthly(on: u8) -> Schedule {
    Schedule {
        frequency: Frequency::Monthly { day: on },
        interval: 1,
        start_date: day(2026, 1, 1),
        end_date: None,
    }
}

fn refund(amount: i64, wallet: Uuid) -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::Refund,
        amount,
        wallet_id: Some(wallet),
        flow_id: None,
        category: Some("Salute".to_string()),
        note: Some("rimborso".to_string()),
        schedule: monthly(10),
        owner: None,
        to_wallet_id: None,
    }
}

fn transfer(amount: i64, from: Option<Uuid>, to: Option<Uuid>) -> Command {
    transfer_with(amount, from, to, None)
}

fn transfer_with(
    amount: i64,
    from: Option<Uuid>,
    to: Option<Uuid>,
    flow_id: Option<Uuid>,
) -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::TransferWallet,
        amount,
        wallet_id: from,
        flow_id,
        category: None,
        note: Some("risparmio".to_string()),
        schedule: monthly(1),
        owner: None,
        to_wallet_id: to,
    }
}

/// An expense template that names a destination, which only a transfer has.
fn expense_with_destination(wallet: Uuid, to: Uuid) -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::Expense,
        amount: 100,
        wallet_id: Some(wallet),
        flow_id: None,
        category: Some("Spesa".to_string()),
        note: None,
        schedule: monthly(3),
        owner: None,
        to_wallet_id: Some(to),
    }
}

fn templates(core: &Core, vault: Uuid) -> Vec<RecurringView> {
    core.list_recurring(vault, true).unwrap()
}

fn due(core: &Core, vault: Uuid) -> usize {
    core.pending_recurring(vault, day(2026, 3, 20))
        .unwrap()
        .iter()
        .map(|p| p.due.len())
        .sum()
}

#[tokio::test]
async fn refund_and_transfer_templates_and_their_rows_converge() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, cash) = basics(&api).await;
    let savings = alice.exec(vault, wallet_cmd("Risparmi", 0));
    let back = alice.exec(vault, refund(2_500, cash));
    let save = alice.exec(vault, transfer(10_000, Some(cash), Some(savings)));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    let expected = templates(&api.state.core(), vault);
    assert_eq!(templates(&alice.core, vault), expected);
    assert_eq!(templates(&bob.core, vault), expected);
    let kinds = |id| expected.iter().find(|t| t.id == id).unwrap();
    assert_eq!(kinds(back).kind, TransactionKind::Refund);
    assert_eq!(kinds(back).to_wallet_id, None);
    assert_eq!(kinds(save).kind, TransactionKind::TransferWallet);
    assert_eq!(kinds(save).wallet_id, Some(cash));
    assert_eq!(kinds(save).to_wallet_id, Some(savings));
    assert_eq!(due(&bob.core, vault), due(&api.state.core(), vault));
    assert!(due(&bob.core, vault) > 0);

    // bob records both from his device, the transfer with another amount.
    bob.exec(vault, execute_recurring_cmd(back, day(2026, 1, 10), None));
    bob.exec(
        vault,
        execute_recurring_cmd(save, day(2026, 1, 1), Some(12_345)),
    );
    bob.exec(vault, execute_recurring_cmd(save, day(2026, 2, 1), None));
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;

    assert_eq!(projection(&alice.core, vault), projection(&bob.core, vault));
    assert_eq!(
        projection(&bob.core, vault),
        projection(&api.state.core(), vault)
    );
    // 100,00 + 50,00 + 25,00 refunded − 123,45 and 100,00 moved away; the
    // savings wallet holds what moved.
    let snapshot = api.state.core().snapshot(vault).unwrap();
    let balance = |id| {
        snapshot
            .wallets
            .iter()
            .find(|w| w.id == id)
            .unwrap()
            .balance
    };
    assert_eq!(balance(savings), 22_345);
    assert_eq!(balance(cash), 10_000 + 5_000 + 2_500 - 22_345);
    assert_eq!(due(&alice.core, vault), due(&api.state.core(), vault));

    for client in [&alice, &bob] {
        let state = client.core.sync_state(vault).unwrap();
        assert_eq!((state.outbox, state.rejected), (0, 0));
    }
}

#[tokio::test]
async fn a_transfer_templates_destination_changes_and_converges() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, cash) = basics(&api).await;
    let savings = alice.exec(vault, wallet_cmd("Risparmi", 0));
    let holiday = alice.exec(vault, wallet_cmd("Vacanze", 0));
    let save = alice.exec(vault, transfer(10_000, Some(cash), Some(savings)));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    // The destination and the amount change on one device while the other
    // archives the template. bob's push reaches the server first, so the
    // edit of an archived template is the one refused; both devices agree.
    alice.exec(
        vault,
        Command::UpdateRecurring {
            recurring_id: save,
            patch: RecurringPatch {
                amount: Some(15_000),
                to_wallet_id: Some(holiday),
                ..Default::default()
            },
        },
    );
    bob.exec(vault, Command::ArchiveRecurring { recurring_id: save });
    for _ in 0..2 {
        bob.sync(&api, vault).await;
        alice.sync(&api, vault).await;
    }
    let expected = templates(&api.state.core(), vault);
    assert_eq!(templates(&alice.core, vault), expected);
    assert_eq!(templates(&bob.core, vault), expected);
    assert!(expected[0].archived);
    assert_eq!(expected[0].to_wallet_id, Some(savings));
    assert_eq!(expected[0].amount, 10_000);

    // On its own, the same edit goes through and every device sees it.
    alice.exec(vault, Command::RestoreRecurring { recurring_id: save });
    alice.exec(
        vault,
        Command::UpdateRecurring {
            recurring_id: save,
            patch: RecurringPatch {
                amount: Some(15_000),
                to_wallet_id: Some(holiday),
                ..Default::default()
            },
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;
    let expected = templates(&api.state.core(), vault);
    assert_eq!(templates(&bob.core, vault), expected);
    assert_eq!(expected[0].to_wallet_id, Some(holiday));
    assert_eq!(expected[0].amount, 15_000);
}

#[tokio::test]
async fn refused_template_shapes_do_not_stop_the_push() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, cash) = basics(&api).await;
    let savings = alice.exec(vault, wallet_cmd("Risparmi", 0));
    alice.sync(&api, vault).await;
    let flow = alice.exec(
        vault,
        common::flow_cmd("Spesa", sparagne_core::FlowMode::Unlimited, false, 0),
    );

    let send = |command| CommandEnvelope::new(vault, "alice", command);
    let good = send(transfer(10_000, Some(cash), Some(savings)));
    // A transfer to itself, without a destination, with a flow, naming
    // someone else, to a wallet that does not exist; a destination on an
    // expense; a transfer of nothing.
    let to_itself = send(transfer(10_000, Some(cash), Some(cash)));
    let no_destination = send(transfer(10_000, Some(cash), None));
    let with_flow = send(transfer_with(10_000, Some(cash), Some(savings), Some(flow)));
    let to_nowhere = send(transfer(10_000, Some(cash), Some(Uuid::now_v7())));
    let nothing = send(transfer(0, Some(cash), Some(savings)));
    let on_an_expense = send(expense_with_destination(cash, savings));
    let after = send(common::expense_cmd(
        100,
        cash,
        None,
        "spesa",
        common::T0 + 60,
    ));

    let before = api.state.core().last_seq(vault).unwrap();
    let res = api
        .push(
            &alice.token,
            vault,
            vec![
                good,
                to_itself,
                no_destination,
                with_flow,
                to_nowhere,
                nothing,
                on_an_expense,
                after,
            ],
        )
        .await;
    assert_eq!(res.status, StatusCode::OK, "{:?}", res.body);
    let response: PushResponse = res.json();
    assert_eq!(response.results.len(), 8);
    assert_eq!(common::applied(&response.results[0]), before + 1);
    for refused in 1..=6 {
        let (code, _) = common::rejection(&response.results[refused]);
        assert!(
            ["invalid_command", "invalid_amount", "not_found"].contains(&code.as_str()),
            "{code}"
        );
    }
    assert_eq!(common::applied(&response.results[7]), before + 2);
    assert_eq!(templates(&api.state.core(), vault).len(), 1);
}

#[tokio::test]
async fn a_viewer_cannot_create_or_execute_the_new_template_kinds() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, cash) = basics(&api).await;
    let savings = alice.exec(vault, wallet_cmd("Risparmi", 0));
    let save = alice.exec(vault, transfer(10_000, Some(cash), Some(savings)));
    alice.sync(&api, vault).await;

    let mut carol = Client::register(&api, "carol").await;
    api.add_member(&alice.token, vault, "carol", "viewer").await;
    carol.join(&api, vault).await;
    assert_eq!(
        templates(&carol.core, vault),
        templates(&api.state.core(), vault)
    );

    let before = api.state.core().last_seq(vault).unwrap();
    for command in [
        refund(100, cash),
        transfer(100, Some(cash), Some(savings)),
        execute_recurring_cmd(save, day(2026, 1, 1), None),
    ] {
        let res = api
            .push(
                &carol.token,
                vault,
                vec![CommandEnvelope::new(vault, "carol", command)],
            )
            .await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(res.code(), "forbidden");
    }
    assert_eq!(api.state.core().last_seq(vault).unwrap(), before);
}
