//! End-to-end sync between members' devices (`common::Client`) through the
//! real push and pull routes, checked against the server's own projection
//! (`Api::state`).

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use axum::http::StatusCode;
use common::{Api, Client, T0, at, basics, entry, expense_cmd, flow_cmd, projection};
use jiff::civil::Date;
use sparagne_core::{
    Command, Entry, FlowMode, Frequency, Schedule, SyncReport, TransactionKind, TransactionPatch,
    sync::PushResponse,
};

#[tokio::test]
async fn convergence() {
    let api = Api::new();
    let (mut alice, mut bob, vault, wallet) = basics(&api).await;

    // Both write before either syncs, so their orders interleave on the
    // server: bob pushes first, so alice's expense lands after his.
    bob.exec(vault, expense_cmd(2_000, wallet, None, "spesa", T0 + 60));
    alice.exec(vault, expense_cmd(1_000, wallet, None, "bar", T0 + 120));

    let mut rebased = false;
    for _ in 0..2 {
        for report in bob.sync(&api, vault).await {
            rebased |= report.rebased;
        }
        for report in alice.sync(&api, vault).await {
            rebased |= report.rebased;
        }
    }
    assert!(rebased, "at least one sync must have rebased");

    // The projections hold every entity id, which derives from its command's
    // id: the rebase produced the same ids everywhere.
    let expected = projection(&api.state.core(), vault);
    assert_eq!(projection(&alice.core, vault), expected);
    assert_eq!(projection(&bob.core, vault), expected);

    let server_last_seq = api.state.core().last_seq(vault).unwrap();
    for client in [&alice, &bob] {
        let state = client.core.sync_state(vault).unwrap();
        assert_eq!(state.outbox, 0, "no outbox left");
        assert_eq!(state.rejected, 0, "no rejections in this scenario");
        assert_eq!(state.last_server_seq, server_last_seq);
    }
}

#[tokio::test]
async fn rejection() {
    let api = Api::new();
    let (mut alice, mut bob, vault, wallet) = basics(&api).await;

    // A net-capped envelope with a 30.00 opening allocation; the cap of
    // 100.00 is never approached, the rejection below comes from overspending
    // the balance, not the cap.
    let vacanze = alice.exec(
        vault,
        flow_cmd("Vacanze", FlowMode::NetCapped { cap: 10_000 }, false, 3_000),
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    // Both spend from Vacanze without syncing first.
    alice.exec(
        vault,
        expense_cmd(2_500, wallet, Some(vacanze), "vacanza", T0 + 60),
    );
    let doomed = bob.exec(
        vault,
        expense_cmd(1_000, wallet, Some(vacanze), "vacanza", T0 + 60),
    );

    alice.sync(&api, vault).await;
    let reports = bob.sync(&api, vault).await;

    let rejected: Vec<_> = reports.iter().flat_map(|r| r.rejected.clone()).collect();
    assert_eq!(rejected.len(), 1);
    assert_eq!(rejected[0].command_id, doomed);
    assert_eq!(rejected[0].code, "insufficient_funds");

    let bob_rejected = bob.core.rejected_commands(vault).unwrap();
    assert_eq!(bob_rejected.len(), 1);
    assert_eq!(bob_rejected[0].command_id, doomed);
    assert_eq!(bob_rejected[0].code, "insufficient_funds");

    let expected = projection(&api.state.core(), vault);
    assert_eq!(projection(&alice.core, vault), expected);
    assert_eq!(projection(&bob.core, vault), expected);

    bob.core.dismiss_rejected(vault, doomed).unwrap();
    assert!(bob.core.rejected_commands(vault).unwrap().is_empty());
    assert_eq!(bob.core.sync_state(vault).unwrap().rejected, 0);
    // Dismissing a rejection never touches the projection.
    assert_eq!(projection(&bob.core, vault), expected);
}

#[tokio::test]
async fn author_and_permissions() {
    let api = Api::new();
    let (alice, mut bob, vault, wallet) = basics(&api).await;

    // Bob's outbox gets relabelled to someone else's username (e.g. an
    // account mix-up before login) and the server refuses it outright.
    bob.exec(vault, expense_cmd(500, wallet, None, "spesa", T0 + 60));
    bob.core.relabel_outbox(vault, "mallory").unwrap();

    let before_seq = api.state.core().last_seq(vault).unwrap();
    let request = bob.core.push_request(vault, common::BATCH).unwrap();
    let res = api.push(&bob.token, vault, request.commands).await;
    assert_eq!(res.status, StatusCode::FORBIDDEN);
    assert_eq!(res.code(), "author_mismatch");
    assert_eq!(
        api.state.core().last_seq(vault).unwrap(),
        before_seq,
        "a refused push applies nothing"
    );

    // Relabelling back lets the sync go through normally.
    bob.core.relabel_outbox(vault, "bob").unwrap();
    bob.sync(&api, vault).await;
    assert_eq!(bob.core.sync_state(vault).unwrap().outbox, 0);

    // Carol is not a member yet: a blind 404 on pull.
    let mut carol = Client::register(&api, "carol").await;
    let pull = api
        .get(&format!("/vaults/{vault}/pull?since=0"), &carol.token)
        .await;
    assert_eq!(pull.status, StatusCode::NOT_FOUND);
    assert_eq!(pull.code(), "not_found");

    // Made a viewer, she can join by pulling the whole log...
    api.add_member(&alice.token, vault, "carol", "viewer").await;

    let report = carol.join(&api, vault).await;
    assert!(report.rebased);
    assert_eq!(projection(&carol.core, vault), projection(&bob.core, vault));

    // ...but her push is forbidden whatever it carries, nothing of it is
    // applied, and her local outbox command stays unconfirmed.
    let doomed = carol.exec(vault, expense_cmd(100, wallet, None, "spesa", T0 + 120));
    let before_seq = api.state.core().last_seq(vault).unwrap();
    let request = carol.core.push_request(vault, common::BATCH).unwrap();
    let res = api.push(&carol.token, vault, request.commands).await;
    assert_eq!(res.status, StatusCode::FORBIDDEN);
    assert_eq!(res.code(), "forbidden");
    assert_eq!(api.state.core().last_seq(vault).unwrap(), before_seq);

    assert_eq!(carol.core.sync_state(vault).unwrap().outbox, 1);
    assert!(
        carol
            .core
            .outbox(vault)
            .unwrap()
            .iter()
            .any(|r| r.envelope.id == doomed)
    );
}

#[tokio::test]
async fn idempotent_push() {
    let api = Api::new();
    let (mut alice, _bob, vault, wallet) = basics(&api).await;

    alice.exec(vault, expense_cmd(200, wallet, None, "spesa", T0 + 60));
    let request = alice.core.push_request(vault, common::BATCH).unwrap();

    let first_res = api
        .push(&alice.token, vault, request.commands.clone())
        .await;
    assert_eq!(first_res.status, StatusCode::OK);
    let first: PushResponse = first_res.json();
    alice.core.apply_push_response(vault, &first).unwrap();

    let before_seq = api.state.core().last_seq(vault).unwrap();

    // Re-sending the exact same body (a retried request after a lost reply,
    // say) must answer with the same seqs and not grow the log.
    let again_res = api.push(&alice.token, vault, request.commands).await;
    assert_eq!(again_res.status, StatusCode::OK);
    let again: PushResponse = again_res.json();
    assert_eq!(again, first, "a replayed push must answer the same seqs");

    let after_seq = api.state.core().last_seq(vault).unwrap();
    assert_eq!(
        after_seq, before_seq,
        "the server log must not grow on a replay"
    );

    // And applying the replayed response locally is a no-op, apart from the
    // server position every report carries.
    let noop = alice.core.apply_push_response(vault, &again).unwrap();
    assert_eq!(
        noop,
        SyncReport {
            server_last_seq: again.last_seq,
            ..SyncReport::default()
        }
    );
}

#[tokio::test]
async fn a_person_travels_with_the_row() {
    let api = Api::new();
    let (mut alice, mut bob, vault, wallet) = basics(&api).await;
    let for_whom = |name: &str, amount: i64, secs: i64| {
        Command::Expense(Entry {
            person: Some(name.to_string()),
            ..entry(amount, Some(wallet), None, Some("cena"), secs)
        })
    };

    // alice records a dinner for bob, and a mortgage bob owns whose first
    // period she pays for him.
    let dinner = alice.exec(vault, for_whom("bob", 2_400, T0 + 60));
    let mutuo = alice.exec(
        vault,
        Command::CreateRecurring {
            transaction_kind: TransactionKind::Expense,
            amount: 1_000,
            wallet_id: Some(wallet),
            flow_id: None,
            category: Some("Casa".to_string()),
            note: Some("mutuo".to_string()),
            schedule: Schedule {
                frequency: Frequency::Monthly { day: 1 },
                interval: 1,
                start_date: Date::new(2023, 11, 1).unwrap(),
                end_date: None,
            },
            owner: Some("bob".to_string()),
            to_wallet_id: None,
        },
    );
    let paid = alice.exec(
        vault,
        Command::ExecuteRecurring {
            recurring_id: mutuo,
            period_date: Date::new(2023, 11, 1).unwrap(),
            occurred_at: at(T0 + 120),
            person: Some("bob".to_string()),
            amount: None,
        },
    );
    // A name that is no member of the vault comes back refused, on its own.
    let stray = alice.exec(vault, for_whom("mallory", 500, T0 + 180));

    let rejected: Vec<_> = alice
        .sync(&api, vault)
        .await
        .into_iter()
        .flat_map(|report| report.rejected)
        .collect();
    assert_eq!(rejected.len(), 1);
    assert_eq!(rejected[0].command_id, stray);
    assert_eq!(rejected[0].code, "not_a_member");
    assert_eq!(rejected[0].message, "mallory is not a member of this vault");
    assert_eq!(rejected[0].detail.as_deref(), Some("mallory"));
    // Kept with the rejected row, for the app to read back.
    let kept = alice.core.rejected_commands(vault).unwrap();
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].detail.as_deref(), Some("mallory"));
    bob.sync(&api, vault).await;

    let (expected, templates) = {
        let core = api.state.core();
        (
            projection(&core, vault),
            core.list_recurring(vault, true).unwrap(),
        )
    };
    for client in [&alice, &bob] {
        assert_eq!(projection(&client.core, vault), expected);
        assert_eq!(client.core.list_recurring(vault, true).unwrap(), templates);
    }
    assert_eq!(templates[0].owner, "bob");
    for id in [dinner, paid] {
        let row = bob.core.transaction(vault, id).unwrap();
        assert_eq!(
            (row.person.as_str(), row.created_by.as_str()),
            ("bob", "alice")
        );
    }
    assert_eq!(bob.core.people(vault).unwrap(), ["alice", "bob"]);

    // bob gives the dinner back with a blank person: it returns to whoever
    // recorded it, on both sides.
    bob.exec(
        vault,
        Command::UpdateTransaction {
            transaction_id: dinner,
            patch: TransactionPatch {
                person: Some(String::new()),
                ..TransactionPatch::default()
            },
        },
    );
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;
    assert_eq!(
        alice.core.transaction(vault, dinner).unwrap().person,
        "alice"
    );
    let expected = projection(&api.state.core(), vault);
    assert_eq!(projection(&alice.core, vault), expected);
    assert_eq!(projection(&bob.core, vault), expected);
}

/// A row one member deletes and the other brings back is the same row on
/// every side; both bringing it back leaves the second refused, and it live.
#[tokio::test]
async fn a_restored_row_is_the_same_row_for_everyone() {
    let api = Api::new();
    let (mut alice, mut bob, vault, wallet) = basics(&api).await;
    let row = alice.exec(vault, expense_cmd(2_400, wallet, None, "cena", T0 + 60));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;
    let before = projection(&api.state.core(), vault);

    bob.exec(
        vault,
        Command::VoidTransaction {
            transaction_id: row,
        },
    );
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;
    assert_ne!(projection(&alice.core, vault), before);

    let restore = Command::RestoreTransaction {
        transaction_id: row,
    };
    alice.exec(vault, restore.clone());
    bob.exec(vault, restore);
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    assert_eq!(projection(&api.state.core(), vault), before);
    assert_eq!(projection(&alice.core, vault), before);
    assert_eq!(projection(&bob.core, vault), before);
    let rejected = bob.core.rejected_commands(vault).unwrap();
    assert_eq!(rejected.len(), 1);
    assert_eq!(rejected[0].kind, "restore_transaction");
    assert_eq!(rejected[0].code, "invalid_command");
}
