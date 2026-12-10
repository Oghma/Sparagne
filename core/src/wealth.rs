//! Net worth on a day: the wallets, the homes at their deed price and the
//! loans' residual debt, for the household and for each person at their
//! owner shares. Every split is by largest remainder in `i128`, so each
//! person's figures sum exactly to the household's on every device.

use jiff::civil::Date;
use uuid::Uuid;

use crate::{Core, DomainError, Result};

/// One set of figures, minor units.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct WealthTotals {
    /// The active wallets' balances (a person's: their rows on them).
    pub liquidity: i64,
    /// The deed prices of the homes counted on the day.
    pub assets_value: i64,
    /// The residual of every active loan.
    pub debt: i64,
    /// The part of `debt` on loans linked to a counted home.
    pub house_debt: i64,
    /// `debt − house_debt`.
    pub other_debt: i64,
    /// `liquidity + assets_value − debt`.
    pub net_worth: i64,
    /// `liquidity − other_debt`; `net_worth` is it plus every home's equity.
    pub liquid_net_worth: i64,
}

/// A home counted on the day, whole.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HouseOverview {
    pub asset_id: Uuid,
    pub value: i64,
    /// The residual of the active loans linked to it.
    pub debt: i64,
    /// `value − debt`, negative when underwater.
    pub equity: i64,
    pub loan_ids: Vec<Uuid>,
}

/// One person's part of a home, at their owner share.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonPart {
    pub asset_id: Uuid,
    pub share_bp: u32,
    pub value_part: i64,
    pub debt_part: i64,
    pub equity_part: i64,
}

/// One person's part of a loan, at the loan's effective owner share.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonLoanPart {
    pub loan_id: Uuid,
    pub share_bp: u32,
    pub residual_part: i64,
    pub next_payment_part: Option<i64>,
}

/// One person's figures.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonWealth {
    pub person: String,
    pub totals: WealthTotals,
    pub houses: Vec<PersonPart>,
    pub loans: Vec<PersonLoanPart>,
}

/// The Patrimonio tab's figures on a day.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WealthSummary {
    pub household: WealthTotals,
    pub people: Vec<PersonWealth>,
    pub houses: Vec<HouseOverview>,
}

impl Core {
    /// The household's and each person's net worth on `today`, which comes
    /// from the caller (system timezone): the core never guesses one.
    pub fn wealth_summary(&self, vault_id: Uuid, today: Date) -> Result<WealthSummary> {
        let _ = (vault_id, today);
        Err(DomainError::InvalidCommand("not implemented".to_string()))
    }
}
