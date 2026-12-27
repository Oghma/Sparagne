//! Asset commands and the `assets()` query. Validation looks at the command
//! and the asset's own row only; what an asset is worth to each person is
//! worked out at read time.

use rusqlite::{Connection, OptionalExtension, Row, Transaction, params};
use uuid::Uuid;

use super::{normalize_name, normalize_note, parse_date};
use crate::{
    CommandEnvelope, Core, DomainError, Result,
    asset::{AssetKind, AssetPatch, AssetView, OwnerShare, normalize_owners},
    loan::MAX_LOAN_AMOUNT,
    store::{parse_column, query_all},
    when,
};

/// Borrowed view of `Command::CreateAsset`.
pub(super) struct AssetSpec<'a> {
    pub kind: AssetKind,
    pub name: &'a str,
    pub note: Option<&'a str>,
    pub value: i64,
    pub acquired_on: jiff::civil::Date,
    pub owners: &'a [OwnerShare],
}

/// Returns the asset's id, the command id. A deed date in the future is
/// accepted: the asset simply does not count yet.
pub(super) fn create_asset(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    spec: &AssetSpec<'_>,
    now: i64,
) -> Result<Uuid> {
    super::require_vault(tx, env.vault_id)?;
    let name = normalize_name(spec.name, "asset")?;
    check_value(spec.value)?;
    let owners = normalize_owners(spec.owners)?;
    tx.execute(
        "INSERT INTO assets
            (id, vault_id, kind, name, note, value, acquired_on, owners,
             archived_at, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, NULL, ?9, ?10)",
        params![
            env.id,
            env.vault_id,
            spec.kind,
            name,
            normalize_note(spec.note),
            spec.value,
            when::date_text(spec.acquired_on),
            serde_json::to_string(&owners)?,
            env.author,
            now,
        ],
    )?;
    Ok(env.id)
}

pub(super) fn update_asset(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    asset_id: Uuid,
    patch: &AssetPatch,
) -> Result<()> {
    let current = load_asset(tx, env.vault_id, asset_id)?;
    if current.archived {
        return Err(DomainError::invalid_command("asset is archived"));
    }
    if patch.is_empty() {
        return Err(DomainError::invalid_command("nothing to update"));
    }
    let name = match patch.name.as_deref() {
        Some(name) => normalize_name(name, "asset")?,
        None => current.name,
    };
    let note = match patch.note.as_deref() {
        Some(text) => normalize_note(Some(text)),
        None => current.note,
    };
    let value = patch.value.unwrap_or(current.value);
    check_value(value)?;
    let owners = match patch.owners.as_deref() {
        Some(owners) => normalize_owners(owners)?,
        None => current.owners,
    };
    tx.execute(
        "UPDATE assets SET name = ?1, note = ?2, value = ?3, acquired_on = ?4, owners = ?5
         WHERE id = ?6",
        params![
            name,
            note,
            value,
            when::date_text(patch.acquired_on.unwrap_or(current.acquired_on)),
            serde_json::to_string(&owners)?,
            asset_id,
        ],
    )?;
    Ok(())
}

/// The asset's loans stay on it: an archived asset counts nothing, and
/// they count as loans on no asset.
pub(super) fn archive_asset(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    asset_id: Uuid,
    now: i64,
) -> Result<()> {
    if load_asset(tx, env.vault_id, asset_id)?.archived {
        return Err(DomainError::invalid_command("asset is already archived"));
    }
    tx.execute(
        "UPDATE assets SET archived_at = ?1 WHERE id = ?2",
        params![now, asset_id],
    )?;
    Ok(())
}

pub(super) fn restore_asset(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    asset_id: Uuid,
) -> Result<()> {
    if !load_asset(tx, env.vault_id, asset_id)?.archived {
        return Err(DomainError::invalid_command("asset is already active"));
    }
    tx.execute(
        "UPDATE assets SET archived_at = NULL WHERE id = ?1",
        params![asset_id],
    )?;
    Ok(())
}

impl Core {
    /// Every asset of the vault, archived included, by name (case aside),
    /// then by id.
    pub fn assets(&self, vault_id: Uuid) -> Result<Vec<AssetView>> {
        read_assets(&self.conn, vault_id)
    }
}

const ASSET_COLUMNS: &str =
    "id, kind, name, note, value, acquired_on, owners, archived_at, created_by";

fn asset_view(r: &Row<'_>) -> rusqlite::Result<AssetView> {
    Ok(AssetView {
        id: r.get(0)?,
        kind: r.get(1)?,
        name: r.get(2)?,
        note: r.get(3)?,
        value: r.get(4)?,
        acquired_on: parse_column(r, 5, parse_date)?,
        owners: parse_column(r, 6, |text| serde_json::from_str(text))?,
        archived: r.get::<_, Option<i64>>(7)?.is_some(),
        created_by: r.get(8)?,
    })
}

/// The vault's assets, by name (case aside), then by id.
pub(super) fn read_assets(conn: &Connection, vault_id: Uuid) -> Result<Vec<AssetView>> {
    query_all(
        conn,
        &format!("SELECT {ASSET_COLUMNS} FROM assets WHERE vault_id = ?1 ORDER BY lower(name), id"),
        params![vault_id],
        asset_view,
    )
}

/// An asset of the vault: a command of one vault never reaches the asset of
/// another.
pub(super) fn load_asset(conn: &Connection, vault_id: Uuid, asset_id: Uuid) -> Result<AssetView> {
    conn.query_row(
        &format!("SELECT {ASSET_COLUMNS} FROM assets WHERE id = ?1 AND vault_id = ?2"),
        params![asset_id, vault_id],
        asset_view,
    )
    .optional()?
    .ok_or_else(|| DomainError::not_found("asset"))
}

/// The deed price: `0 < value <= MAX_LOAN_AMOUNT`.
fn check_value(value: i64) -> Result<()> {
    if value <= 0 {
        return Err(DomainError::InvalidAmount("value must be > 0".to_string()));
    }
    if value > MAX_LOAN_AMOUNT {
        return Err(DomainError::InvalidAmount(format!(
            "value must be at most {MAX_LOAN_AMOUNT}"
        )));
    }
    Ok(())
}
