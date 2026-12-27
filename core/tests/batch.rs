//! `Core::execute_batch`: several commands in one local transaction, each
//! keeping its own log row and syncing on its own. `Core::write_many`: many
//! writes that share a transaction and are refused one by one.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{
    T0, TempDb, all, create_vault, entry, flow_cmd, list, setup,
    sync::{ALL, category, exec, projection, pull, spend, sync, vault_of},
    wallet_cmd,
};
use sparagne_core::{
    Command, CommandEnvelope, Core, Currency, DomainError, FlowMode, sync::PushOutcome,
};
use uuid::Uuid;

fn env(vault: Uuid, author: &str, command: Command) -> CommandEnvelope {
    CommandEnvelope::new(vault, author, command)
}

#[test]
fn an_empty_batch_writes_nothing() {
    let mut fx = setup();
    let before = fx.core.commands_since(fx.vault, 0).unwrap();
    assert!(fx.core.execute_batch(Vec::new()).unwrap().is_empty());
    assert_eq!(fx.core.commands_since(fx.vault, 0).unwrap(), before);
}

#[test]
fn a_failing_command_rolls_the_whole_batch_back() {
    let mut fx = setup();
    let log_before = fx.core.commands_since(fx.vault, 0).unwrap();
    let outbox_before = fx.core.sync_state(fx.vault).unwrap().outbox;

    let first = env(fx.vault, "alice", category("Casa"));
    let broken = env(
        fx.vault,
        "alice",
        Command::Expense(entry(0, Some(fx.wallet), None, Some("Casa"), T0)),
    );
    let first_id = first.id;
    let err = fx.core.execute_batch(vec![first, broken]).unwrap_err();

    // The error of the failing command comes back as it is.
    assert_eq!(
        err,
        DomainError::InvalidAmount("amount must be > 0".to_string())
    );
    // Nothing of the first command survived: no log row, no category.
    let log_after = fx.core.commands_since(fx.vault, 0).unwrap();
    assert_eq!(log_after, log_before);
    assert!(log_after.iter().all(|r| r.envelope.id != first_id));
    assert!(
        fx.core
            .categories(fx.vault, true)
            .unwrap()
            .iter()
            .all(|c| c.name != "Casa")
    );
    assert_eq!(fx.core.sync_state(fx.vault).unwrap().outbox, outbox_before);

    // The failed batch left no hole: the next one continues the seqs.
    let last = log_before.last().unwrap().seq;
    let receipts = fx
        .core
        .execute_batch(vec![env(fx.vault, "alice", category("Casa"))])
        .unwrap();
    assert_eq!(receipts[0].seq, last + 1);
}

#[test]
fn every_command_gets_its_own_seq_in_order() {
    let mut fx = setup();
    let last = fx.core.last_seq(fx.vault).unwrap();

    let batch = vec![
        env(fx.vault, "alice", category("Casa")),
        env(
            fx.vault,
            "alice",
            Command::Expense(entry(12_00, Some(fx.wallet), None, Some("Casa"), T0)),
        ),
        env(
            fx.vault,
            "alice",
            Command::Income(entry(5_00, Some(fx.wallet), None, None, T0 + 1)),
        ),
    ];
    let ids: Vec<Uuid> = batch.iter().map(|e| e.id).collect();
    let receipts = fx.core.execute_batch(batch).unwrap();

    assert_eq!(
        receipts.iter().map(|r| r.command_id).collect::<Vec<_>>(),
        ids
    );
    assert_eq!(
        receipts.iter().map(|r| r.seq).collect::<Vec<_>>(),
        vec![last + 1, last + 2, last + 3]
    );
    assert!(receipts.iter().all(|r| !r.deduplicated));
    // Every command created its entity, with the id of the command.
    assert_eq!(
        receipts.iter().map(|r| r.result_id).collect::<Vec<_>>(),
        ids.iter().copied().map(Some).collect::<Vec<_>>()
    );

    // Each is its own row of the log and of the outbox, in batch order.
    let outbox: Vec<Uuid> = fx
        .core
        .outbox(fx.vault)
        .unwrap()
        .into_iter()
        .map(|r| r.envelope.id)
        .collect();
    assert_eq!(outbox[outbox.len() - 3..], ids[..]);
    assert_eq!(list(&fx.core, fx.vault, &all()).len(), 2);
}

#[test]
fn a_known_command_id_is_deduplicated_inside_a_batch() {
    let mut fx = setup();
    let known = env(fx.vault, "alice", category("Casa"));
    let original = fx.core.execute(known.clone()).unwrap();

    let fresh = env(fx.vault, "alice", category("Auto"));
    let receipts = fx
        .core
        .execute_batch(vec![known.clone(), fresh.clone(), fresh.clone()])
        .unwrap();

    // The command already in the log answers with its original receipt.
    assert_eq!(receipts[0].seq, original.seq);
    assert_eq!(receipts[0].result_id, original.result_id);
    assert!(receipts[0].deduplicated);
    // A repeat inside the same batch is deduplicated against its first copy.
    assert!(!receipts[1].deduplicated);
    assert_eq!(receipts[1].seq, original.seq + 1);
    assert!(receipts[2].deduplicated);
    assert_eq!(receipts[2].seq, receipts[1].seq);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), original.seq + 1);
}

#[test]
fn a_batch_across_vaults_is_refused() {
    let mut fx = setup();
    let other = create_vault(&mut fx.core, "alice", "Other");
    let before = fx.core.last_seq(fx.vault).unwrap();

    let err = fx
        .core
        .execute_batch(vec![
            env(fx.vault, "alice", category("Casa")),
            env(other, "alice", category("Casa")),
        ])
        .unwrap_err();
    assert_eq!(err.code(), "invalid_command");
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), before);
    assert_eq!(fx.core.last_seq(other).unwrap(), 1);
}

#[test]
fn a_batch_can_create_its_own_vault() {
    let mut core = Core::open_in_memory().unwrap();
    let create = CommandEnvelope::create_vault("alice", "Casa", Currency::Eur);
    let vault = create.vault_id;
    let receipts = core
        .execute_batch(vec![
            create,
            env(vault, "alice", wallet_cmd("Cash", 10_00)),
            env(vault, "alice", category("Spesa")),
        ])
        .unwrap();
    assert_eq!(
        receipts.iter().map(|r| r.seq).collect::<Vec<_>>(),
        vec![1, 2, 3]
    );
    assert_eq!(core.vaults().unwrap().len(), 1);
    assert_eq!(core.snapshot(vault).unwrap().wallets[0].balance, 10_00);
}

#[test]
fn batch_commands_are_pushed_and_rejected_one_by_one() {
    // Alice and Bob share a vault whose Vacanze envelope holds 50.00.
    let mut server = Core::open_in_memory().unwrap();
    let (mut alice, vault) = vault_of("alice", "Casa");
    let wallet = exec(&mut alice, vault, "alice", wallet_cmd("Cash", 10_000));
    let vacanze = exec(
        &mut alice,
        vault,
        "alice",
        flow_cmd("Vacanze", FlowMode::Unlimited, false, 50_00),
    );
    sync(&mut alice, &mut server, vault);
    let mut bob = Core::open_in_memory().unwrap();
    bob.integrate_pull(vault, &pull(&server, vault, 0)).unwrap();

    // Bob spends 30.00 and pushes first.
    exec(
        &mut bob,
        vault,
        "bob",
        spend(30_00, wallet, vacanze, "hotel", T0 + 60),
    );
    sync(&mut bob, &mut server, vault);

    // Alice, still offline, files two spends in one batch: 40.00 fits her
    // local 50.00, but only the first fits what is left on the server.
    let fits = env(
        vault,
        "alice",
        spend(10_00, wallet, vacanze, "treno", T0 + 90),
    );
    let too_much = env(
        vault,
        "alice",
        spend(30_00, wallet, vacanze, "volo", T0 + 120),
    );
    let (fits_id, too_much_id) = (fits.id, too_much.id);
    alice.execute_batch(vec![fits, too_much]).unwrap();
    assert_eq!(alice.sync_state(vault).unwrap().outbox, 2);

    // The push body carries them as two commands, each answered on its own.
    let request = alice.push_request(vault, ALL).unwrap();
    assert_eq!(
        request.commands.iter().map(|e| e.id).collect::<Vec<_>>(),
        vec![fits_id, too_much_id]
    );
    let response = server.serve_push(vault, &request).unwrap();
    assert!(matches!(
        response.results[0].outcome,
        PushOutcome::Applied { .. }
    ));
    assert!(matches!(
        &response.results[1].outcome,
        PushOutcome::Rejected { code, .. } if code == "insufficient_funds"
    ));

    let report = alice.apply_push_response(vault, &response).unwrap();
    assert_eq!(report.confirmed, 1);
    assert!(report.rebased);
    assert_eq!(report.rejected.len(), 1);
    assert_eq!(report.rejected[0].command_id, too_much_id);
    assert_eq!(alice.sync_state(vault).unwrap().outbox, 0);
    assert_eq!(alice.sync_state(vault).unwrap().rejected, 1);

    // Once Bob's spend is pulled, Alice matches the server.
    let since = alice.sync_state(vault).unwrap().last_server_seq;
    alice
        .integrate_pull(vault, &pull(&server, vault, since))
        .unwrap();
    assert_eq!(projection(&alice, vault), projection(&server, vault));
    let ids: Vec<Uuid> = list(&alice, vault, &all()).iter().map(|t| t.id).collect();
    assert!(ids.contains(&fits_id));
    assert!(!ids.contains(&too_much_id));
}

#[test]
fn write_many_undoes_only_what_is_refused() {
    let mut fx = setup();
    let vault = fx.vault;
    let last = fx.core.last_seq(vault).unwrap();
    let casa = env(vault, "alice", category("Casa"));
    let broken = env(
        vault,
        "alice",
        Command::Expense(entry(0, Some(fx.wallet), None, None, T0)),
    );
    let sport = env(vault, "alice", category("Sport"));
    let auto = env(vault, "alice", category("Auto"));

    fx.core
        .write_many(|writer| {
            assert_eq!(writer.execute(&casa)?.seq, last + 1);
            assert_eq!(
                writer.execute(&broken).unwrap_err().code(),
                "invalid_amount"
            );
            // A batch is all or nothing, and only itself.
            let batch = [sport.clone(), broken.clone()];
            assert_eq!(
                writer.execute_batch(&batch).unwrap_err().code(),
                "invalid_amount"
            );
            assert_eq!(writer.receipt(sport.id)?, None);
            assert_eq!(writer.execute(&auto)?.seq, last + 2);
            // What this transaction wrote is already in the log it reads.
            assert!(writer.execute(&casa)?.deduplicated);
            assert_eq!(writer.receipt(casa.id)?.unwrap().seq, last + 1);
            Ok(())
        })
        .unwrap();

    let log = fx.core.commands_since(vault, last).unwrap();
    let ids: Vec<Uuid> = log.iter().map(|r| r.envelope.id).collect();
    assert_eq!(ids, [casa.id, auto.id]);
}

#[test]
fn write_many_is_one_commit_and_keeps_what_went_in_before_a_failure() {
    let db = TempDb::new("write-many");
    let mut core = Core::open(db.path()).unwrap();
    let vault = create_vault(&mut core, "alice", "Casa");
    let other = Core::open(db.path()).unwrap();

    let err = core
        .write_many(|writer| -> Result<(), DomainError> {
            writer.execute(&env(vault, "alice", category("Uno")))?;
            writer.execute(&env(vault, "alice", category("Due")))?;
            assert_eq!(other.last_seq(vault).unwrap(), 1, "not committed yet");
            Err(DomainError::Storage("disk".to_string()))
        })
        .unwrap_err();
    assert_eq!(err, DomainError::Storage("disk".to_string()));
    assert_eq!(other.last_seq(vault).unwrap(), 3);
}
