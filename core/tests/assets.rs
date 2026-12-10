//! Acceptance tests for homes: the four asset commands, what each refuses (a
//! refusal leaves the assets and the log as they were), the `assets()`
//! query, the log replayed and a deleted vault.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{sync::other_vault, *};
use jiff::civil::Date;
use rusqlite::Connection;
use sparagne_core::{
    AssetKind, AssetPatch, AssetView, Command, Core, DomainError, OwnerShare, loan::MAX_LOAN_AMOUNT,
};
use uuid::Uuid;

fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
    list.iter()
        .map(|&(person, share_bp)| OwnerShare {
            person: person.to_string(),
            share_bp,
        })
        .collect()
}

fn half_and_half() -> Vec<OwnerShare> {
    owners(&[("matteo", 5_000), ("elisa", 5_000)])
}

fn home(name: &str, value: i64, acquired_on: Date, owners: Vec<OwnerShare>) -> Command {
    Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: name.to_string(),
        note: None,
        value,
        acquired_on,
        owners,
    }
}

fn casa() -> Command {
    home("Casa", 30_000_000, day(2025, 7, 15), half_and_half())
}

fn update(asset_id: Uuid, patch: AssetPatch) -> Command {
    Command::UpdateAsset { asset_id, patch }
}

fn assets_of(fx: &Fx) -> Vec<AssetView> {
    fx.core.assets(fx.vault).unwrap()
}

/// Runs `cmd`, expecting `err`, and checks that the assets and the log are
/// as they were.
fn refused(fx: &mut Fx, cmd: Command, err: &DomainError) {
    let assets = assets_of(fx);
    let seq = fx.core.last_seq(fx.vault).unwrap();
    assert_eq!(&fx.try_run(cmd).unwrap_err(), err);
    assert_eq!(assets_of(fx), assets);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
}

fn invalid(message: &str) -> DomainError {
    DomainError::InvalidCommand(message.to_string())
}

fn invalid_amount(message: &str) -> DomainError {
    DomainError::InvalidAmount(message.to_string())
}

#[test]
fn create_keeps_what_the_command_said_and_lists_assets_by_name() {
    let mut fx = setup();
    let receipt = fx.run(Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: "  casa al mare ".to_string(),
        note: Some("  rogito dal notaio ".to_string()),
        value: 18_000_000,
        // A deed in the future is accepted: the home does not count yet.
        acquired_on: day(2030, 1, 31),
        owners: owners(&[(" elisa ", 10_000)]),
    });
    assert_eq!(receipt.result_id, Some(receipt.command_id));
    let casa = fx.id(casa());
    assert_eq!(
        assets_of(&fx),
        vec![
            AssetView {
                id: casa,
                kind: AssetKind::Home,
                name: "Casa".to_string(),
                note: None,
                value: 30_000_000,
                acquired_on: day(2025, 7, 15),
                owners: half_and_half(),
                archived: false,
                created_by: "alice".to_string(),
            },
            AssetView {
                id: receipt.command_id,
                kind: AssetKind::Home,
                name: "casa al mare".to_string(),
                note: Some("rogito dal notaio".to_string()),
                value: 18_000_000,
                acquired_on: day(2030, 1, 31),
                owners: owners(&[("elisa", 10_000)]),
                archived: false,
                created_by: "alice".to_string(),
            },
        ]
    );
}

#[test]
fn create_refuses_a_bad_home_and_leaves_nothing() {
    let mut fx = setup();
    let date = day(2025, 7, 15);
    let nine: Vec<OwnerShare> = (0..9)
        .map(|n| OwnerShare {
            person: format!("p{n}"),
            share_bp: 1_111,
        })
        .collect();
    for (cmd, err) in [
        (
            home("  ", 1, date, half_and_half()),
            DomainError::InvalidName("asset name must not be empty".to_string()),
        ),
        (
            home("Casa", 0, date, half_and_half()),
            invalid_amount("value must be > 0"),
        ),
        (
            home("Casa", -1, date, half_and_half()),
            invalid_amount("value must be > 0"),
        ),
        (
            home("Casa", MAX_LOAN_AMOUNT + 1, date, half_and_half()),
            invalid_amount(&format!("value must be at most {MAX_LOAN_AMOUNT}")),
        ),
        (
            home("Casa", 1, date, Vec::new()),
            invalid("owners must be 1..=8"),
        ),
        (home("Casa", 1, date, nine), invalid("owners must be 1..=8")),
        (
            home("Casa", 1, date, owners(&[("", 10_000)])),
            invalid("an owner must have a name"),
        ),
        (
            home("Casa", 1, date, owners(&[("bob", 5_000), ("bob ", 5_000)])),
            invalid("bob is named twice among the owners"),
        ),
        (
            home("Casa", 1, date, owners(&[("bob", 10_001)])),
            invalid("a share must be 1..=10000"),
        ),
        (
            home("Casa", 1, date, owners(&[("bob", 9_999)])),
            invalid("the shares must sum to 10000"),
        ),
    ] {
        refused(&mut fx, cmd, &err);
    }
    assert!(assets_of(&fx).is_empty());
    fx.run(home(
        "Casa",
        MAX_LOAN_AMOUNT,
        date,
        owners(&[("bob", 10_000)]),
    ));
}

#[test]
fn update_changes_only_the_fields_the_patch_carries() {
    let mut fx = setup();
    let id = fx.id(Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: "Casa".to_string(),
        note: Some("Via Roma".to_string()),
        value: 30_000_000,
        acquired_on: day(2025, 7, 15),
        owners: half_and_half(),
    });
    let before = assets_of(&fx).remove(0);

    assert_eq!(
        fx.run(update(
            id,
            AssetPatch {
                value: Some(29_500_000),
                ..AssetPatch::default()
            }
        ))
        .result_id,
        None
    );
    fx.run(update(
        id,
        AssetPatch {
            name: Some(" Casa di via Roma ".to_string()),
            acquired_on: Some(day(2025, 7, 16)),
            owners: Some(owners(&[("matteo", 7_000), ("elisa", 3_000)])),
            ..AssetPatch::default()
        },
    ));
    assert_eq!(
        assets_of(&fx),
        vec![AssetView {
            name: "Casa di via Roma".to_string(),
            value: 29_500_000,
            acquired_on: day(2025, 7, 16),
            owners: owners(&[("matteo", 7_000), ("elisa", 3_000)]),
            ..before.clone()
        }]
    );
    // A blank note clears it.
    fx.run(update(
        id,
        AssetPatch {
            note: Some("  ".to_string()),
            ..AssetPatch::default()
        },
    ));
    assert_eq!(assets_of(&fx)[0].note, None);

    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign = run(&mut fx.core, elsewhere_vault, casa())
        .result_id
        .unwrap();
    let value = |value| AssetPatch {
        value: Some(value),
        ..AssetPatch::default()
    };
    for (cmd, err) in [
        (
            update(id, AssetPatch::default()),
            invalid("nothing to update"),
        ),
        (
            update(Uuid::now_v7(), value(1)),
            DomainError::NotFound("asset".to_string()),
        ),
        (
            update(foreign, value(1)),
            DomainError::NotFound("asset".to_string()),
        ),
        (update(id, value(0)), invalid_amount("value must be > 0")),
        (
            update(
                id,
                AssetPatch {
                    name: Some(" ".to_string()),
                    ..AssetPatch::default()
                },
            ),
            DomainError::InvalidName("asset name must not be empty".to_string()),
        ),
        (
            update(
                id,
                AssetPatch {
                    owners: Some(owners(&[("bob", 5_000)])),
                    ..AssetPatch::default()
                },
            ),
            invalid("the shares must sum to 10000"),
        ),
    ] {
        refused(&mut fx, cmd, &err);
    }

    fx.run(Command::ArchiveAsset { asset_id: id });
    refused(&mut fx, update(id, value(1)), &invalid("asset is archived"));
}

#[test]
fn archive_and_restore_flip_the_state_once() {
    let mut fx = setup();
    let id = fx.id(casa());
    assert_eq!(
        fx.run(Command::ArchiveAsset { asset_id: id }).result_id,
        None
    );
    assert!(assets_of(&fx)[0].archived);
    refused(
        &mut fx,
        Command::ArchiveAsset { asset_id: id },
        &invalid("asset is already archived"),
    );
    fx.run(Command::RestoreAsset { asset_id: id });
    assert!(!assets_of(&fx)[0].archived);
    refused(
        &mut fx,
        Command::RestoreAsset { asset_id: id },
        &invalid("asset is already active"),
    );
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign = run(&mut fx.core, elsewhere_vault, casa())
        .result_id
        .unwrap();
    for cmd in [
        Command::ArchiveAsset { asset_id: foreign },
        Command::RestoreAsset {
            asset_id: Uuid::now_v7(),
        },
    ] {
        refused(&mut fx, cmd, &DomainError::NotFound("asset".to_string()));
    }
    // Each vault lists only its own.
    assert_eq!(assets_of(&fx).len(), 1);
    assert_eq!(fx.core.assets(elsewhere_vault).unwrap().len(), 1);
}

#[test]
fn a_replayed_log_gives_the_same_assets() {
    let mut fx = setup();
    let id = fx.id(casa());
    fx.run(home(
        "Box",
        2_000_000,
        day(2024, 2, 29),
        owners(&[("matteo", 10_000)]),
    ));
    fx.run(update(
        id,
        AssetPatch {
            owners: Some(owners(&[("a", 3_333), ("b", 3_333), ("c", 3_334)])),
            ..AssetPatch::default()
        },
    ));
    fx.run(Command::ArchiveAsset { asset_id: id });
    let fresh = replayed(&fx.core, fx.vault);
    assert_eq!(fresh.assets(fx.vault).unwrap(), assets_of(&fx));
    assert_eq!(assets_of(&fx).len(), 2);
}

#[test]
fn deleting_the_vault_deletes_its_assets_and_frees_its_loans() {
    let db = TempDb::new("assets");
    let mut core = Core::open(db.path()).unwrap();
    let casa_vault = create_vault(&mut core, "alice", "Casa");
    let altro = create_vault(&mut core, "alice", "Altro");
    for vault in [casa_vault, altro] {
        let asset_id = run(&mut core, vault, casa()).result_id.unwrap();
        let loan_id = run(
            &mut core,
            vault,
            loan_cmd("Mutuo", loan_terms(100_000, 0, 10, day(2026, 1, 10))),
        )
        .result_id
        .unwrap();
        run(
            &mut core,
            vault,
            Command::SetLoanAsset {
                loan_id,
                asset_id: Some(asset_id),
            },
        );
    }
    run(&mut core, casa_vault, Command::DeleteVault);
    assert!(core.assets(casa_vault).unwrap().is_empty());
    assert_eq!(core.assets(altro).unwrap().len(), 1);
    drop(core);
    let conn = Connection::open(db.path()).unwrap();
    let count = |sql: &str| -> i64 { conn.query_row(sql, [], |r| r.get(0)).unwrap() };
    assert_eq!(count("SELECT COUNT(*) FROM assets"), 1);
    assert_eq!(
        count("SELECT COUNT(*) FROM loans WHERE asset_id IS NOT NULL"),
        1
    );
}
