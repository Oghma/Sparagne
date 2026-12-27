//! Loan commands and queries. The tables keep what the commands said (the
//! terms as columns, each event as JSON); every query works the schedule out
//! again with [`crate::loan::math`]. Validation only looks at the command
//! and the loan's own row, never at the schedule: whatever depends on it is
//! a warning of the schedule, so a rebase that reorders events never turns
//! an accepted command into a refused one.

use std::collections::{BTreeMap, BTreeSet, HashMap};

use jiff::civil::Date;
use rusqlite::{Connection, Row, Transaction, params};
use uuid::Uuid;

use super::asset::{load_asset, read_assets};
use super::{Cx, normalize_name, normalize_note, parse_date, patched_note};
use crate::when;
use crate::{
    Core, DomainError, Result, TransactionKind,
    asset::{FULL_SHARE_BP, OwnerShare, normalize_owners},
    loan::{
        LinkedInstallment, LoanEvent, LoanEventView, LoanInstallment, LoanOverview, LoanPatch,
        LoanPayer, LoanSchedule, LoanScheduleRow, LoanTerms, LoanView, LoanWarning, PayerOverview,
        PayerPart, check, math, payers,
    },
    recurring::{RunOutcome, month_day},
    refuse_amount_if, refuse_if,
    store::{exists, json_column, parse_column, query_all, query_one},
};

/// The link to `recurring_id`, when there is one, is checked before the rows
/// are written, so the unique index on the payers never surfaces as a
/// storage error. It makes the template the only payer, taking the rest.
pub(super) fn create_loan(
    cx: Cx<'_>,
    name: &str,
    note: Option<&str>,
    terms: &LoanTerms,
    recurring_id: Option<Uuid>,
) -> Result<Uuid> {
    super::require_vault(cx.tx, cx.env.vault_id)?;
    let name = normalize_name(name, "loan")?;
    check_terms(terms)?;
    check_contract(terms)?;
    if let Some(recurring_id) = recurring_id {
        check_link(cx.tx, cx.env.vault_id, cx.env.id, recurring_id)?;
    }
    cx.tx.execute(
        "INSERT INTO loans
            (id, vault_id, name, note, principal, annual_rate_ppm, months, first_due,
             installment, upfront_fees, installment_fee, archived_at, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, NULL, ?12, ?13)",
        params![
            cx.env.id,
            cx.env.vault_id,
            name,
            normalize_note(note),
            terms.principal,
            terms.annual_rate_ppm,
            terms.months,
            when::date_text(terms.first_due),
            serde_json::to_string(&terms.installment)?,
            terms.upfront_fees,
            terms.installment_fee,
            cx.env.author,
            cx.now,
        ],
    )?;
    write_payers(cx.tx, cx.env.id, &sole_payer(recurring_id))?;
    Ok(cx.env.id)
}

/// The terms are checked as a whole once patched; the contract installment
/// against the first month's interest only when the patch touches one of
/// the three it depends on. Events the new terms leave outside the loan are
/// kept: the schedule warns about them.
pub(super) fn update_loan(cx: Cx<'_>, loan_id: Uuid, patch: &LoanPatch) -> Result<()> {
    let current = active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    refuse_if(patch.is_empty(), "nothing to update")?;
    let name = match patch.name.as_deref() {
        Some(name) => normalize_name(name, "loan")?,
        None => current.name,
    };
    let note = patched_note(patch.note.as_deref(), current.note);
    let old = current.terms;
    let terms = LoanTerms {
        principal: patch.principal.unwrap_or(old.principal),
        annual_rate_ppm: patch.annual_rate_ppm.unwrap_or(old.annual_rate_ppm),
        months: patch.months.unwrap_or(old.months),
        first_due: patch.first_due.unwrap_or(old.first_due),
        installment: patch.installment.unwrap_or(old.installment),
        upfront_fees: patch.upfront_fees.unwrap_or(old.upfront_fees),
        installment_fee: patch.installment_fee.unwrap_or(old.installment_fee),
    };
    check_terms(&terms)?;
    if patch.principal.is_some() || patch.annual_rate_ppm.is_some() || patch.installment.is_some() {
        check_contract(&terms)?;
    }
    cx.tx.execute(
        "UPDATE loans
         SET name = ?1, note = ?2, principal = ?3, annual_rate_ppm = ?4, months = ?5,
             first_due = ?6, installment = ?7, upfront_fees = ?8, installment_fee = ?9
         WHERE id = ?10",
        params![
            name,
            note,
            terms.principal,
            terms.annual_rate_ppm,
            terms.months,
            when::date_text(terms.first_due),
            serde_json::to_string(&terms.installment)?,
            terms.upfront_fees,
            terms.installment_fee,
            loan_id,
        ],
    )?;
    Ok(())
}

/// Linking the template the loan already has, or unlinking a loan with
/// none, changes nothing and is accepted: two members doing the same never
/// refuse each other on a rebase. Either way the payers become that one
/// template taking the rest, or nobody.
pub(super) fn set_loan_recurring(
    cx: Cx<'_>,
    loan_id: Uuid,
    recurring_id: Option<Uuid>,
) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    if let Some(recurring_id) = recurring_id {
        check_link(cx.tx, cx.env.vault_id, loan_id, recurring_id)?;
    }
    write_payers(cx.tx, loan_id, &sole_payer(recurring_id))
}

/// The whole list is replaced; sending the list the loan already has
/// changes nothing and is accepted.
pub(super) fn set_loan_payers(cx: Cx<'_>, loan_id: Uuid, list: &[LoanPayer]) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    payers::check(list)?;
    for payer in list {
        check_link(cx.tx, cx.env.vault_id, loan_id, payer.recurring_id)?;
    }
    write_payers(cx.tx, loan_id, list)
}

/// Stored even while the loan is on a home, which then decides: refusing
/// would depend on the order a rebase gives `SetLoanAsset`.
pub(super) fn set_loan_owners(cx: Cx<'_>, loan_id: Uuid, owners: &[OwnerShare]) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    let owners = normalize_owners(owners)?;
    cx.tx.execute(
        "UPDATE loans SET owners = ?1 WHERE id = ?2",
        params![serde_json::to_string(&owners)?, loan_id],
    )?;
    Ok(())
}

/// Accepted on a loan with no owners of its own, like unlinking one with no
/// payers.
pub(super) fn clear_loan_owners(cx: Cx<'_>, loan_id: Uuid) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    cx.tx.execute(
        "UPDATE loans SET owners = NULL WHERE id = ?1",
        params![loan_id],
    )?;
    Ok(())
}

/// Putting the loan on the home it is already on, or taking a loan off
/// when it is on none, changes nothing and is accepted.
pub(super) fn set_loan_asset(cx: Cx<'_>, loan_id: Uuid, asset_id: Option<Uuid>) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    if let Some(asset_id) = asset_id
        && load_asset(cx.tx, cx.env.vault_id, asset_id)?.archived
    {
        return Err(DomainError::invalid_command("asset is archived"));
    }
    cx.tx.execute(
        "UPDATE loans SET asset_id = ?1 WHERE id = ?2",
        params![asset_id, loan_id],
    )?;
    Ok(())
}

/// The payers the old link gives: the template alone, taking the rest.
fn sole_payer(recurring_id: Option<Uuid>) -> Vec<LoanPayer> {
    recurring_id
        .map(|recurring_id| LoanPayer {
            recurring_id,
            part: PayerPart::Rest,
        })
        .into_iter()
        .collect()
}

/// Replaces the loan's payers with `list`, in its order.
fn write_payers(tx: &Transaction<'_>, loan_id: Uuid, list: &[LoanPayer]) -> Result<()> {
    tx.execute(
        "DELETE FROM loan_payers WHERE loan_id = ?1",
        params![loan_id],
    )?;
    for (ordinal, payer) in (0_i64..).zip(list) {
        let (share_bp, fixed_amount) = match payer.part {
            PayerPart::Share { bp } => (Some(bp), None),
            PayerPart::Fixed { amount } => (None, Some(amount)),
            PayerPart::Rest => (None, None),
        };
        tx.execute(
            "INSERT INTO loan_payers (loan_id, ordinal, recurring_id, share_bp, fixed_amount)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![loan_id, ordinal, payer.recurring_id, share_bp, fixed_amount],
        )?;
    }
    Ok(())
}

/// An archived loan keeps its payers: no other loan can take them.
pub(super) fn set_loan_archived(cx: Cx<'_>, loan_id: Uuid, archived: bool) -> Result<()> {
    let current = load_loan(cx.tx, cx.env.vault_id, loan_id)?.archived;
    super::set_archived_at(cx, "loans", "loan", loan_id, current, archived)
}

/// Only a bare loan goes: the tables would drop its payers and its events
/// with it, and those may be another member's, added meanwhile.
pub(super) fn delete_loan(cx: Cx<'_>, loan_id: Uuid) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    let has = |sql| exists(cx.tx, sql, params![loan_id]);
    refuse_if(
        has("SELECT 1 FROM loan_payers WHERE loan_id = ?1")?,
        "the loan has payers",
    )?;
    refuse_if(
        has("SELECT 1 FROM loan_events WHERE loan_id = ?1")?,
        "the loan has events",
    )?;
    cx.tx
        .execute("DELETE FROM loans WHERE id = ?1", params![loan_id])?;
    Ok(())
}

/// Returns the event's id, the command id. The date must fall inside the
/// loan as its terms draw it, from the first due date to the last; an early
/// repayment may also come before the first one.
pub(super) fn add_loan_event(cx: Cx<'_>, loan_id: Uuid, event: &LoanEvent) -> Result<Uuid> {
    let loan = active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    check::event(event)?;
    check_event_date(&loan.terms, event)?;
    let kind = match event {
        LoanEvent::RateChange { .. } => "rate_change",
        LoanEvent::Prepayment { .. } => "prepayment",
    };
    cx.tx.execute(
        "INSERT INTO loan_events (id, loan_id, date, kind, payload, created_by, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            cx.env.id,
            loan_id,
            when::date_text(event.date()),
            kind,
            serde_json::to_string(event)?,
            cx.env.author,
            cx.now,
        ],
    )?;
    Ok(cx.env.id)
}

pub(super) fn remove_loan_event(cx: Cx<'_>, loan_id: Uuid, event_id: Uuid) -> Result<()> {
    active_loan(cx.tx, cx.env.vault_id, loan_id)?;
    let removed = cx.tx.execute(
        "DELETE FROM loan_events WHERE id = ?1 AND loan_id = ?2",
        params![event_id, loan_id],
    )?;
    if removed == 0 {
        return Err(DomainError::not_found("loan event"));
    }
    Ok(())
}

impl Core {
    /// Every loan of the vault, archived included, by name (case aside),
    /// then by id; each loan's events by date, then by id.
    pub fn loans(&self, vault_id: Uuid) -> Result<Vec<LoanView>> {
        read_loans(&self.conn, vault_id, None)
    }

    /// One loan's schedule, its events applied. `NotFound` for a loan that is
    /// not in the vault; an archived one is worked out like the others.
    pub fn loan_schedule(&self, vault_id: Uuid, loan_id: Uuid) -> Result<LoanSchedule> {
        let loan = read_loans(&self.conn, vault_id, Some(loan_id))?
            .pop()
            .ok_or_else(|| DomainError::not_found("loan"))?;
        math::schedule(&loan.terms, &loan.events)
    }

    /// Every active loan on `today`, by name like [`Core::loans`]: what its
    /// schedule says of the installments due on or before `today` and the
    /// early repayments dated on or before it, and of what is left.
    ///
    /// A schedule row's residual already counts every repayment up to the
    /// next due date, `today` or not. When some of them come after `today`,
    /// the residual is worked out again from the row before, applying in
    /// the row's order only the repayments dated by `today`, each clipped
    /// as the schedule clips it: `min(amount, residual)`, one after the
    /// other. No field of the schedule carries the amount a repayment
    /// actually took, so this clipping and the schedule's must stay the
    /// same.
    ///
    /// An error of the schedule fails the whole read: within the bounds the
    /// commands enforce, the schedule never fails.
    ///
    /// `today` comes from the caller (system timezone): the core never
    /// guesses a timezone.
    pub fn loan_overview(&self, vault_id: Uuid, today: Date) -> Result<Vec<LoanOverview>> {
        read_loans(&self.conn, vault_id, None)?
            .into_iter()
            .filter(|loan| !loan.archived)
            .map(|loan| {
                let schedule = math::schedule(&loan.terms, &loan.events)?;
                let payers = loan
                    .payers
                    .iter()
                    .map(|payer| {
                        registered(&self.conn, payer.recurring_id, loan.terms.first_due, today)
                    })
                    .collect::<Result<Vec<_>>>()?;
                Ok(overview(&loan, schedule, today, payers))
            })
            .collect()
    }

    /// For every active loan with payers, the amount each payer template
    /// should record for each due date: its part of the schedule's payment
    /// plus the installment fee, loan by loan in the order of
    /// [`Core::loan_overview`], each by due date, then in the payers' order.
    pub fn linked_installments(&self, vault_id: Uuid) -> Result<Vec<LinkedInstallment>> {
        let mut out = Vec::new();
        let loans = read_loans(&self.conn, vault_id, None)?;
        for loan in loans.iter().filter(|loan| !loan.archived) {
            if loan.payers.is_empty() {
                continue;
            }
            let schedule = math::schedule(&loan.terms, &loan.events)?;
            for row in &schedule.rows {
                let due = row.payment.saturating_add(row.fee);
                let parts = payers::parts(due, &loan.payers);
                out.extend(loan.payers.iter().zip(parts).map(|(payer, amount)| {
                    LinkedInstallment {
                        recurring_id: payer.recurring_id,
                        due_date: row.due_date,
                        amount,
                    }
                }));
            }
        }
        Ok(out)
    }

    /// The schedule of terms and events not saved yet, for the forms. The
    /// terms are refused as `CreateLoan` refuses them, and each event's own
    /// values as `AddLoanEvent` does; its date is not checked, the schedule
    /// warns about an event the loan never reaches.
    pub fn preview_loan(
        &self,
        terms: &LoanTerms,
        events: &[LoanEventView],
    ) -> Result<LoanSchedule> {
        check_terms(terms)?;
        check_contract(terms)?;
        // The schedule checks each event's values.
        math::schedule(terms, events)
    }
}

const LOAN_COLUMNS: &str = "id, name, note, principal, annual_rate_ppm, months, first_due, \
     installment, upfront_fees, installment_fee, archived_at, created_by, asset_id, owners";

/// A [`LoanView`] from a [`LOAN_COLUMNS`] row, its events and payers still
/// empty, its owners its own or, without them, its author at 100%.
fn loan_view(r: &Row<'_>) -> rusqlite::Result<LoanView> {
    let created_by: String = r.get(11)?;
    let owners: Option<Vec<OwnerShare>> = match r.get_ref(13)?.as_str_or_null()? {
        Some(_) => Some(json_column(r, 13)?),
        None => None,
    };
    Ok(LoanView {
        id: r.get(0)?,
        name: r.get(1)?,
        note: r.get(2)?,
        terms: LoanTerms {
            principal: r.get(3)?,
            annual_rate_ppm: r.get(4)?,
            months: r.get(5)?,
            first_due: parse_column(r, 6, parse_date)?,
            installment: json_column(r, 7)?,
            upfront_fees: r.get(8)?,
            installment_fee: r.get(9)?,
        },
        events: Vec::new(),
        payers: Vec::new(),
        archived: r.get::<_, Option<i64>>(10)?.is_some(),
        asset_id: r.get(12)?,
        owners_set: owners.is_some(),
        owners: owners.unwrap_or_else(|| {
            vec![OwnerShare {
                person: created_by.clone(),
                share_bp: FULL_SHARE_BP,
            }]
        }),
        created_by,
    })
}

/// The vault's loans with their events and payers, or only `only` when
/// given, each with its effective owners: its home's while it is on an
/// active one. Events are sorted here rather than by SQLite, which would
/// compare the dates as text.
fn read_loans(conn: &Connection, vault_id: Uuid, only: Option<Uuid>) -> Result<Vec<LoanView>> {
    let mut loans = query_all(
        conn,
        &format!(
            "SELECT {LOAN_COLUMNS} FROM loans
             WHERE vault_id = ?1 AND (?2 IS NULL OR id = ?2)
             ORDER BY lower(name), id"
        ),
        params![vault_id, only],
        loan_view,
    )?;
    let mut events = by_loan(query_all(
        conn,
        "SELECT e.loan_id, e.id, e.payload
         FROM loan_events e JOIN loans l ON l.id = e.loan_id
         WHERE l.vault_id = ?1 AND (?2 IS NULL OR l.id = ?2)",
        params![vault_id, only],
        |r| {
            Ok((
                r.get::<_, Uuid>(0)?,
                LoanEventView {
                    id: r.get(1)?,
                    event: json_column(r, 2)?,
                },
            ))
        },
    )?);
    let mut payers = by_loan(query_all(
        conn,
        "SELECT p.loan_id, p.recurring_id, p.share_bp, p.fixed_amount
         FROM loan_payers p JOIN loans l ON l.id = p.loan_id
         WHERE l.vault_id = ?1 AND (?2 IS NULL OR l.id = ?2)
         ORDER BY p.loan_id, p.ordinal",
        params![vault_id, only],
        |r| {
            let part = match (r.get::<_, Option<u32>>(2)?, r.get::<_, Option<i64>>(3)?) {
                (Some(bp), _) => PayerPart::Share { bp },
                (None, Some(amount)) => PayerPart::Fixed { amount },
                (None, None) => PayerPart::Rest,
            };
            Ok((
                r.get::<_, Uuid>(0)?,
                LoanPayer {
                    recurring_id: r.get(1)?,
                    part,
                },
            ))
        },
    )?);
    let homes: HashMap<Uuid, Vec<OwnerShare>> = if loans.iter().any(|l| l.asset_id.is_some()) {
        read_assets(conn, vault_id)?
            .into_iter()
            .filter(|asset| !asset.archived)
            .map(|asset| (asset.id, asset.owners))
            .collect()
    } else {
        HashMap::new()
    };
    for loan in &mut loans {
        if let Some(owners) = loan.asset_id.and_then(|id| homes.get(&id)) {
            loan.owners.clone_from(owners);
            loan.owners_set = true;
        }
        loan.events = events.remove(&loan.id).unwrap_or_default();
        loan.events.sort_by_key(|view| (view.event.date(), view.id));
        loan.payers = payers.remove(&loan.id).unwrap_or_default();
    }
    Ok(loans)
}

/// Rows keyed by loan, each loan's in the order they came.
fn by_loan<T>(rows: Vec<(Uuid, T)>) -> HashMap<Uuid, Vec<T>> {
    let mut out: HashMap<Uuid, Vec<T>> = HashMap::new();
    for (loan_id, row) in rows {
        out.entry(loan_id).or_default().push(row);
    }
    out
}

/// A loan of the vault, its events left out: a command of one vault never
/// reaches the loan of another.
fn load_loan(conn: &Connection, vault_id: Uuid, loan_id: Uuid) -> Result<LoanView> {
    query_one(
        conn,
        "loan",
        &format!("SELECT {LOAN_COLUMNS} FROM loans WHERE id = ?1 AND vault_id = ?2"),
        params![loan_id, vault_id],
        loan_view,
    )
}

/// [`load_loan`], refused when archived: an archived loan is only restored.
fn active_loan(conn: &Connection, vault_id: Uuid, loan_id: Uuid) -> Result<LoanView> {
    let loan = load_loan(conn, vault_id, loan_id)?;
    refuse_if(loan.archived, "loan is archived")?;
    Ok(loan)
}

/// What a template must be to pay `loan_id`'s installments: of the vault,
/// an expense, active unless it pays this loan already (a list that keeps
/// an archived payer while changing the others is taken), and paying no
/// other loan, archived ones included, as the unique index on
/// `loan_payers.recurring_id` says.
fn check_link(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    loan_id: Uuid,
    recurring_id: Uuid,
) -> Result<()> {
    let (kind, archived): (TransactionKind, bool) = query_one(
        tx,
        "recurring",
        "SELECT kind, archived_at IS NOT NULL FROM recurring_templates
             WHERE id = ?1 AND vault_id = ?2",
        params![recurring_id, vault_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    refuse_if(
        kind != TransactionKind::Expense,
        "a loan links an expense recurring",
    )?;
    if archived {
        let paying_this = exists(
            tx,
            "SELECT 1 FROM loan_payers WHERE recurring_id = ?1 AND loan_id = ?2",
            params![recurring_id, loan_id],
        )?;
        refuse_if(!paying_this, "recurring is archived")?;
    }
    let taken = exists(
        tx,
        "SELECT 1 FROM loan_payers WHERE recurring_id = ?1 AND loan_id IS NOT ?2",
        params![recurring_id, loan_id],
    )?;
    refuse_if(taken, "recurring is linked to another loan")
}

/// The terms' values ([`check::terms`]), and a last due date the calendar
/// has.
fn check_terms(terms: &LoanTerms) -> Result<()> {
    check::terms(terms)?;
    refuse_if(
        last_nominal_due(terms).is_none(),
        "the loan ends past the last date",
    )
}

/// A contract installment must pay more than the first month's interest,
/// which depends on the terms alone; later on, an installment that no
/// longer covers the interest is the schedule's warning.
fn check_contract(terms: &LoanTerms) -> Result<()> {
    let LoanInstallment::Contract { amount } = terms.installment else {
        return Ok(());
    };
    refuse_amount_if(
        amount <= math::monthly_interest(terms.principal, terms.annual_rate_ppm)?,
        "the installment must be above the first month's interest",
    )
}

/// An event dated inside the loan as `terms` draw it: from the first due
/// date to the last, any day before the first one too for an early
/// repayment.
fn check_event_date(terms: &LoanTerms, event: &LoanEvent) -> Result<()> {
    let date = event.date();
    let before_first = date < terms.first_due && matches!(event, LoanEvent::RateChange { .. });
    refuse_if(
        before_first || last_nominal_due(terms).is_none_or(|last| date > last),
        "the event's date is outside the loan",
    )
}

/// The due date of the terms' last installment before any event: the day
/// of `first_due` `months − 1` months later, as a monthly template on that
/// day gives it (the month's last day when it is shorter). `None` past the
/// calendar's end.
fn last_nominal_due(terms: &LoanTerms) -> Option<Date> {
    let steps = terms.months.checked_sub(1)?;
    let day = terms.first_due.day().unsigned_abs();
    month_day(terms.first_due, steps.into(), day)
}

/// A month of the calendar, as a schedule row or a run falls in it.
type Month = (i16, i8);

fn month_of(date: Date) -> Month {
    (date.year(), date.month())
}

/// What `recurring_id` recorded of a loan: its executed periods whose
/// transaction is still live and whose month lies between the month of
/// `first_due` and the month of `today`, counted by month rather than by
/// date (a template moved to another day keeps its earlier runs), with the
/// sum of those transactions' own amounts, and that sum month by month.
fn registered(
    conn: &Connection,
    recurring_id: Uuid,
    first_due: Date,
    today: Date,
) -> Result<(PayerOverview, BTreeMap<Month, i64>)> {
    let runs = query_all(
        conn,
        "SELECT r.period_date, t.amount
         FROM recurring_runs r JOIN transactions t ON t.id = r.transaction_id
         WHERE r.recurring_id = ?1 AND r.outcome = ?2 AND t.voided_at IS NULL",
        params![recurring_id, RunOutcome::Executed],
        |r| Ok((parse_column(r, 0, parse_date)?, r.get::<_, i64>(1)?)),
    )?;
    let span = month_of(first_due)..=month_of(today);
    let mut count = 0_u32;
    let mut amount = 0_i64;
    let mut months = BTreeMap::new();
    for (date, row_amount) in runs {
        if span.contains(&month_of(date)) {
            count = count.saturating_add(1);
            amount = amount.saturating_add(row_amount);
            let month: &mut i64 = months.entry(month_of(date)).or_default();
            *month = month.saturating_add(row_amount);
        }
    }
    let overview = PayerOverview {
        recurring_id,
        registered_count: count,
        registered_amount: amount,
    };
    Ok((overview, months))
}

/// The first installment of each stretch in which the payers' fixed parts
/// add up to more than the installment.
fn fixed_parts_warnings(loan: &LoanView, rows: &[LoanScheduleRow]) -> Vec<LoanWarning> {
    let mut out = Vec::new();
    let mut above = false;
    for row in rows {
        let now_above = payers::fixed_above(row.payment.saturating_add(row.fee), &loan.payers);
        if now_above && !above {
            out.push(LoanWarning::FixedPartsAboveInstallment { number: row.number });
        }
        above = now_above;
    }
    out
}

/// `loan` on `today`, from its `schedule`.
fn overview(
    loan: &LoanView,
    schedule: LoanSchedule,
    today: Date,
    registered: Vec<(PayerOverview, BTreeMap<Month, i64>)>,
) -> LoanOverview {
    let paid = schedule
        .rows
        .iter()
        .take_while(|row| row.due_date <= today)
        .count();
    let (done, left) = schedule.rows.split_at(paid);
    let interest = |rows: &[LoanScheduleRow]| {
        rows.iter()
            .fold(0_i64, |sum, row| sum.saturating_add(row.interest))
    };
    let residual = residual_on(loan, &schedule, paid, today);
    let next = left.first();
    let due_amount = done.iter().fold(0_i64, |sum, row| {
        sum.saturating_add(row.payment).saturating_add(row.fee)
    });
    let due_months = done
        .iter()
        .map(|row| month_of(row.due_date))
        .collect::<BTreeSet<_>>();
    let registered_months = (!registered.is_empty()).then(|| {
        let every = due_months
            .iter()
            .filter(|month| {
                registered
                    .iter()
                    .all(|(_, months)| months.contains_key(month))
            })
            .count();
        u32::try_from(every).unwrap_or(u32::MAX)
    });
    // Over the months `due_amount` covers, so the two compare.
    let registered_amount = registered
        .iter()
        .flat_map(|(_, months)| months.iter())
        .filter(|(month, _)| due_months.contains(month))
        .fold(0_i64, |sum, (_, amount)| sum.saturating_add(*amount));
    let mut warnings = schedule.warnings.clone();
    warnings.extend(fixed_parts_warnings(loan, &schedule.rows));
    let payers: Vec<PayerOverview> = registered.into_iter().map(|(payer, _)| payer).collect();
    LoanOverview {
        loan_id: loan.id,
        residual,
        paid_count: u32::try_from(paid).unwrap_or(u32::MAX),
        total_count: u32::try_from(schedule.rows.len()).unwrap_or(u32::MAX),
        next_due: next.map(|row| row.due_date),
        next_payment: next.map(|row| row.payment.saturating_add(row.fee)),
        capital_repaid: loan.terms.principal.saturating_sub(residual),
        interest_paid: interest(done),
        interest_left: interest(left),
        end_date: schedule.rows.last().map(|row| row.due_date),
        taeg_ppm: schedule.taeg_ppm,
        total_cost: schedule.total_cost,
        payers,
        registered_months,
        registered_amount,
        due_amount,
        warnings,
    }
}

/// The debt on `today`, once the first `paid` installments are paid: see
/// [`Core::loan_overview`] for why the last paid row is worked out again
/// and how a repayment is clipped.
fn residual_on(loan: &LoanView, schedule: &LoanSchedule, paid: usize, today: Date) -> i64 {
    let repayments: HashMap<Uuid, (Date, i64)> = loan
        .events
        .iter()
        .filter_map(|view| match view.event {
            LoanEvent::Prepayment { date, amount, .. } => Some((view.id, (date, amount))),
            LoanEvent::RateChange { .. } => None,
        })
        .collect();
    let repay = |mut residual: i64, event_ids: &[Uuid]| {
        for id in event_ids {
            if let Some(&(date, amount)) = repayments.get(id)
                && date <= today
            {
                residual = residual.saturating_sub(amount.min(residual));
            }
        }
        residual
    };
    let first = || repay(loan.terms.principal, &schedule.event_ids_before_first);
    let Some(last) = paid.checked_sub(1) else {
        return first();
    };
    let before = match last.checked_sub(1) {
        Some(previous) => schedule.rows[previous].residual,
        None => first(),
    };
    let row = &schedule.rows[last];
    repay(before.saturating_sub(row.capital), &row.event_ids)
}
