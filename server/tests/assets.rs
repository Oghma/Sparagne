//! Homes and owners over sync. The server has no asset code: it runs every
//! pushed command through its own `Core`, so these tests check that what one
//! device does with a home, its owners and the loans on it is what another
//! device and the server end up with, and that the server keeps its one rule
//! of its own: an owner must be a member of the vault.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use axum::http::StatusCode;
use common::{Client, basics, loan_cmd, loan_terms};
use jiff::civil::Date;
use sparagne_core::{
    AssetKind, AssetPatch, AssetView, Command, CommandEnvelope, Core, OwnerShare,
    loan::{LoanOverview, LoanView},
    sync::PushResponse,
    wealth::WealthSummary,
};
use uuid::Uuid;

fn day(y: i16, m: i8, d: i8) -> Date {
    Date::new(y, m, d).unwrap()
}

fn today() -> Date {
    day(2026, 6, 15)
}

fn owner(person: &str, share_bp: u32) -> OwnerShare {
    OwnerShare {
        person: person.to_string(),
        share_bp,
    }
}

fn halves() -> Vec<OwnerShare> {
    vec![owner("alice", 5_000), owner("bob", 5_000)]
}

fn home(owners: Vec<OwnerShare>) -> Command {
    Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: "Casa".to_string(),
        note: Some("via Roma".to_string()),
        value: 25_000_000,
        acquired_on: day(2024, 3, 1),
        owners,
    }
}

type WealthProjection = (
    Vec<AssetView>,
    Vec<LoanView>,
    Vec<LoanOverview>,
    WealthSummary,
);

fn wealth_of(core: &Core, vault: Uuid) -> WealthProjection {
    (
        core.assets(vault).unwrap(),
        core.loans(vault).unwrap(),
        core.loan_overview(vault, today()).unwrap(),
        core.wealth_summary(vault, today()).unwrap(),
    )
}

#[tokio::test]
async fn a_home_with_its_owners_and_loans_converges_across_devices() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;

    let house = alice.exec(vault, home(halves()));
    let mortgage = alice.exec(
        vault,
        loan_cmd(
            "Mutuo",
            loan_terms(18_000_000, 30_000, 300, day(2024, 3, 1)),
        ),
    );
    alice.exec(
        vault,
        Command::SetLoanAsset {
            loan_id: mortgage,
            asset_id: Some(house),
        },
    );
    // A loan on no home, owned by bob alone.
    let car = alice.exec(
        vault,
        loan_cmd("Auto", loan_terms(1_200_000, 50_000, 48, day(2025, 1, 15))),
    );
    alice.exec(
        vault,
        Command::SetLoanOwners {
            loan_id: car,
            owners: vec![owner("bob", 10_000)],
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    // bob edits the home; alice archives and restores it.
    bob.exec(
        vault,
        Command::UpdateAsset {
            asset_id: house,
            patch: AssetPatch {
                name: Some("Casa al mare".to_string()),
                owners: Some(vec![owner("alice", 6_000), owner("bob", 4_000)]),
                ..Default::default()
            },
        },
    );
    bob.sync(&api, vault).await;
    alice.sync(&api, vault).await;
    alice.exec(vault, Command::ArchiveAsset { asset_id: house });
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;
    let archived = wealth_of(&api.state.core(), vault);
    assert!(archived.0[0].archived);
    assert_eq!(wealth_of(&bob.core, vault), archived);

    alice.exec(vault, Command::RestoreAsset { asset_id: house });
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    let expected = wealth_of(&api.state.core(), vault);
    assert_eq!(wealth_of(&alice.core, vault), expected);
    assert_eq!(wealth_of(&bob.core, vault), expected);
    let view = &expected.0[0];
    assert_eq!(view.name, "Casa al mare");
    assert_eq!(view.note.as_deref(), Some("via Roma"));
    assert_eq!(
        view.owners,
        vec![owner("alice", 6_000), owner("bob", 4_000)]
    );
    assert!(!view.archived);

    // The mortgage takes the home's owners, the car its own.
    let by_id = |id| expected.1.iter().find(|l| l.id == id).unwrap();
    assert_eq!(by_id(mortgage).asset_id, Some(house));
    assert_eq!(by_id(mortgage).owners, view.owners);
    assert!(by_id(mortgage).owners_set, "the home's owners count as set");
    assert_eq!(by_id(car).owners, vec![owner("bob", 10_000)]);
    assert!(by_id(car).owners_set);

    for client in [&alice, &bob] {
        let state = client.core.sync_state(vault).unwrap();
        assert_eq!((state.outbox, state.rejected), (0, 0));
    }
}

#[tokio::test]
async fn two_devices_editing_the_same_home_at_once_settle_in_the_servers_order() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;
    let house = alice.exec(vault, home(halves()));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    alice.exec(
        vault,
        Command::UpdateAsset {
            asset_id: house,
            patch: AssetPatch {
                value: Some(26_000_000),
                note: Some("rogito".to_string()),
                ..Default::default()
            },
        },
    );
    bob.exec(
        vault,
        Command::UpdateAsset {
            asset_id: house,
            patch: AssetPatch {
                value: Some(27_000_000),
                owners: Some(vec![owner("bob", 10_000)]),
                ..Default::default()
            },
        },
    );
    for _ in 0..2 {
        bob.sync(&api, vault).await;
        alice.sync(&api, vault).await;
    }

    let expected = wealth_of(&api.state.core(), vault);
    assert_eq!(wealth_of(&alice.core, vault), expected);
    assert_eq!(wealth_of(&bob.core, vault), expected);
    // Field by field the later push wins; what only one touched survives.
    assert_eq!(expected.0[0].note.as_deref(), Some("rogito"));
    assert_eq!(expected.0[0].owners, vec![owner("bob", 10_000)]);
}

#[tokio::test]
async fn an_owner_who_is_not_a_member_is_refused_and_the_push_goes_on() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, wallet) = basics(&api).await;
    let house = alice.exec(vault, home(halves()));
    let loan = alice.exec(
        vault,
        loan_cmd(
            "Mutuo",
            loan_terms(18_000_000, 30_000, 300, day(2024, 3, 1)),
        ),
    );
    alice.sync(&api, vault).await;

    let send = |command| CommandEnvelope::new(vault, "alice", command);
    let good = send(Command::UpdateAsset {
        asset_id: house,
        patch: AssetPatch {
            name: Some("Casa nuova".to_string()),
            ..Default::default()
        },
    });
    let stranger_home = send(home(vec![owner("alice", 5_000), owner("mallory", 5_000)]));
    let stranger_patch = send(Command::UpdateAsset {
        asset_id: house,
        patch: AssetPatch {
            owners: Some(vec![owner("mallory", 10_000)]),
            ..Default::default()
        },
    });
    let stranger_loan = send(Command::SetLoanOwners {
        loan_id: loan,
        owners: vec![owner("mallory", 10_000)],
    });
    // The core refuses these: shares short of 100%, a value of zero, an
    // unknown home.
    let short = send(Command::SetLoanOwners {
        loan_id: loan,
        owners: vec![owner("alice", 9_999)],
    });
    let free = send(Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: "Gratis".to_string(),
        note: None,
        value: 0,
        acquired_on: day(2024, 3, 1),
        owners: halves(),
    });
    let no_home = send(Command::SetLoanAsset {
        loan_id: loan,
        asset_id: Some(Uuid::now_v7()),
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
            vec![
                good,
                stranger_home,
                stranger_patch,
                stranger_loan,
                short,
                free,
                no_home,
                after,
            ],
        )
        .await;
    assert_eq!(res.status, StatusCode::OK, "{:?}", res.body);
    let response: PushResponse = res.json();
    assert_eq!(response.results.len(), 8);
    assert_eq!(common::applied(&response.results[0]), before + 1);
    for stranger in 1..=3 {
        let (code, message) = common::rejection(&response.results[stranger]);
        assert_eq!(code, "not_a_member");
        assert!(message.contains("mallory"), "{message}");
    }
    for refused in 4..=6 {
        let (code, _) = common::rejection(&response.results[refused]);
        assert!(
            ["invalid_command", "invalid_amount", "not_found"].contains(&code.as_str()),
            "{code}"
        );
    }
    // A refusal takes no seq: the command after it lines up right behind.
    assert_eq!(common::applied(&response.results[7]), before + 2);

    let core = api.state.core();
    let assets = core.assets(vault).unwrap();
    assert_eq!(assets.len(), 1);
    assert_eq!(assets[0].name, "Casa nuova");
    assert_eq!(assets[0].owners, halves());
}

#[tokio::test]
async fn a_viewer_sees_homes_but_cannot_push_asset_commands() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, _wallet) = basics(&api).await;
    let house = alice.exec(vault, home(halves()));
    let loan = alice.exec(
        vault,
        loan_cmd(
            "Mutuo",
            loan_terms(18_000_000, 30_000, 300, day(2024, 3, 1)),
        ),
    );
    alice.sync(&api, vault).await;

    let mut carol = Client::register(&api, "carol").await;
    api.add_member(&alice.token, vault, "carol", "viewer").await;
    carol.join(&api, vault).await;
    assert_eq!(carol.core.assets(vault).unwrap().len(), 1);
    assert_eq!(
        carol.core.wealth_summary(vault, today()).unwrap(),
        api.state.core().wealth_summary(vault, today()).unwrap()
    );

    let commands = vec![
        home(vec![owner("alice", 10_000)]),
        Command::UpdateAsset {
            asset_id: house,
            patch: AssetPatch {
                name: Some("Mia".to_string()),
                ..Default::default()
            },
        },
        Command::ArchiveAsset { asset_id: house },
        Command::RestoreAsset { asset_id: house },
        Command::SetLoanAsset {
            loan_id: loan,
            asset_id: Some(house),
        },
        Command::SetLoanOwners {
            loan_id: loan,
            owners: vec![owner("alice", 10_000)],
        },
        Command::SetLoanPayers {
            loan_id: loan,
            payers: vec![],
        },
    ];
    let before = api.state.core().last_seq(vault).unwrap();
    for command in commands {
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
