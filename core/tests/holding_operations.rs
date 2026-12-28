//! Acceptance tests and invariants for the purchases and sales of an
//! investment and for its savings plan: what they make of its quantity and its
//! cost, what each command refuses, the installments due, and the log
//! replayed.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::*;
use jiff::civil::Date;
use sparagne_core::{
    Command, ExactDecimal, HoldingDetails, HoldingInstallments, HoldingKind, HoldingOperation,
    HoldingPatch, HoldingPlan, HoldingPrice, HoldingSource, HoldingView, OperationKind,
    OperationMoney, loan::MAX_LOAN_AMOUNT,
};
use uuid::Uuid;

fn decimal(text: &str) -> ExactDecimal {
    ExactDecimal::parse(text).unwrap()
}

fn position(quantity: &str, invested: Option<i64>) -> Command {
    Command::CreateHolding {
        details: HoldingDetails {
            holding_kind: HoldingKind::Etf,
            name: "All World".to_string(),
            isin: None,
            symbol: None,
            coin_id: None,
            quantity: decimal(quantity),
            invested,
            note: None,
        },
        owners: owners(&[("alice", 10_000)]),
    }
}

fn operation(kind: OperationKind, d: i8, quantity: &str, amount: i64) -> HoldingOperation {
    HoldingOperation {
        operation_kind: kind,
        date: day(2026, 6, d),
        quantity: decimal(quantity),
        money: OperationMoney::Total { amount },
        fee: 0,
        note: None,
        external_ref: None,
    }
}

fn buy(d: i8, quantity: &str, amount: i64) -> HoldingOperation {
    operation(OperationKind::Buy, d, quantity, amount)
}

fn sell(d: i8, quantity: &str, amount: i64) -> HoldingOperation {
    operation(OperationKind::Sell, d, quantity, amount)
}

fn add(holding_id: Uuid, operation: HoldingOperation) -> Command {
    Command::AddHoldingOperation {
        holding_id,
        operation,
        plan_date: None,
    }
}

fn confirm(holding_id: Uuid, date: Date, operation: HoldingOperation) -> Command {
    Command::AddHoldingOperation {
        holding_id,
        operation,
        plan_date: Some(date),
    }
}

fn skip(holding_id: Uuid, date: Date) -> Command {
    Command::SkipHoldingInstallment { holding_id, date }
}

fn plan(amount: i64, plan_day: u8, start_date: Date) -> HoldingPlan {
    HoldingPlan {
        amount,
        day: plan_day,
        start_date,
        end_date: None,
        paused_from: None,
    }
}

fn set_plan(holding_id: Uuid, plan: HoldingPlan) -> Command {
    Command::SetHoldingPlan {
        holding_id,
        plan: Some(plan),
    }
}

fn only(fx: &Fx) -> HoldingView {
    let mut all = fx.core.holdings(fx.vault).unwrap();
    assert_eq!(all.len(), 1);
    all.remove(0)
}

fn figures(fx: &Fx) -> (String, Option<i64>, Option<i64>) {
    let view = only(fx);
    (view.quantity.to_string(), view.invested, view.realised)
}

fn is(
    quantity: &str,
    invested: Option<i64>,
    realised: Option<i64>,
) -> (String, Option<i64>, Option<i64>) {
    (quantity.to_string(), invested, realised)
}

fn installments(fx: &Fx, today: Date) -> HoldingInstallments {
    let mut all = fx.core.holding_installments(fx.vault, today).unwrap();
    assert_eq!(all.len(), 1);
    all.remove(0)
}

#[test]
fn purchases_count_on_top_of_the_typed_totals() {
    let mut fx = setup();
    let id = fx.id(position("10", Some(100_000)));
    assert_eq!(figures(&fx), is("10", Some(100_000), None));
    let mut first = buy(5, "2.5", 25_050);
    first.fee = 99;
    fx.run(add(id, first));
    assert_eq!(figures(&fx), is("12.5", Some(125_149), None));
    // The typed totals are still there, to correct on their own.
    assert_eq!(only(&fx).details.quantity, decimal("10"));
    fx.run(Command::UpdateHolding {
        holding_id: id,
        patch: HoldingPatch {
            quantity: Some(decimal("0")),
            ..HoldingPatch::default()
        },
    });
    // What was paid for none of them is no cost of the others.
    assert_eq!(figures(&fx), is("2.5", Some(25_149), None));
    let price = Command::SetHoldingPrice {
        holding_id: id,
        price: HoldingPrice {
            date: day(2026, 6, 6),
            price: decimal("101"),
            source: HoldingSource::Manual,
        },
    };
    fx.run(price);
    let wealth = fx.core.wealth_summary(fx.vault, day(2026, 6, 6)).unwrap();
    assert_eq!(wealth.household.investments, 25_250);
    assert_eq!(wealth.household.investment_gain, 101);
}

#[test]
fn a_cost_not_known_stays_unknown_until_all_of_it_is_sold() {
    let mut fx = setup();
    let id = fx.id(position("10", None));
    fx.run(add(id, buy(1, "10", 100_000)));
    assert_eq!(figures(&fx), is("20", None, None));
    fx.run(add(id, sell(2, "20", 300_000)));
    assert_eq!(figures(&fx), is("0", Some(0), None));
    fx.run(add(id, buy(3, "1", 9_000)));
    fx.run(add(id, sell(4, "1", 9_500)));
    // One sale of two is known: their sum is not.
    let view = only(&fx);
    assert_eq!(view.realised, None);
    assert_eq!(view.operations[1].realised, None);
    assert_eq!(view.operations[3].realised, Some(500));
}

#[test]
fn a_sale_takes_away_its_part_of_the_average_cost() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    fx.run(add(id, buy(1, "10", 100_000)));
    fx.run(add(id, buy(2, "10", 120_000)));
    let mut first = sell(3, "5", 60_000);
    first.fee = 100;
    fx.run(add(id, first));
    // 11,00 each on average: 550,00 of cost for 599,00.
    assert_eq!(figures(&fx), is("15", Some(165_000), Some(4_900)));
    // Bought before the sale, told after it.
    fx.run(add(id, buy(2, "2", 22_000)));
    assert_eq!(figures(&fx), is("17", Some(187_000), Some(4_900)));
    // A day's purchases come before its sales, whatever the order typed.
    fx.run(add(id, sell(3, "16", 176_000)));
    refused_as(
        &mut fx,
        "one more",
        "invalid_command",
        add(id, sell(3, "2", 1)),
    );
    fx.run(add(id, buy(3, "1", 11_000)));
    fx.run(add(id, sell(3, "2", 1)));
    assert_eq!(only(&fx).quantity, decimal("0"));
}

#[test]
fn either_figure_typed_gives_the_other() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    fx.run(add(id, buy(1, "0.734213", 10_000)));
    let mut unit = buy(2, "0.734213", 0);
    unit.money = OperationMoney::Unit {
        price: decimal("136.2003"),
    };
    fx.run(add(id, unit.clone()));
    let view = only(&fx);
    let [total, by_price] = view.operations.as_slice() else {
        panic!("{view:?}");
    };
    assert_eq!(total.amount, 10_000);
    assert_eq!(total.unit_price, decimal("136.200257963289"));
    for one in [total, by_price] {
        assert_eq!(
            one.operation.quantity.cents_at(one.unit_price),
            Some(10_000)
        );
    }
    // Kept as typed, to be edited as typed.
    assert_eq!(by_price.operation, unit);
}

#[test]
fn a_bad_operation_is_refused() {
    let mut fx = setup();
    let id = fx.id(position("1", Some(100)));
    let with = |change: fn(&mut HoldingOperation)| {
        let mut operation = buy(1, "1", 100);
        change(&mut operation);
        add(id, operation)
    };
    for (command, code) in [
        (with(|o| o.quantity = decimal("0")), "invalid_command"),
        (with(|o| o.fee = -1), "invalid_amount"),
        (
            with(|o| o.money = OperationMoney::Total { amount: -1 }),
            "invalid_amount",
        ),
        (
            with(|o| {
                o.money = OperationMoney::Total {
                    amount: MAX_LOAN_AMOUNT + 1,
                }
            }),
            "invalid_amount",
        ),
        (
            with(|o| {
                o.quantity = decimal("999999999999");
                o.money = OperationMoney::Unit {
                    price: decimal("999999999999"),
                };
            }),
            "invalid_amount",
        ),
        (
            with(|o| o.quantity = decimal("0.000000000001")),
            "invalid_amount",
        ),
        (
            with(|o| {
                o.money = OperationMoney::Total {
                    amount: MAX_LOAN_AMOUNT,
                }
            }),
            "invalid_amount",
        ),
        (add(id, sell(1, "1.1", 1)), "invalid_command"),
        (add(Uuid::nil(), buy(1, "1", 1)), "not_found"),
        (
            confirm(id, day(2026, 6, 1), sell(1, "1", 1)),
            "invalid_command",
        ),
        (set_plan(id, plan(0, 1, day(2026, 1, 1))), "invalid_amount"),
        (set_plan(id, plan(1, 0, day(2026, 1, 1))), "invalid_command"),
        (
            set_plan(id, plan(1, 32, day(2026, 1, 1))),
            "invalid_command",
        ),
    ] {
        let what = format!("{command:?}");
        refused_as(&mut fx, &what, code, command);
    }
    fx.run(Command::ArchiveHolding { holding_id: id });
    let start = day(2026, 1, 1);
    for command in [
        add(id, buy(1, "1", 1)),
        set_plan(id, plan(1, 1, start)),
        skip(id, start),
    ] {
        refused_as(&mut fx, "archived", "invalid_command", command);
    }
}

#[test]
fn a_purchase_stays_while_a_sale_needs_it() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    let bought = fx.id(add(id, buy(1, "2", 200)));
    let sold = fx.id(add(id, sell(2, "2", 300)));
    let on = |operation_id| Command::RemoveHoldingOperation {
        holding_id: id,
        operation_id,
    };
    let back = |operation_id| Command::RestoreHoldingOperation {
        holding_id: id,
        operation_id,
    };
    let edit = |operation| Command::UpdateHoldingOperation {
        holding_id: id,
        operation_id: bought,
        operation,
    };
    refused_as(&mut fx, "needed", "invalid_command", on(bought));
    refused_as(&mut fx, "fewer", "invalid_command", edit(buy(1, "1", 200)));
    refused_as(&mut fx, "later", "invalid_command", edit(buy(3, "2", 200)));
    refused_as(&mut fx, "same", "invalid_command", edit(buy(1, "2", 200)));
    fx.run(on(sold));
    fx.run(on(bought));
    assert_eq!(figures(&fx), is("0", None, None));
    refused_as(&mut fx, "twice", "not_found", on(bought));
    refused_as(&mut fx, "nothing to sell", "invalid_command", back(sold));
    fx.run(back(bought));
    refused_as(&mut fx, "not removed", "not_found", back(bought));
    fx.run(edit(buy(2, "2", 250)));
    fx.run(back(sold));
    assert_eq!(figures(&fx), is("0", Some(0), Some(50)));
}

#[test]
fn a_brokers_reference_is_taken_once() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    let mut first = buy(1, "2", 200);
    first.external_ref = Some(" A1 ".to_string());
    first.note = Some(" ".to_string());
    let one = fx.id(add(id, first.clone()));
    let held = &only(&fx).operations[0].operation;
    assert_eq!(held.external_ref.as_deref(), Some("A1"));
    assert_eq!(held.note, None);
    refused_as(&mut fx, "again", "already_exists", add(id, first.clone()));
    fx.run(Command::RemoveHoldingOperation {
        holding_id: id,
        operation_id: one,
    });
    fx.run(add(id, first));
    let restore = Command::RestoreHoldingOperation {
        holding_id: id,
        operation_id: one,
    };
    refused_as(&mut fx, "both", "already_exists", restore);
}

#[test]
fn a_plan_proposes_each_month_until_it_is_recorded_or_skipped() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    assert!(
        fx.core
            .holding_installments(fx.vault, day(2026, 6, 1))
            .unwrap()
            .is_empty()
    );
    let monthly = plan(10_000, 31, day(2026, 1, 15));
    fx.run(set_plan(id, monthly));
    let on = |fx: &Fx, m, d| installments(fx, day(2026, m, d)).due;
    assert!(on(&fx, 1, 30).is_empty());
    // Clamped to the end of the shorter months, and never drifting.
    let (jan, feb, mar) = (day(2026, 1, 31), day(2026, 2, 28), day(2026, 3, 31));
    let found = installments(&fx, mar);
    assert_eq!(found.due, [jan, feb, mar]);
    assert_eq!(found.next, Some(day(2026, 4, 30)));

    let recorded = fx.id(confirm(id, feb, buy(2, "1", 10_000)));
    assert_eq!(on(&fx, 3, 31), [jan, mar]);
    fx.run(skip(id, jan));
    assert_eq!(on(&fx, 3, 31), [mar]);
    for decided in [jan, feb] {
        let again = confirm(id, decided, buy(2, "1", 10_000));
        refused_as(&mut fx, "recorded twice", "already_exists", again);
        refused_as(
            &mut fx,
            "skipped twice",
            "already_exists",
            skip(id, decided),
        );
    }
    // Another day of the month makes nothing decided due again.
    fx.run(set_plan(id, plan(20_000, 10, day(2026, 1, 1))));
    assert_eq!(on(&fx, 3, 31), [day(2026, 3, 10)]);

    // Undone, both are due again.
    fx.run(Command::RemoveHoldingOperation {
        holding_id: id,
        operation_id: recorded,
    });
    let reopen = || Command::ReopenHoldingInstallment {
        holding_id: id,
        date: jan,
    };
    fx.run(reopen());
    refused_as(&mut fx, "not skipped", "invalid_command", reopen());
    assert_eq!(on(&fx, 3, 9), [day(2026, 1, 10), day(2026, 2, 10)]);
    // Skipped since: the purchase cannot come back as that installment.
    fx.run(skip(id, day(2026, 2, 10)));
    let restore = Command::RestoreHoldingOperation {
        holding_id: id,
        operation_id: recorded,
    };
    refused_as(&mut fx, "decided since", "already_exists", restore);
}

#[test]
fn a_paused_plan_keeps_what_was_due_before() {
    let mut fx = setup();
    let id = fx.id(position("0", None));
    let mut monthly = plan(10_000, 5, day(2026, 1, 1));
    monthly.paused_from = Some(day(2026, 3, 5));
    fx.run(set_plan(id, monthly));
    let found = installments(&fx, day(2026, 6, 30));
    assert_eq!(found.due, [day(2026, 1, 5), day(2026, 2, 5)]);
    assert_eq!(found.next, None);
    monthly.paused_from = None;
    monthly.end_date = Some(day(2026, 4, 30));
    fx.run(set_plan(id, monthly));
    let found = installments(&fx, day(2026, 6, 30));
    assert_eq!(found.due.len(), 4);
    assert_eq!(found.next, None);

    fx.run(Command::ArchiveHolding { holding_id: id });
    assert!(
        fx.core
            .holding_installments(fx.vault, day(2026, 6, 30))
            .unwrap()
            .is_empty()
    );
    fx.run(Command::RestoreHolding { holding_id: id });
    fx.run(Command::SetHoldingPlan {
        holding_id: id,
        plan: None,
    });
    assert_eq!(only(&fx).plan, None);
}

/// Over random commands: every command taken back leaves what there was, a
/// refusal nothing, the quantity is what was bought less what was sold, the
/// money in is the cost held and the cost sold, and a replay gives the same.
#[test]
fn the_figures_hold_and_every_command_can_be_taken_back() {
    for seed in 0..40 {
        let mut rng = Gen::new(seed);
        let mut fx = setup();
        let holding_id = fx.id(position("3", Some(30_000)));
        for _ in 0..40 {
            let before = only(&fx);
            let quantity = format!("{}.{:06}", rng.below(6), rng.below(1_000_000));
            let d = i8::try_from(rng.range(1, 28)).unwrap();
            let mut typed = if rng.chance(65) {
                buy(d, &quantity, rng.range(0, 90_000))
            } else {
                sell(d, &quantity, rng.range(0, 90_000))
            };
            typed.fee = rng.range(0, 200);
            if rng.chance(40) {
                let price = decimal(&format!("{}.{:03}", rng.below(300), rng.below(1_000)));
                typed.money = OperationMoney::Unit { price };
            }
            let month = i8::try_from(rng.range(1, 12)).unwrap();
            let due = day(2026, month, d);
            let held =
                (!before.operations.is_empty()).then(|| rng.pick(&before.operations).clone());
            let (command, undo) = match (rng.below(6), held) {
                (0, Some(held)) => (
                    Command::RemoveHoldingOperation {
                        holding_id,
                        operation_id: held.id,
                    },
                    Command::RestoreHoldingOperation {
                        holding_id,
                        operation_id: held.id,
                    },
                ),
                (1, Some(held)) => (
                    Command::UpdateHoldingOperation {
                        holding_id,
                        operation_id: held.id,
                        operation: typed,
                    },
                    Command::UpdateHoldingOperation {
                        holding_id,
                        operation_id: held.id,
                        operation: held.operation,
                    },
                ),
                (2, _) => (
                    set_plan(holding_id, plan(rng.range(1, 9_999), 7, due)),
                    Command::SetHoldingPlan {
                        holding_id,
                        plan: before.plan,
                    },
                ),
                (3, _) => (
                    skip(holding_id, due),
                    Command::ReopenHoldingInstallment {
                        holding_id,
                        date: due,
                    },
                ),
                (kind, _) => {
                    let command = Command::AddHoldingOperation {
                        holding_id,
                        operation: typed,
                        plan_date: (kind == 4).then_some(due),
                    };
                    let state = vault_state(&fx.core, fx.vault);
                    let Ok(receipt) = fx.try_run(command.clone()) else {
                        assert_eq!(vault_state(&fx.core, fx.vault), state);
                        continue;
                    };
                    let operation_id = receipt.result_id.unwrap();
                    fx.run(Command::RemoveHoldingOperation {
                        holding_id,
                        operation_id,
                    });
                    assert_eq!(only(&fx), before);
                    fx.run(Command::RestoreHoldingOperation {
                        holding_id,
                        operation_id,
                    });
                    continue;
                }
            };
            let state = vault_state(&fx.core, fx.vault);
            if fx.try_run(command.clone()).is_err() {
                assert_eq!(vault_state(&fx.core, fx.vault), state);
                continue;
            }
            fx.run(undo);
            assert_eq!(only(&fx), before, "{command:?}");
            fx.run(command);
        }

        let view = only(&fx);
        let sum = |kind| {
            view.operations
                .iter()
                .filter(|o| o.operation.operation_kind == kind)
                .fold(decimal("0"), |sum, o| {
                    sum.plus(o.operation.quantity).unwrap()
                })
        };
        let bought = decimal("3").plus(sum(OperationKind::Buy)).unwrap();
        assert_eq!(
            bought.minus(sum(OperationKind::Sell)).unwrap(),
            view.quantity
        );
        let (mut paid, mut cashed) = (30_000, 0);
        for one in &view.operations {
            match one.operation.operation_kind {
                OperationKind::Buy => paid += one.amount + one.operation.fee,
                OperationKind::Sell => cashed += one.amount - one.operation.fee,
            }
        }
        // Nothing lost to rounding: what went in is still held or was sold.
        assert_eq!(
            paid - (cashed - view.realised.unwrap_or(0)),
            view.invested.unwrap()
        );

        let fresh = replayed(&fx.core, fx.vault);
        assert_eq!(fresh.holdings(fx.vault).unwrap(), [view]);
        let today = day(2026, 12, 31);
        assert_eq!(
            fresh.holding_installments(fx.vault, today).unwrap(),
            fx.core.holding_installments(fx.vault, today).unwrap()
        );
    }
}
