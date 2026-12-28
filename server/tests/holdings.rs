//! Investments over sync: two devices pricing the same holding on the same
//! day end on the same price, and an owner must be a member.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{basics, day};
use sparagne_core::{
    Command, Core, ExactDecimal, HoldingDetails, HoldingKind, HoldingOperation, HoldingPatch,
    HoldingPlan, HoldingPrice, HoldingSource, HoldingView, OperationKind, OperationMoney,
    OwnerShare,
};
use uuid::Uuid;

fn decimal(text: &str) -> ExactDecimal {
    ExactDecimal::parse(text).unwrap()
}

fn owned_by(person: &str) -> Vec<OwnerShare> {
    vec![OwnerShare {
        person: person.to_string(),
        share_bp: 10_000,
    }]
}

fn bitcoin(person: &str) -> Command {
    Command::CreateHolding {
        details: HoldingDetails {
            holding_kind: HoldingKind::Crypto,
            name: "Bitcoin".to_string(),
            isin: None,
            symbol: Some("BTC".to_string()),
            coin_id: Some("bitcoin".to_string()),
            quantity: decimal("0.25"),
            invested: None,
            note: None,
        },
        owners: owned_by(person),
    }
}

fn price(holding_id: Uuid, price: &str) -> Command {
    Command::SetHoldingPrice {
        holding_id,
        price: HoldingPrice {
            date: day(2026, 12, 27),
            price: decimal(price),
            source: HoldingSource::PriceService,
        },
    }
}

fn views(core: &Core, vault: Uuid) -> Vec<HoldingView> {
    core.holdings(vault).unwrap()
}

#[tokio::test]
async fn two_devices_pricing_a_coin_the_same_day_converge() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;
    let coin = alice.exec(vault, bitcoin("alice"));
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    alice.exec(vault, price(coin, "80000"));
    alice.exec(
        vault,
        Command::UpdateHolding {
            holding_id: coin,
            patch: HoldingPatch {
                note: Some("cold".to_string()),
                ..HoldingPatch::default()
            },
        },
    );
    bob.exec(vault, price(coin, "80010"));
    bob.exec(
        vault,
        Command::UpdateHolding {
            holding_id: coin,
            patch: HoldingPatch {
                quantity: Some(decimal("0.5")),
                ..HoldingPatch::default()
            },
        },
    );
    for _ in 0..2 {
        alice.sync(&api, vault).await;
        bob.sync(&api, vault).await;
    }
    let expected = views(&api.state.core(), vault);
    assert_eq!(views(&alice.core, vault), expected);
    assert_eq!(views(&bob.core, vault), expected);
    // The later push wins the day; edits of different fields both survive.
    assert_eq!(expected[0].value, Some(4_000_500));
    assert_eq!(expected[0].details.note.as_deref(), Some("cold"));

    // A price sent for a coin the other device has just deleted.
    alice.exec(vault, Command::DeleteHolding { holding_id: coin });
    bob.exec(vault, price(coin, "80020"));
    for _ in 0..2 {
        alice.sync(&api, vault).await;
        bob.sync(&api, vault).await;
    }
    for client in [&alice, &bob] {
        assert!(views(&client.core, vault).is_empty());
        let state = client.core.sync_state(vault).unwrap();
        assert_eq!((state.outbox, state.rejected), (0, 0));
    }
}

#[tokio::test]
async fn an_owner_who_is_not_a_member_is_refused() {
    let api = common::Api::new();
    let (mut alice, _bob, vault, _wallet) = basics(&api).await;
    alice.exec(vault, bitcoin("mallory"));
    alice.sync(&api, vault).await;
    assert!(views(&api.state.core(), vault).is_empty());
    assert_eq!(alice.core.sync_state(vault).unwrap().rejected, 1);
}

fn operation(kind: OperationKind, quantity: &str) -> HoldingOperation {
    HoldingOperation {
        operation_kind: kind,
        date: day(2026, 12, 7),
        quantity: decimal(quantity),
        money: OperationMoney::Total { amount: 10_000 },
        fee: 0,
        note: None,
        external_ref: None,
    }
}

/// Purchases of two devices add up, one installment is recorded once, and the
/// second of two sales of the same coins is refused.
#[tokio::test]
async fn two_devices_recording_purchases_and_sales_converge() {
    let api = common::Api::new();
    let (mut alice, mut bob, vault, _wallet) = basics(&api).await;
    let coin = alice.exec(vault, bitcoin("alice"));
    let plan = HoldingPlan {
        amount: 10_000,
        day: 5,
        start_date: day(2026, 12, 1),
        end_date: None,
        paused_from: None,
    };
    alice.exec(
        vault,
        Command::SetHoldingPlan {
            holding_id: coin,
            plan: Some(plan),
        },
    );
    alice.sync(&api, vault).await;
    bob.sync(&api, vault).await;

    let add = |kind, quantity, plan_date| Command::AddHoldingOperation {
        holding_id: coin,
        operation: operation(kind, quantity),
        plan_date,
    };
    let due = Some(day(2026, 12, 5));
    alice.exec(vault, add(OperationKind::Buy, "0.25", None));
    alice.exec(vault, add(OperationKind::Buy, "0.01", due));
    bob.exec(vault, add(OperationKind::Buy, "0.5", None));
    bob.exec(vault, add(OperationKind::Buy, "0.02", due));
    for _ in 0..2 {
        alice.sync(&api, vault).await;
        bob.sync(&api, vault).await;
    }
    let expected = views(&api.state.core(), vault);
    assert_eq!(expected[0].quantity, decimal("1.01"));
    assert_eq!(expected[0].operations.len(), 3);
    assert_eq!(bob.core.sync_state(vault).unwrap().rejected, 1);

    alice.exec(vault, add(OperationKind::Sell, "0.6", None));
    bob.exec(vault, add(OperationKind::Sell, "0.7", None));
    for _ in 0..2 {
        alice.sync(&api, vault).await;
        bob.sync(&api, vault).await;
    }
    let expected = views(&api.state.core(), vault);
    assert_eq!(expected[0].quantity, decimal("0.41"));
    assert_eq!(bob.core.sync_state(vault).unwrap().rejected, 2);
    for client in [&alice, &bob] {
        assert_eq!(views(&client.core, vault), expected);
        let today = day(2027, 1, 5);
        assert_eq!(
            client.core.holding_installments(vault, today).unwrap()[0].due,
            [today]
        );
    }
}
