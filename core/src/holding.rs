//! Investments the vault's people hold: ETFs, crypto and other securities,
//! each a quantity and the dated prices it was seen at. They live apart from
//! the ledger, like the homes: buying one is no movement. What each person's
//! part is worth is worked out at read time by [`crate::wealth`].
//!
//! A holding starts from the totals typed in its details; the purchases and
//! sales recorded since count on top of them, at the average cost.

use std::collections::HashSet;

use jiff::civil::Date;
use serde::{Deserialize, Deserializer, Serialize};

use uuid::Uuid;

use crate::{
    DomainError, Result,
    asset::OwnerShare,
    decimal::ExactDecimal,
    loan::{MAX_LOAN_AMOUNT, check},
    recurring::{Frequency, Schedule},
    refuse_if,
    store::str_enum,
};

/// What a holding is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum HoldingKind {
    Etf,
    Crypto,
    /// A share, a bond, a fund, a derivative.
    Security,
}

// `holdings.kind`.
str_enum!(HoldingKind {
    Etf => "etf",
    Crypto => "crypto",
    Security => "security",
});

/// Where a price comes from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum HoldingSource {
    /// Typed by hand.
    Manual,
    /// The app's price service.
    PriceService,
}

// `holding_prices.source`.
str_enum!(HoldingSource {
    Manual => "manual",
    PriceService => "price_service",
});

/// What the commands say of a holding, owners and prices aside. Texts are
/// trimmed, and a blank one is none.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct HoldingDetails {
    pub holding_kind: HoldingKind,
    /// Not blank.
    pub name: String,
    /// Two letters, nine letters or digits and a digit, in any case.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub isin: Option<String>,
    /// The ticker: `BTC`, `VWCE`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub symbol: Option<String>,
    /// Its id at the price service of its kind, which gives its prices: a
    /// coin's id at CoinGecko (`bitcoin`), a listing's symbol at Yahoo Finance
    /// (`VWCE.DE`) for the other kinds. `None` for one nobody asks about.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub coin_id: Option<String>,
    /// How many were held before the first operation: all of them while there
    /// is none. [`HoldingView::quantity`] is how many there are now.
    pub quantity: ExactDecimal,
    /// What was paid for those in all, minor units, `0..=MAX_LOAN_AMOUNT`;
    /// `None` when unknown.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub invested: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub note: Option<String>,
}

/// The fields `UpdateHolding` can change. `None` leaves the field as it is; a
/// blank `name` is refused, any other blank text clears its field, `owners`
/// replaces the whole list.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct HoldingPatch {
    #[uniffi(default = None)]
    pub holding_kind: Option<HoldingKind>,
    #[uniffi(default = None)]
    pub name: Option<String>,
    #[uniffi(default = None)]
    pub isin: Option<String>,
    #[uniffi(default = None)]
    pub symbol: Option<String>,
    #[uniffi(default = None)]
    pub coin_id: Option<String>,
    #[uniffi(default = None)]
    pub quantity: Option<ExactDecimal>,
    /// `Some(None)`, a `null` in the JSON, makes the cost unknown again; left
    /// out of the JSON when `None`.
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "present_or_null"
    )]
    #[uniffi(default = None)]
    pub invested: Option<Option<i64>>,
    #[uniffi(default = None)]
    pub note: Option<String>,
    #[uniffi(default = None)]
    pub owners: Option<Vec<OwnerShare>>,
}

fn present_or_null<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<Option<Option<i64>>, D::Error> {
    Option::deserialize(deserializer).map(Some)
}

/// The price of one unit on a day, in euro.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct HoldingPrice {
    #[serde(with = "crate::when::serde_date")]
    pub date: Date,
    pub price: ExactDecimal,
    pub source: HoldingSource,
}

/// A purchase or a sale.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum OperationKind {
    Buy,
    Sell,
}

/// The money of an operation as it was typed, fee aside. The other figure
/// follows from the quantity and is never stored, so the two cannot disagree.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "basis", rename_all = "snake_case")]
pub enum OperationMoney {
    /// Each one's price, in euro: the amount is the quantity at it, half a
    /// cent up.
    Unit { price: ExactDecimal },
    /// All of them, minor units, `0..=MAX_LOAN_AMOUNT`: the price of one is
    /// worked out to the twelfth decimal ([`ExactDecimal::price_of`]).
    Total { amount: i64 },
}

/// A purchase or a sale of a holding. No movement: the ledger does not know
/// it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct HoldingOperation {
    pub operation_kind: OperationKind,
    #[serde(with = "crate::when::serde_date")]
    pub date: Date,
    /// More than 0.
    pub quantity: ExactDecimal,
    pub money: OperationMoney,
    /// Paid on top of a purchase, or kept out of a sale; minor units, `>= 0`.
    #[serde(default)]
    #[uniffi(default = 0)]
    pub fee: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub note: Option<String>,
    /// The broker's own name for it, which no other operation of the holding
    /// may have: how an import will know one it already read.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub external_ref: Option<String>,
}

impl HoldingOperation {
    /// All of them at their price, fee aside, in minor units.
    pub fn amount(&self) -> Result<i64> {
        let amount = match self.money {
            OperationMoney::Unit { price } => self.quantity.cents_at(price).ok_or_else(too_much)?,
            OperationMoney::Total { amount } => amount,
        };
        check::not_negative(amount, "amount")?;
        Ok(amount)
    }

    /// What one cost, as typed or worked out from the amount.
    pub fn unit_price(&self) -> Result<ExactDecimal> {
        match self.money {
            OperationMoney::Unit { price } => Ok(price),
            OperationMoney::Total { amount } => ExactDecimal::price_of(amount, self.quantity)
                .ok_or_else(|| {
                    DomainError::InvalidAmount("the price of one does not fit".to_string())
                }),
        }
    }

    pub(crate) fn validate(&self) -> Result<()> {
        refuse_if(self.quantity.is_zero(), "quantity must be > 0")?;
        check::not_negative(self.fee, "fee")?;
        self.amount()?;
        self.unit_price().map(|_| ())
    }
}

fn too_much() -> DomainError {
    DomainError::InvalidAmount(format!("amount must be at most {MAX_LOAN_AMOUNT}"))
}

/// An operation as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HoldingOperationView {
    pub id: Uuid,
    pub operation: HoldingOperation,
    /// The installment of the savings plan it is, by its due date.
    pub plan_date: Option<Date>,
    pub unit_price: ExactDecimal,
    /// Fee aside.
    pub amount: i64,
    /// What a sale made over the average cost of what it sold, fee off;
    /// `None` for a purchase, or when that cost is not known.
    pub realised: Option<i64>,
}

/// A savings plan: the same amount every month, bought by the broker. It
/// records nothing by itself; [`crate::Core::holding_installments`] says which
/// installments wait to be recorded or skipped.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct HoldingPlan {
    /// Of each installment, minor units, `0 < amount <= MAX_LOAN_AMOUNT`.
    pub amount: i64,
    /// 1..=31, clamped to the last day of shorter months.
    pub day: u8,
    #[serde(with = "crate::when::serde_date")]
    pub start_date: Date,
    #[serde(default, with = "crate::when::serde_date::option")]
    #[uniffi(default = None)]
    pub end_date: Option<Date>,
    /// Set while it is paused: no installment is due from this day on, the
    /// ones before still are.
    #[serde(default, with = "crate::when::serde_date::option")]
    #[uniffi(default = None)]
    pub paused_from: Option<Date>,
}

impl HoldingPlan {
    pub(crate) fn schedule(&self) -> Schedule {
        Schedule {
            frequency: Frequency::Monthly { day: self.day },
            interval: 1,
            start_date: self.start_date,
            end_date: self.end_date,
        }
    }

    pub(crate) fn validate(&self) -> Result<()> {
        check::amount(self.amount, "plan amount")?;
        self.schedule().validate()
    }

    /// The due dates up to `today` in no month of `decided`, and the next one
    /// after it unless the plan is paused or over.
    pub(crate) fn installments(
        &self,
        decided: &HashSet<PlanMonth>,
        today: Date,
    ) -> (Vec<Date>, Option<Date>) {
        let schedule = self.schedule();
        let waits =
            |date: &Date| !decided.contains(&plan_month(*date)) && !self.is_paused_on(*date);
        let due = schedule.due_until(today).into_iter().filter(waits);
        let next = match self.paused_from {
            Some(_) => None,
            None => schedule.occurrences().find(|d| *d > today && waits(d)),
        };
        (due.collect(), next)
    }

    fn is_paused_on(&self, date: Date) -> bool {
        self.paused_from.is_some_and(|from| date >= from)
    }
}

/// A plan has one installment a month, and it is known by the month: moving
/// the plan to another day makes nothing already decided due again.
pub(crate) type PlanMonth = (i16, i8);

pub(crate) fn plan_month(date: Date) -> PlanMonth {
    (date.year(), date.month())
}

/// The installments of an active holding's plan.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HoldingInstallments {
    pub holding_id: Uuid,
    pub plan: HoldingPlan,
    /// Neither recorded nor skipped, the oldest first; may be empty.
    pub due: Vec<Date>,
    /// The first still to come.
    pub next: Option<Date>,
}

/// What the operations make of a holding.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Tally {
    pub quantity: ExactDecimal,
    pub invested: Option<i64>,
    pub realised: Option<i64>,
}

/// Goes through `operations` in the order they count, writing what each sale
/// realised. A day's purchases come before its sales, then by id; the totals
/// typed in `details` before all.
///
/// The cost is the average one: a purchase adds its amount and its fee, a sale
/// takes away the part of the cost that goes with the part of the quantity
/// sold, half a cent up, and all of it with the last one. A sale of more than
/// is held is refused.
pub(crate) fn tally(
    details: &HoldingDetails,
    operations: &mut [HoldingOperationView],
) -> Result<Tally> {
    let mut held = details.quantity;
    if operations.is_empty() {
        return Ok(Tally {
            quantity: held,
            invested: details.invested,
            realised: None,
        });
    }
    // What was paid for things sold before the first operation is not the
    // cost of the ones bought since.
    let mut cost = if held.is_zero() {
        Some(0)
    } else {
        details.invested
    };
    operations.sort_by_key(|view| {
        let sale = view.operation.operation_kind == OperationKind::Sell;
        (view.operation.date, sale, view.id)
    });
    let (mut sold, mut realised) = (false, Some(0));
    for view in operations {
        let HoldingOperation { quantity, fee, .. } = view.operation;
        view.realised = None;
        match view.operation.operation_kind {
            OperationKind::Buy => {
                held = held.plus(quantity).ok_or_else(|| {
                    DomainError::InvalidAmount("the quantity does not fit".to_string())
                })?;
                cost = cost.map(|cost| cost + view.amount + fee);
                if let Some(cost) = cost {
                    check::not_negative(cost, "invested amount")?;
                }
            }
            OperationKind::Sell => {
                let left = held.minus(quantity).ok_or_else(|| {
                    DomainError::invalid_command("a sale of more than what is held")
                })?;
                let sold_cost = cost.and_then(|cost| quantity.share_of(held, cost));
                view.realised = sold_cost.map(|cost| view.amount - fee - cost);
                sold = true;
                realised = realised.zip(view.realised).map(|(sum, one)| sum + one);
                cost = if left.is_zero() {
                    Some(0)
                } else {
                    cost.zip(sold_cost).map(|(cost, sold)| cost - sold)
                };
                held = left;
            }
        }
    }
    Ok(Tally {
        quantity: held,
        invested: cost,
        realised: realised.filter(|_| sold),
    })
}

/// A holding as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HoldingView {
    pub id: Uuid,
    pub details: HoldingDetails,
    /// How many there are now: the details' and every operation since.
    pub quantity: ExactDecimal,
    /// What the ones held now cost, at the average cost once some were sold;
    /// `None` when it is not known.
    pub invested: Option<i64>,
    /// What the sales made in all; `None` without any, or when the cost of one
    /// is not known.
    pub realised: Option<i64>,
    /// In the order they count: by date, a day's purchases before its sales.
    pub operations: Vec<HoldingOperationView>,
    pub plan: Option<HoldingPlan>,
    /// The installments skipped, by due date.
    pub skipped: Vec<Date>,
    /// As the commands set them, in their order.
    pub owners: Vec<OwnerShare>,
    /// The price of the latest day, `None` before the first.
    pub price: Option<HoldingPrice>,
    /// The quantity held now at that price, minor units.
    pub value: Option<i64>,
    pub archived: bool,
    pub created_by: String,
}
