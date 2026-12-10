//! Asset commands and the `assets()` query.

use rusqlite::Transaction;
use uuid::Uuid;

use crate::{
    CommandEnvelope, Core, Result,
    asset::{AssetKind, AssetPatch, AssetView, OwnerShare},
};

use super::not_implemented;

/// Borrowed view of `Command::CreateAsset`.
#[expect(dead_code, reason = "read once the asset rules are written")]
pub(super) struct AssetSpec<'a> {
    pub kind: AssetKind,
    pub name: &'a str,
    pub note: Option<&'a str>,
    pub value: i64,
    pub acquired_on: jiff::civil::Date,
    pub owners: &'a [OwnerShare],
}

pub(super) fn create_asset(
    _tx: &Transaction<'_>,
    _env: &CommandEnvelope,
    _spec: &AssetSpec<'_>,
    _now: i64,
) -> Result<Uuid> {
    Err(not_implemented())
}

pub(super) fn update_asset(
    _tx: &Transaction<'_>,
    _env: &CommandEnvelope,
    _asset_id: Uuid,
    _patch: &AssetPatch,
) -> Result<()> {
    Err(not_implemented())
}

pub(super) fn archive_asset(
    _tx: &Transaction<'_>,
    _env: &CommandEnvelope,
    _asset_id: Uuid,
    _now: i64,
) -> Result<()> {
    Err(not_implemented())
}

pub(super) fn restore_asset(
    _tx: &Transaction<'_>,
    _env: &CommandEnvelope,
    _asset_id: Uuid,
) -> Result<()> {
    Err(not_implemented())
}

impl Core {
    /// Every asset of the vault, archived included, by name (case aside),
    /// then by id.
    pub fn assets(&self, vault_id: Uuid) -> Result<Vec<AssetView>> {
        let _ = vault_id;
        Err(not_implemented())
    }
}
