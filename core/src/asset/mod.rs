//! Homes, and later other assets, that the vault's people own. An asset is
//! worth the deed price the user typed, never a market value; who owns it is
//! a list of [`OwnerShare`]s in basis points. Derived figures (equity, each
//! person's part) are worked out at read time by [`crate::wealth`].

use jiff::civil::Date;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::store::str_enum;

/// The whole of an asset or a loan, in basis points: 100%.
pub const FULL_SHARE_BP: u32 = 10_000;
/// The most owners an asset or a loan lists.
pub const MAX_OWNERS: usize = 8;

/// One owner's share. Valid lists have 1..=[`MAX_OWNERS`] entries, each
/// `person` trimmed, non-blank and named once, each `share_bp` in
/// `1..=FULL_SHARE_BP`, the shares summing to exactly [`FULL_SHARE_BP`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct OwnerShare {
    pub person: String,
    pub share_bp: u32,
}

/// What an asset is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum AssetKind {
    Home,
}

// `assets.kind`.
str_enum!(AssetKind {
    Home => "home",
});

/// The fields `UpdateAsset` can change. `None` leaves the field as it is; a
/// blank `name` is refused, a blank `note` clears it, `owners` replaces the
/// whole list.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct AssetPatch {
    #[uniffi(default = None)]
    pub name: Option<String>,
    #[uniffi(default = None)]
    pub note: Option<String>,
    /// The deed price, minor units, `> 0`.
    #[uniffi(default = None)]
    pub value: Option<i64>,
    #[uniffi(default = None)]
    #[serde(default, with = "crate::when::serde_date::option")]
    pub acquired_on: Option<Date>,
    #[uniffi(default = None)]
    pub owners: Option<Vec<OwnerShare>>,
}

impl AssetPatch {
    /// A patch that carries no field at all changes nothing.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.name.is_none()
            && self.note.is_none()
            && self.value.is_none()
            && self.acquired_on.is_none()
            && self.owners.is_none()
    }
}

/// An asset as the UI sees it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AssetView {
    pub id: Uuid,
    pub kind: AssetKind,
    pub name: String,
    pub note: Option<String>,
    /// The deed price, minor units.
    pub value: i64,
    /// The deed date: the asset counts from it on.
    pub acquired_on: Date,
    /// As the commands set them, in their order.
    pub owners: Vec<OwnerShare>,
    pub archived: bool,
    pub created_by: String,
}

/// `owners` trimmed, or why they are not a valid list: 1..=[`MAX_OWNERS`]
/// entries, each person non-blank and named once, each share in
/// `1..=FULL_SHARE_BP`, the shares summing to exactly [`FULL_SHARE_BP`].
pub(crate) fn normalize_owners(owners: &[OwnerShare]) -> crate::Result<Vec<OwnerShare>> {
    let invalid = |message: String| crate::DomainError::invalid_command(message);
    if owners.is_empty() || owners.len() > MAX_OWNERS {
        return Err(invalid(format!("owners must be 1..={MAX_OWNERS}")));
    }
    let mut out: Vec<OwnerShare> = Vec::with_capacity(owners.len());
    let mut total = 0_u32;
    for owner in owners {
        let person = owner.person.trim();
        if person.is_empty() {
            return Err(invalid("an owner must have a name".to_string()));
        }
        if out.iter().any(|seen| seen.person == person) {
            return Err(invalid(format!("{person} is named twice among the owners")));
        }
        if !(1..=FULL_SHARE_BP).contains(&owner.share_bp) {
            return Err(invalid(format!("a share must be 1..={FULL_SHARE_BP}")));
        }
        total += owner.share_bp;
        out.push(OwnerShare {
            person: person.to_string(),
            share_bp: owner.share_bp,
        });
    }
    if total != FULL_SHARE_BP {
        return Err(invalid(format!("the shares must sum to {FULL_SHARE_BP}")));
    }
    Ok(out)
}
