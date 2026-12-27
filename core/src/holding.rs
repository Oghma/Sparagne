//! Investments the vault's people hold: ETFs, crypto and other securities,
//! each a quantity and the dated prices it was seen at. They live apart from
//! the ledger, like the homes: buying one is no movement. What each person's
//! part is worth is worked out at read time by [`crate::wealth`].

use jiff::civil::Date;
use serde::{Deserialize, Deserializer, Serialize};
use uuid::Uuid;

use crate::{asset::OwnerShare, decimal::ExactDecimal, store::str_enum};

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

/// Who keeps a holding, or a price, up to date.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum HoldingSource {
    /// Typed by hand.
    Manual,
    /// Read from the holdings Scalable's own tool prints.
    Scalable,
    /// The app's price service. A price's only.
    PriceService,
}

// `holdings.source` and `holding_prices.source`.
str_enum!(HoldingSource {
    Manual => "manual",
    Scalable => "scalable",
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
    /// The coin's id at the price service, which gives its prices; `None`
    /// for one nobody asks about.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub coin_id: Option<String>,
    /// How many; 0 once sold.
    pub quantity: ExactDecimal,
    /// What was paid for them in all, minor units, `0..=MAX_LOAN_AMOUNT`;
    /// `None` when unknown.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub invested: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[uniffi(default = None)]
    pub note: Option<String>,
    /// Who keeps the quantity: `Manual` or `Scalable`.
    pub source: HoldingSource,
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
    pub source: Option<HoldingSource>,
    #[uniffi(default = None)]
    pub owners: Option<Vec<OwnerShare>>,
}

fn present_or_null<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<Option<i64>>, D::Error> {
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

/// A holding as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HoldingView {
    pub id: Uuid,
    pub details: HoldingDetails,
    /// As the commands set them, in their order.
    pub owners: Vec<OwnerShare>,
    /// The price of the latest day, `None` before the first.
    pub price: Option<HoldingPrice>,
    /// The quantity at that price, minor units.
    pub value: Option<i64>,
    pub archived: bool,
    pub created_by: String,
}
