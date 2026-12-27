//! Acceptance tests and invariants for the investments: the holding
//! commands, what each refuses, their prices by day, the wealth figures split
//! to the cent, and the log replayed.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::*;
use sparagne_core::{
    Command, Core, DomainError, ExactDecimal, HoldingDetails, HoldingKind, HoldingPatch,
    HoldingPrice, HoldingSource, HoldingView, OwnerShare, WealthSummary, WealthTotals,
    loan::MAX_LOAN_AMOUNT,
};
use uuid::Uuid;

fn decimal(text: &str) -> ExactDecimal {
    ExactDecimal::parse(text).unwrap()
}

fn etf(quantity: &str, invested: Option<i64>) -> HoldingDetails {
    HoldingDetails {
        holding_kind: HoldingKind::Etf,
        name: "All World".to_string(),
        isin: Some("IE00BK5BQT80".to_string()),
        symbol: None,
        coin_id: None,
        quantity: decimal(quantity),
        invested,
        note: None,
        source: HoldingSource::Manual,
    }
}

fn create(details: HoldingDetails, owners: &[OwnerShare]) -> Command {
    Command::CreateHolding {
        details,
        owners: owners.to_vec(),
    }
}

fn half_each() -> Vec<OwnerShare> {
    owners(&[("matteo", 5_000), ("elisa", 5_000)])
}

fn price_on(holding_id: Uuid, d: i8, price: &str) -> Command {
    Command::SetHoldingPrice {
        holding_id,
        price: HoldingPrice {
            date: day(2026, 6, d),
            price: decimal(price),
            source: HoldingSource::Manual,
        },
    }
}

fn update(holding_id: Uuid, patch: HoldingPatch) -> Command {
    Command::UpdateHolding { holding_id, patch }
}

fn holdings(core: &Core, vault: Uuid) -> Vec<HoldingView> {
    core.holdings(vault).unwrap()
}

fn only(fx: &Fx) -> HoldingView {
    let mut all = holdings(&fx.core, fx.vault);
    assert_eq!(all.len(), 1);
    all.remove(0)
}

fn summary(core: &Core, vault: Uuid) -> WealthSummary {
    core.wealth_summary(vault, day(2026, 6, 30)).unwrap()
}

#[test]
fn a_holding_keeps_its_exact_quantity_and_its_texts_trimmed() {
    let mut fx = setup();
    let id = fx.id(create(
        HoldingDetails {
            holding_kind: HoldingKind::Crypto,
            name: "  Bitcoin ".to_string(),
            isin: Some(" ".to_string()),
            symbol: Some(" btc ".to_string()),
            coin_id: Some("bitcoin".to_string()),
            quantity: decimal("0.123456789012"),
            invested: Some(0),
            note: Some(" cold wallet ".to_string()),
            source: HoldingSource::Manual,
        },
        &owners(&[(" elisa ", 10_000)]),
    ));
    let view = only(&fx);
    assert_eq!(
        view,
        HoldingView {
            id,
            details: HoldingDetails {
                holding_kind: HoldingKind::Crypto,
                name: "Bitcoin".to_string(),
                isin: None,
                symbol: Some("BTC".to_string()),
                coin_id: Some("bitcoin".to_string()),
                quantity: decimal("0.123456789012"),
                invested: Some(0),
                note: Some("cold wallet".to_string()),
                source: HoldingSource::Manual,
            },
            owners: owners(&[("elisa", 10_000)]),
            price: None,
            value: None,
            archived: false,
            created_by: "alice".to_string(),
        }
    );
}

#[test]
fn a_bad_holding_is_refused_and_leaves_nothing() {
    let mut fx = setup();
    let good = etf("1", None);
    let with = |change: fn(&mut HoldingDetails)| {
        let mut details = good.clone();
        change(&mut details);
        create(details, &half_each())
    };
    for (command, code) in [
        (with(|d| d.name = " ".to_string()), "invalid_name"),
        (
            with(|d| d.isin = Some("IE00".to_string())),
            "invalid_command",
        ),
        (
            with(|d| d.isin = Some("1E00BK5BQT80".to_string())),
            "invalid_command",
        ),
        (
            with(|d| d.isin = Some("IE00BK5BQT8X".to_string())),
            "invalid_command",
        ),
        (with(|d| d.invested = Some(-1)), "invalid_amount"),
        (
            with(|d| d.invested = Some(MAX_LOAN_AMOUNT + 1)),
            "invalid_amount",
        ),
        (
            with(|d| d.source = HoldingSource::PriceService),
            "invalid_command",
        ),
        (create(good.clone(), &[]), "invalid_command"),
        (
            create(good.clone(), &owners(&[("bob", 9_999)])),
            "invalid_command",
        ),
    ] {
        let what = format!("{command:?}");
        refused_as(&mut fx, &what, code, command);
    }
    assert!(holdings(&fx.core, fx.vault).is_empty());
}

#[test]
fn an_update_changes_only_what_it_names_and_a_blank_clears() {
    let mut fx = setup();
    let id = fx.id(create(etf("10", Some(100_000)), &half_each()));
    fx.run(update(
        id,
        HoldingPatch {
            quantity: Some(decimal("12.5")),
            ..HoldingPatch::default()
        },
    ));
    let mut expected = etf("12.5", Some(100_000));
    assert_eq!(only(&fx).details, expected);
    fx.run(update(
        id,
        HoldingPatch {
            isin: Some(String::new()),
            invested: Some(None),
            owners: Some(owners(&[("elisa", 10_000)])),
            ..HoldingPatch::default()
        },
    ));
    expected.isin = None;
    expected.invested = None;
    let view = only(&fx);
    assert_eq!(view.details, expected);
    assert_eq!(view.owners, owners(&[("elisa", 10_000)]));
    refused_with(
        &mut fx,
        update(id, HoldingPatch::default()),
        &DomainError::InvalidCommand("nothing to update".to_string()),
    );
}

#[test]
fn the_latest_day_gives_the_price_and_a_day_keeps_its_last_one() {
    let mut fx = setup();
    let id = fx.id(create(etf("2.5", None), &half_each()));
    fx.run(price_on(id, 10, "100"));
    fx.run(price_on(id, 12, "110.55"));
    fx.run(price_on(id, 12, "120.55"));
    // An older day arriving late does not take over.
    fx.run(price_on(id, 11, "1"));
    assert_eq!(only(&fx).price.unwrap().price, decimal("120.55"));
    assert_eq!(only(&fx).value, Some(30_138));
    let on = |d| Command::RemoveHoldingPrice {
        holding_id: id,
        date: day(2026, 6, d),
    };
    fx.run(on(12));
    assert_eq!(only(&fx).price.unwrap().date, day(2026, 6, 11));
    refused_as(&mut fx, "gone", "invalid_command", on(12));
    fx.run(on(11));
    fx.run(on(10));
    assert_eq!(only(&fx).value, None);
}

#[test]
fn a_value_above_the_ceiling_is_refused_from_either_side() {
    let mut fx = setup();
    let id = fx.id(create(etf("1000", None), &half_each()));
    refused_as(
        &mut fx,
        "price",
        "invalid_amount",
        price_on(id, 1, "100000.01"),
    );
    refused_as(
        &mut fx,
        "overflow",
        "invalid_amount",
        price_on(id, 1, "999999999999"),
    );
    fx.run(price_on(id, 1, "100000"));
    let more = HoldingPatch {
        quantity: Some(decimal("1000.1")),
        ..HoldingPatch::default()
    };
    refused_as(&mut fx, "quantity", "invalid_amount", update(id, more));
}

/// Undo of a creation and of a delete: the same holding comes back, archived
/// if it was, with its prices.
#[test]
fn a_deleted_holding_comes_back_as_it_was() {
    let mut fx = setup();
    let id = fx.id(create(etf("3", Some(1)), &half_each()));
    fx.run(price_on(id, 5, "7"));
    let delete = || Command::DeleteHolding { holding_id: id };
    let restore = || Command::RestoreHolding { holding_id: id };
    for archived in [false, true] {
        if archived {
            fx.run(Command::ArchiveHolding { holding_id: id });
        }
        let before = only(&fx);
        assert_eq!(before.archived, archived);
        fx.run(delete());
        assert!(holdings(&fx.core, fx.vault).is_empty());
        assert_eq!(summary(&fx.core, fx.vault).household.investments, 0);
        refused_as(&mut fx, "deleted", "not_found", delete());
        refused_as(
            &mut fx,
            "deleted",
            "not_found",
            Command::ArchiveHolding { holding_id: id },
        );
        fx.run(restore());
        assert_eq!(only(&fx), before);
    }
    fx.run(restore());
    refused_as(&mut fx, "active", "invalid_command", restore());
}

/// A price asked for before the news of an archiving or a delete arrived is
/// taken, not refused.
#[test]
fn a_late_price_is_no_error_on_a_holding_that_is_gone() {
    let mut fx = setup();
    let id = fx.id(create(etf("3", None), &half_each()));
    fx.run(Command::ArchiveHolding { holding_id: id });
    fx.run(price_on(id, 5, "7"));
    refused_as(
        &mut fx,
        "archived",
        "invalid_command",
        update(
            id,
            HoldingPatch {
                note: Some("x".to_string()),
                ..HoldingPatch::default()
            },
        ),
    );
    fx.run(Command::DeleteHolding { holding_id: id });
    fx.run(price_on(id, 6, "8"));
    refused_as(
        &mut fx,
        "unknown",
        "not_found",
        price_on(Uuid::nil(), 6, "8"),
    );
    let theirs = create_vault(&mut fx.core, "alice", "Other");
    assert!(try_run(&mut fx.core, theirs, price_on(id, 6, "8")).is_err());
}

/// The people's figures sum to the household's, each holding's parts to the
/// whole, and a replay gives the same, over random commands.
#[test]
fn the_figures_add_up_and_a_replay_gives_the_same() {
    for seed in 0..40 {
        let mut rng = Gen::new(seed);
        let mut fx = setup();
        fx.run(Command::Income(entry(123_457, None, None, None, T0)));
        let mut ids = Vec::new();
        for step in 0..30 {
            let quantity = format!("{}.{:08}", rng.below(50), rng.below(100_000_000));
            let share = u32::try_from(rng.range(1, 9_999)).unwrap();
            let list = owners(&[("matteo", share), ("elisa", 10_000 - share)]);
            let invested = rng.chance(60).then(|| rng.range(0, 1_000_000));
            if ids.is_empty() || rng.chance(20) {
                ids.push(fx.id(create(etf(&quantity, invested), &list)));
                continue;
            }
            let holding_id = *rng.pick(&ids);
            let command = match rng.below(6) {
                0 => update(
                    holding_id,
                    HoldingPatch {
                        quantity: Some(decimal(&quantity)),
                        invested: Some(invested),
                        owners: Some(list),
                        ..HoldingPatch::default()
                    },
                ),
                1 => Command::ArchiveHolding { holding_id },
                2 => Command::RestoreHolding { holding_id },
                3 => Command::DeleteHolding { holding_id },
                _ => price_on(
                    holding_id,
                    i8::try_from(rng.range(1, 28)).unwrap(),
                    &format!("{}.{:03}", rng.below(900), step),
                ),
            };
            // A refusal (archived twice, gone) changes nothing.
            let before = vault_state(&fx.core, fx.vault);
            if fx.try_run(command).is_err() {
                assert_eq!(vault_state(&fx.core, fx.vault), before);
            }
        }

        let views = holdings(&fx.core, fx.vault);
        let figures = summary(&fx.core, fx.vault);
        let counted: Vec<_> = views
            .iter()
            .filter(|h| !h.archived)
            .filter_map(|h| Some((h, h.value?)))
            .collect();
        let value: i64 = counted.iter().map(|(_, value)| value).sum();
        let known = || {
            counted
                .iter()
                .filter_map(|(h, v)| Some((h.details.invested?, v)))
        };
        let invested: i64 = known().map(|(cost, _)| cost).sum();
        let house = figures.household;
        assert_eq!(house.investments, value);
        assert_eq!(house.invested, invested);
        assert_eq!(
            house.investment_gain,
            known().map(|(_, value)| value).sum::<i64>() - invested
        );
        assert_eq!(house.net_worth, 123_457 + value);
        assert_eq!(house.liquid_net_worth, 123_457);
        let sum = |f: fn(&WealthTotals) -> i64| -> i64 {
            figures.people.iter().map(|p| f(&p.totals)).sum()
        };
        assert_eq!(sum(|t| t.investments), house.investments);
        assert_eq!(sum(|t| t.invested), house.invested);
        assert_eq!(sum(|t| t.investment_gain), house.investment_gain);
        assert_eq!(sum(|t| t.net_worth), house.net_worth);
        for (holding, value) in &counted {
            let parts: Vec<_> = figures
                .people
                .iter()
                .flat_map(|p| &p.holdings)
                .filter(|part| part.holding_id == holding.id)
                .collect();
            assert_eq!(parts.iter().map(|p| p.value_part).sum::<i64>(), *value);
            assert_eq!(
                parts.iter().map(|p| p.invested_part).sum::<Option<i64>>(),
                holding.details.invested
            );
        }

        let fresh = replayed(&fx.core, fx.vault);
        assert_eq!(holdings(&fresh, fx.vault), views);
        assert_eq!(summary(&fresh, fx.vault), figures);
    }
}
