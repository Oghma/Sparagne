//! Asset commands and the `assets()` query. Validation looks at the command
//! and the asset's own row only; what an asset is worth to each person is
//! worked out at read time.

use rusqlite::{Connection, Row, params};
use uuid::Uuid;

use super::{Cx, normalize_name, normalize_note, parse_date, patched_note};
use crate::{
    Core, Result,
    asset::{AssetKind, AssetPatch, AssetView, OwnerShare, normalize_owners},
    loan::check,
    refuse_if,
    store::{exists, json_column, parse_column, query_all, query_one},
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
pub(super) fn create_asset(cx: Cx<'_>, spec: &AssetSpec<'_>) -> Result<Uuid> {
    super::require_vault(cx.tx, cx.env.vault_id)?;
    let name = normalize_name(spec.name, "asset")?;
    check::amount(spec.value, "value")?;
    let owners = normalize_owners(spec.owners)?;
    cx.tx.execute(
        "INSERT INTO assets
            (id, vault_id, kind, name, note, value, acquired_on, owners,
             archived_at, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, NULL, ?9, ?10)",
        params![
            cx.env.id,
            cx.env.vault_id,
            spec.kind,
            name,
            normalize_note(spec.note),
            spec.value,
            when::date_text(spec.acquired_on),
            serde_json::to_string(&owners)?,
            cx.env.author,
            cx.now,
        ],
    )?;
    Ok(cx.env.id)
}

pub(super) fn update_asset(cx: Cx<'_>, asset_id: Uuid, patch: &AssetPatch) -> Result<()> {
    let current = load_asset(cx.tx, cx.env.vault_id, asset_id)?;
    refuse_if(current.archived, "asset is archived")?;
    refuse_if(patch.is_empty(), "nothing to update")?;
    let name = match patch.name.as_deref() {
        Some(name) => normalize_name(name, "asset")?,
        None => current.name,
    };
    let note = patched_note(patch.note.as_deref(), current.note);
    let value = patch.value.unwrap_or(current.value);
    check::amount(value, "value")?;
    let owners = match patch.owners.as_deref() {
        Some(owners) => normalize_owners(owners)?,
        None => current.owners,
    };
    cx.tx.execute(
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

/// Refused with a loan on it, which the tables would take off in silence.
pub(super) fn delete_asset(cx: Cx<'_>, asset_id: Uuid) -> Result<()> {
    let asset = load_asset(cx.tx, cx.env.vault_id, asset_id)?;
    refuse_if(asset.archived, "asset is archived")?;
    let mortgaged = exists(
        cx.tx,
        "SELECT 1 FROM loans WHERE asset_id = ?1",
        params![asset_id],
    )?;
    refuse_if(mortgaged, "a loan is on the asset")?;
    cx.tx
        .execute("DELETE FROM assets WHERE id = ?1", params![asset_id])?;
    Ok(())
}

/// The asset's loans stay on it: an archived asset counts nothing, and
/// they count as loans on no asset.
pub(super) fn set_asset_archived(cx: Cx<'_>, asset_id: Uuid, archived: bool) -> Result<()> {
    let current = load_asset(cx.tx, cx.env.vault_id, asset_id)?.archived;
    super::set_archived_at(cx, "assets", "asset", asset_id, current, archived)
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
        owners: json_column(r, 6)?,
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
    query_one(
        conn,
        "asset",
        &format!("SELECT {ASSET_COLUMNS} FROM assets WHERE id = ?1 AND vault_id = ?2"),
        params![asset_id, vault_id],
        asset_view,
    )
}
