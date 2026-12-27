//! Holding commands and the `holdings()` query. A holding's value is never
//! stored as its own: it is the quantity at the latest day's price.

use jiff::civil::Date;
use rusqlite::{Connection, Row, params};
use uuid::Uuid;

use super::{Cx, normalize_name, normalize_note, parse_date};
use crate::{
    Core, DomainError, Result,
    asset::{OwnerShare, normalize_owners},
    decimal::ExactDecimal,
    holding::{HoldingDetails, HoldingPatch, HoldingPrice, HoldingSource, HoldingView},
    loan::{MAX_LOAN_AMOUNT, check},
    refuse_if,
    store::{exists, json_column, parse_column, query_all, query_one},
    when,
};

/// Returns the holding's id, the command id.
pub(super) fn create_holding(
    cx: Cx<'_>,
    details: &HoldingDetails,
    owners: &[OwnerShare],
) -> Result<Uuid> {
    super::require_vault(cx.tx, cx.env.vault_id)?;
    let details = normalize(details)?;
    cx.tx.execute(
        "INSERT INTO holdings (id, vault_id, details, name, owners, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            cx.env.id,
            cx.env.vault_id,
            serde_json::to_string(&details)?,
            details.name,
            serde_json::to_string(&normalize_owners(owners)?)?,
            cx.env.author,
            cx.now,
        ],
    )?;
    Ok(cx.env.id)
}

pub(super) fn update_holding(cx: Cx<'_>, holding_id: Uuid, patch: &HoldingPatch) -> Result<()> {
    let current = load_holding(cx.tx, cx.env.vault_id, holding_id)?;
    refuse_if(current.archived, "holding is archived")?;
    refuse_if(*patch == HoldingPatch::default(), "nothing to update")?;
    let old = current.details;
    let details = normalize(&HoldingDetails {
        holding_kind: patch.holding_kind.unwrap_or(old.holding_kind),
        name: patch.name.clone().unwrap_or(old.name),
        isin: patch.isin.clone().or(old.isin),
        symbol: patch.symbol.clone().or(old.symbol),
        coin_id: patch.coin_id.clone().or(old.coin_id),
        quantity: patch.quantity.unwrap_or(old.quantity),
        invested: patch.invested.unwrap_or(old.invested),
        note: patch.note.clone().or(old.note),
        source: patch.source.unwrap_or(old.source),
    })?;
    if let Some(price) = current.price {
        value(details.quantity, price.price)?;
    }
    let owners = match patch.owners.as_deref() {
        Some(owners) => normalize_owners(owners)?,
        None => current.owners,
    };
    cx.tx.execute(
        "UPDATE holdings SET details = ?1, name = ?2, owners = ?3 WHERE id = ?4",
        params![
            serde_json::to_string(&details)?,
            details.name,
            serde_json::to_string(&owners)?,
            holding_id,
        ],
    )?;
    Ok(())
}

pub(super) fn archive_holding(cx: Cx<'_>, holding_id: Uuid) -> Result<()> {
    let current = load_holding(cx.tx, cx.env.vault_id, holding_id)?.archived;
    super::set_archived_at(cx, "holdings", "holding", holding_id, current, true)
}

/// Takes the last of a delete and an archiving back: a holding deleted while
/// archived is archived again.
pub(super) fn restore_holding(cx: Cx<'_>, holding_id: Uuid) -> Result<()> {
    let undeleted = cx.tx.execute(
        "UPDATE holdings SET deleted_at = NULL
         WHERE id = ?1 AND vault_id = ?2 AND deleted_at IS NOT NULL",
        params![holding_id, cx.env.vault_id],
    )?;
    if undeleted > 0 {
        return Ok(());
    }
    let current = load_holding(cx.tx, cx.env.vault_id, holding_id)?.archived;
    super::set_archived_at(cx, "holdings", "holding", holding_id, current, false)
}

/// The row and its prices stay, so [`restore_holding`] brings back the same
/// holding.
pub(super) fn delete_holding(cx: Cx<'_>, holding_id: Uuid) -> Result<()> {
    load_holding(cx.tx, cx.env.vault_id, holding_id)?;
    cx.tx.execute(
        "UPDATE holdings SET deleted_at = ?1 WHERE id = ?2",
        params![cx.now, holding_id],
    )?;
    Ok(())
}

/// A later price of the same day takes the earlier one's place. Taken for a
/// holding archived or deleted too: a device that has not heard of it yet
/// may still be asking for its price, and that is no error to report.
pub(super) fn set_holding_price(cx: Cx<'_>, holding_id: Uuid, price: &HoldingPrice) -> Result<()> {
    let quantity = query_one(
        cx.tx,
        "holding",
        "SELECT details FROM holdings WHERE id = ?1 AND vault_id = ?2",
        params![holding_id, cx.env.vault_id],
        |r| json_column::<HoldingDetails>(r, 0),
    )?
    .quantity;
    cx.tx.execute(
        "INSERT OR REPLACE INTO holding_prices (holding_id, date, price, value, source)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            holding_id,
            when::date_text(price.date),
            price.price.to_string(),
            value(quantity, price.price)?,
            price.source,
        ],
    )?;
    Ok(())
}

pub(super) fn remove_holding_price(cx: Cx<'_>, holding_id: Uuid, date: Date) -> Result<()> {
    load_holding(cx.tx, cx.env.vault_id, holding_id)?;
    let date = when::date_text(date);
    refuse_if(
        !exists(
            cx.tx,
            "SELECT 1 FROM holding_prices WHERE holding_id = ?1 AND date = ?2",
            params![holding_id, date],
        )?,
        "holding has no price on that day",
    )?;
    cx.tx.execute(
        "DELETE FROM holding_prices WHERE holding_id = ?1 AND date = ?2",
        params![holding_id, date],
    )?;
    Ok(())
}

/// `quantity` at `price`, refused above [`MAX_LOAN_AMOUNT`].
fn value(quantity: ExactDecimal, price: ExactDecimal) -> Result<i64> {
    quantity
        .cents_at(price)
        .filter(|value| *value <= MAX_LOAN_AMOUNT)
        .ok_or_else(|| {
            DomainError::InvalidAmount(format!("value must be at most {MAX_LOAN_AMOUNT}"))
        })
}

fn normalize(details: &HoldingDetails) -> Result<HoldingDetails> {
    let upper = |text: &Option<String>| normalize_note(text.as_deref()).map(|t| t.to_uppercase());
    let isin = upper(&details.isin);
    if let Some(isin) = &isin {
        let letter = |b: u8| b.is_ascii_uppercase();
        let valid = isin.len() == 12
            && isin.bytes().enumerate().all(|(index, b)| match index {
                0 | 1 => letter(b),
                11 => b.is_ascii_digit(),
                _ => letter(b) || b.is_ascii_digit(),
            });
        refuse_if(!valid, "isin is not valid")?;
    }
    if let Some(invested) = details.invested {
        check::not_negative(invested, "invested amount")?;
    }
    refuse_if(
        details.source == HoldingSource::PriceService,
        "a price service keeps no quantity",
    )?;
    Ok(HoldingDetails {
        name: normalize_name(&details.name, "holding")?,
        isin,
        symbol: upper(&details.symbol),
        coin_id: normalize_note(details.coin_id.as_deref()),
        note: normalize_note(details.note.as_deref()),
        ..details.clone()
    })
}

impl Core {
    /// Every holding of the vault, archived included and deleted left out,
    /// by name (case aside), then by id.
    pub fn holdings(&self, vault_id: Uuid) -> Result<Vec<HoldingView>> {
        query_all(
            &self.conn,
            &format!(
                "{SELECT_HOLDINGS} WHERE h.vault_id = ?1 AND h.deleted_at IS NULL ORDER BY lower(h.name), h.id"
            ),
            params![vault_id],
            holding_view,
        )
    }
}

/// A holding with its latest price.
const SELECT_HOLDINGS: &str = "
    SELECT h.id, h.details, h.owners, h.archived_at, h.created_by, p.date, p.price, p.source
    FROM holdings h
    LEFT JOIN holding_prices p ON p.holding_id = h.id
        AND p.date = (SELECT MAX(date) FROM holding_prices WHERE holding_id = h.id)";

fn holding_view(r: &Row<'_>) -> rusqlite::Result<HoldingView> {
    let details: HoldingDetails = json_column(r, 1)?;
    let price = match r.get::<_, Option<HoldingSource>>(7)? {
        Some(source) => Some(HoldingPrice {
            date: parse_column(r, 5, parse_date)?,
            price: parse_column(r, 6, ExactDecimal::parse)?,
            source,
        }),
        None => None,
    };
    Ok(HoldingView {
        id: r.get(0)?,
        value: price.and_then(|price| details.quantity.cents_at(price.price)),
        details,
        owners: json_column(r, 2)?,
        price,
        archived: r.get::<_, Option<i64>>(3)?.is_some(),
        created_by: r.get(4)?,
    })
}

/// A holding of the vault that is not deleted.
fn load_holding(conn: &Connection, vault_id: Uuid, holding_id: Uuid) -> Result<HoldingView> {
    query_one(
        conn,
        "holding",
        &format!("{SELECT_HOLDINGS} WHERE h.id = ?1 AND h.vault_id = ?2 AND h.deleted_at IS NULL"),
        params![holding_id, vault_id],
        holding_view,
    )
}
