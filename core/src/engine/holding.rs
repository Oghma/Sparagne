//! Holding commands and the `holdings()` query. A holding's value is never
//! stored as its own: it is the quantity at the latest day's price. Neither is
//! the quantity once there are operations: they are gone through at every read
//! ([`tally`]).

use std::collections::HashSet;

use jiff::civil::Date;
use rusqlite::{Connection, Params, Row, params, types::ValueRef};
use uuid::Uuid;

use super::{Cx, normalize_name, normalize_note, parse_date};
use crate::{
    Core, DomainError, Result,
    asset::{OwnerShare, normalize_owners},
    decimal::ExactDecimal,
    holding::{
        HoldingDetails, HoldingInstallments, HoldingOperation, HoldingOperationView, HoldingPatch,
        HoldingPlan, HoldingPrice, HoldingSource, HoldingView, OperationKind, plan_month, tally,
    },
    loan::{MAX_LOAN_AMOUNT, check},
    refuse_if,
    store::{exists, json_column, parse_column, query_all},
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
    let current = load_active(cx, holding_id)?;
    refuse_if(*patch == HoldingPatch::default(), "nothing to update")?;
    let old = current.details.clone();
    let details = normalize(&HoldingDetails {
        holding_kind: patch.holding_kind.unwrap_or(old.holding_kind),
        name: patch.name.clone().unwrap_or(old.name),
        isin: patch.isin.clone().or(old.isin),
        symbol: patch.symbol.clone().or(old.symbol),
        coin_id: patch.coin_id.clone().or(old.coin_id),
        quantity: patch.quantity.unwrap_or(old.quantity),
        invested: patch.invested.unwrap_or(old.invested),
        note: patch.note.clone().or(old.note),
    })?;
    let owners = match patch.owners.as_deref() {
        Some(owners) => normalize_owners(owners)?,
        None => current.owners.clone(),
    };
    check_position(&HoldingView {
        details: details.clone(),
        ..current
    })?;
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
    let quantity = one_holding(
        cx.tx,
        "h.id = ?1 AND h.vault_id = ?2",
        params![holding_id, cx.env.vault_id],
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

/// Returns the operation's id, the command id.
pub(super) fn add_operation(
    cx: Cx<'_>,
    holding_id: Uuid,
    operation: &HoldingOperation,
    plan_date: Option<Date>,
) -> Result<Uuid> {
    let mut current = load_active(cx, holding_id)?;
    let view = operation_view(cx.env.id, &normalize_operation(operation)?, plan_date)?;
    check_new(&current, &view)?;
    let json = serde_json::to_string(&view.operation)?;
    current.operations.push(view);
    check_position(&current)?;
    cx.tx.execute(
        "INSERT INTO holding_operations
             (id, holding_id, operation, plan_date, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            cx.env.id,
            holding_id,
            json,
            plan_date.map(when::date_text),
            cx.env.author,
            cx.now,
        ],
    )?;
    Ok(cx.env.id)
}

/// The whole operation but the installment it is, which stays.
pub(super) fn update_operation(
    cx: Cx<'_>,
    holding_id: Uuid,
    operation_id: Uuid,
    operation: &HoldingOperation,
) -> Result<()> {
    let mut current = load_active(cx, holding_id)?;
    let old = take_operation(&mut current, operation_id)?;
    let view = operation_view(
        operation_id,
        &normalize_operation(operation)?,
        old.plan_date,
    )?;
    refuse_if(view.operation == old.operation, "nothing to update")?;
    check_among(&current, &view)?;
    let json = serde_json::to_string(&view.operation)?;
    current.operations.push(view);
    check_position(&current)?;
    cx.tx.execute(
        "UPDATE holding_operations SET operation = ?1 WHERE id = ?2",
        params![json, operation_id],
    )?;
    Ok(())
}

/// The row stays, so [`restore_operation`] brings back the same one. An
/// installment it was is due again.
pub(super) fn remove_operation(cx: Cx<'_>, holding_id: Uuid, operation_id: Uuid) -> Result<()> {
    let mut current = load_active(cx, holding_id)?;
    take_operation(&mut current, operation_id)?;
    check_position(&current)?;
    cx.tx.execute(
        "UPDATE holding_operations SET deleted_at = ?1 WHERE id = ?2",
        params![cx.now, operation_id],
    )?;
    Ok(())
}

pub(super) fn restore_operation(cx: Cx<'_>, holding_id: Uuid, operation_id: Uuid) -> Result<()> {
    let mut current = load_active(cx, holding_id)?;
    let removed = read_operations(
        cx.tx,
        "id = ?1 AND holding_id = ?2 AND deleted_at IS NOT NULL",
        params![operation_id, holding_id],
    )?
    .pop()
    .ok_or_else(|| DomainError::not_found("removed operation"))?;
    check_new(&current, &removed)?;
    current.operations.push(removed);
    check_position(&current)?;
    cx.tx.execute(
        "UPDATE holding_operations SET deleted_at = NULL WHERE id = ?1",
        params![operation_id],
    )?;
    Ok(())
}

pub(super) fn set_plan(cx: Cx<'_>, holding_id: Uuid, plan: Option<&HoldingPlan>) -> Result<()> {
    load_active(cx, holding_id)?;
    if let Some(plan) = plan {
        plan.validate()?;
    }
    cx.tx.execute(
        "UPDATE holdings SET plan = ?1 WHERE id = ?2",
        params![plan.map(serde_json::to_string).transpose()?, holding_id],
    )?;
    Ok(())
}

pub(super) fn skip_installment(cx: Cx<'_>, holding_id: Uuid, date: Date) -> Result<()> {
    let current = load_active(cx, holding_id)?;
    check_undecided(&current, date)?;
    cx.tx.execute(
        "INSERT INTO holding_skips (holding_id, date) VALUES (?1, ?2)",
        params![holding_id, when::date_text(date)],
    )?;
    Ok(())
}

pub(super) fn reopen_installment(cx: Cx<'_>, holding_id: Uuid, date: Date) -> Result<()> {
    load_active(cx, holding_id)?;
    let reopened = cx.tx.execute(
        "DELETE FROM holding_skips WHERE holding_id = ?1 AND date = ?2",
        params![holding_id, when::date_text(date)],
    )?;
    refuse_if(reopened == 0, "installment was not skipped")
}

/// Whether what `current` holds now, its operations gone through again, can
/// stand: every sale of something held, and a value within bounds.
fn check_position(current: &HoldingView) -> Result<()> {
    let tally = tally(&current.details, &mut current.operations.clone())?;
    if let Some(price) = current.price {
        value(tally.quantity, price.price)?;
    }
    Ok(())
}

/// Whether `new` may join the operations of `current`: its installment still
/// undecided, and what [`check_among`] asks.
fn check_new(current: &HoldingView, new: &HoldingOperationView) -> Result<()> {
    check_among(current, new)?;
    new.plan_date
        .map_or(Ok(()), |date| check_undecided(current, date))
}

/// Whether `new` can stand beside the operations of `current`: a purchase if
/// it is an installment, with a reference no other has.
fn check_among(current: &HoldingView, new: &HoldingOperationView) -> Result<()> {
    refuse_if(
        new.plan_date.is_some() && new.operation.operation_kind != OperationKind::Buy,
        "an installment is a purchase",
    )?;
    let Some(reference) = &new.operation.external_ref else {
        return Ok(());
    };
    let taken = current
        .operations
        .iter()
        .any(|held| held.operation.external_ref.as_ref() == Some(reference));
    if taken {
        return Err(DomainError::AlreadyExists(format!("operation {reference}")));
    }
    Ok(())
}

/// Whether the installment of `date` is neither recorded nor skipped. Not
/// whether the plan has one that day: a plan another device has just changed
/// must not refuse a purchase that was made.
fn check_undecided(current: &HoldingView, date: Date) -> Result<()> {
    if decided(current).any(|held| plan_month(held) == plan_month(date)) {
        return Err(DomainError::AlreadyExists(format!(
            "installment of {}",
            when::date_text(date)
        )));
    }
    Ok(())
}

/// The due dates recorded or skipped.
fn decided(holding: &HoldingView) -> impl Iterator<Item = Date> {
    let recorded = holding.operations.iter().filter_map(|view| view.plan_date);
    recorded.chain(holding.skipped.iter().copied())
}

fn take_operation(current: &mut HoldingView, id: Uuid) -> Result<HoldingOperationView> {
    let index = current
        .operations
        .iter()
        .position(|view| view.id == id)
        .ok_or_else(|| DomainError::not_found("operation"))?;
    Ok(current.operations.remove(index))
}

fn normalize_operation(operation: &HoldingOperation) -> Result<HoldingOperation> {
    operation.validate()?;
    Ok(HoldingOperation {
        note: normalize_note(operation.note.as_deref()),
        external_ref: normalize_note(operation.external_ref.as_deref()),
        ..operation.clone()
    })
}

fn operation_view(
    id: Uuid,
    operation: &HoldingOperation,
    plan_date: Option<Date>,
) -> Result<HoldingOperationView> {
    Ok(HoldingOperationView {
        id,
        plan_date,
        unit_price: operation.unit_price()?,
        amount: operation.amount()?,
        realised: None,
        operation: operation.clone(),
    })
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
        read_holdings(
            &self.conn,
            "h.vault_id = ?1 AND h.deleted_at IS NULL",
            params![vault_id],
        )
    }

    /// The savings plans of the active holdings, in the holdings' order, each
    /// with the installments up to `today` neither recorded nor skipped.
    /// `today` comes from the caller, as in [`Core::pending_recurring`].
    pub fn holding_installments(
        &self,
        vault_id: Uuid,
        today: Date,
    ) -> Result<Vec<HoldingInstallments>> {
        let holdings = read_holdings(
            &self.conn,
            "h.vault_id = ?1 AND h.deleted_at IS NULL
                 AND h.archived_at IS NULL AND h.plan IS NOT NULL",
            params![vault_id],
        )?;
        Ok(holdings
            .iter()
            .filter_map(|holding| {
                let plan = holding.plan?;
                let decided: HashSet<_> = decided(holding).map(plan_month).collect();
                let (due, next) = plan.installments(&decided, today);
                Some(HoldingInstallments {
                    holding_id: holding.id,
                    plan,
                    due,
                    next,
                })
            })
            .collect())
    }
}

/// The holdings `filter` picks, a condition on `h`, each with its latest price
/// and its operations gone through.
fn read_holdings(conn: &Connection, filter: &str, args: impl Params) -> Result<Vec<HoldingView>> {
    let sql = format!(
        "SELECT h.id, h.details, h.owners, h.archived_at, h.created_by, p.date, p.price, p.source,
                h.plan
         FROM holdings h
         LEFT JOIN holding_prices p ON p.holding_id = h.id
             AND p.date = (SELECT MAX(date) FROM holding_prices WHERE holding_id = h.id)
         WHERE {filter} ORDER BY lower(h.name), h.id"
    );
    let mut holdings = query_all(conn, &sql, args, holding_view)?;
    for holding in &mut holdings {
        holding.operations = read_operations(
            conn,
            "holding_id = ?1 AND deleted_at IS NULL",
            params![holding.id],
        )?;
        let tally = tally(&holding.details, &mut holding.operations)?;
        holding.quantity = tally.quantity;
        holding.invested = tally.invested;
        holding.realised = tally.realised;
        holding.value = holding
            .price
            .and_then(|price| tally.quantity.cents_at(price.price));
        holding.skipped = query_all(
            conn,
            "SELECT date FROM holding_skips WHERE holding_id = ?1 ORDER BY date",
            params![holding.id],
            |r| parse_column(r, 0, parse_date),
        )?;
    }
    Ok(holdings)
}

/// A row of [`read_holdings`], as typed: the operations are still to come.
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
    let plan = match r.get_ref(8)? {
        ValueRef::Null => None,
        _ => Some(json_column(r, 8)?),
    };
    Ok(HoldingView {
        id: r.get(0)?,
        quantity: details.quantity,
        invested: details.invested,
        realised: None,
        operations: Vec::new(),
        plan,
        skipped: Vec::new(),
        value: None,
        details,
        owners: json_column(r, 2)?,
        price,
        archived: r.get::<_, Option<i64>>(3)?.is_some(),
        created_by: r.get(4)?,
    })
}

/// The operations `filter` picks, in no order.
fn read_operations(
    conn: &Connection,
    filter: &str,
    args: impl Params,
) -> Result<Vec<HoldingOperationView>> {
    let rows = query_all(
        conn,
        &format!("SELECT id, operation, plan_date FROM holding_operations WHERE {filter}"),
        args,
        |r| {
            let plan_date = match r.get_ref(2)? {
                ValueRef::Null => None,
                _ => Some(parse_column(r, 2, parse_date)?),
            };
            Ok((r.get(0)?, json_column(r, 1)?, plan_date))
        },
    )?;
    rows.iter()
        .map(|(id, operation, plan_date)| operation_view(*id, operation, *plan_date))
        .collect()
}

fn one_holding(conn: &Connection, filter: &str, args: impl Params) -> Result<HoldingView> {
    read_holdings(conn, filter, args)?
        .pop()
        .ok_or_else(|| DomainError::not_found("holding"))
}

/// A holding of the vault that is not deleted.
fn load_holding(conn: &Connection, vault_id: Uuid, holding_id: Uuid) -> Result<HoldingView> {
    one_holding(
        conn,
        "h.id = ?1 AND h.vault_id = ?2 AND h.deleted_at IS NULL",
        params![holding_id, vault_id],
    )
}

/// [`load_holding`], refusing an archived one: it is restored before it
/// changes.
fn load_active(cx: Cx<'_>, holding_id: Uuid) -> Result<HoldingView> {
    let holding = load_holding(cx.tx, cx.env.vault_id, holding_id)?;
    refuse_if(holding.archived, "holding is archived")?;
    Ok(holding)
}
