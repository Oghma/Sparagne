//! Recurring template commands and the pending-periods query. A template is a
//! plan, not a transaction: it is materialized one period at a time by
//! `ExecuteRecurring` (or dismissed by `SkipRecurring`). A period is pending
//! while it has no row in `recurring_runs`, so periods missed while the app was
//! closed are backfilled for free.

use std::collections::HashSet;

use crate::when::OffsetDateTime;
use jiff::civil::Date;
use rusqlite::{Connection, Row, Transaction, params};
use uuid::Uuid;

use super::{Cx, check_amount, parse_date, require_active_flow};

use crate::when;
use crate::{
    Core, DomainError, Entry, RecurringPatch, Result, TransactionKind,
    command::explicit_person,
    normalize_category_key,
    recurring::{PendingRecurring, RecurringRunView, RecurringView, RunOutcome, Schedule},
    refuse_if,
    store::{exists, json_column, parse_column, query_all, query_one},
};

/// Borrowed view of `Command::CreateRecurring`.
pub(super) struct RecurringSpec<'a> {
    pub kind: TransactionKind,
    pub amount: i64,
    pub wallet_id: Option<Uuid>,
    pub flow_id: Option<Uuid>,
    pub category: Option<&'a str>,
    pub note: Option<&'a str>,
    pub schedule: Schedule,
    /// Already resolved: the owner the command names, else its author.
    pub owner: &'a str,
    /// A transfer's destination.
    pub to_wallet_id: Option<Uuid>,
}

pub(super) fn create_recurring(cx: Cx<'_>, spec: &RecurringSpec<'_>) -> Result<Uuid> {
    super::require_vault(cx.tx, cx.env.vault_id)?;
    refuse_if(
        spec.kind == TransactionKind::TransferFlow,
        "recurring kind must be income, expense, refund or transfer_wallet",
    )?;
    check_amount(spec.amount)?;
    spec.schedule.validate()?;
    check_wallet(cx.tx, cx.env.vault_id, spec.wallet_id)?;
    check_flow(cx.tx, cx.env.vault_id, spec.flow_id)?;
    let category = normalize_category(spec.category)?;
    if spec.kind == TransactionKind::TransferWallet {
        refuse_if(
            spec.flow_id.is_some() || category.is_some(),
            "a transfer has no envelope or category",
        )?;
        // The owner is already resolved: anything but the author was named.
        refuse_if(spec.owner != cx.env.author, "a transfer has no owner")?;
        check_transfer_wallets(cx.tx, cx.env.vault_id, spec.wallet_id, spec.to_wallet_id)?;
    } else if spec.to_wallet_id.is_some() {
        return Err(DomainError::invalid_command(
            "only a transfer has a destination wallet",
        ));
    }
    let note = super::normalize_note(spec.note);
    cx.tx.execute(
        "INSERT INTO recurring_templates
            (id, vault_id, kind, amount, wallet_id, flow_id, category, note, schedule, enabled, archived_at, created_by, created_at, owner, to_wallet_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, 1, NULL, ?10, ?11, ?12, ?13)",
        params![
            cx.env.id,
            cx.env.vault_id,
            spec.kind,
            spec.amount,
            spec.wallet_id,
            spec.flow_id,
            category,
            note,
            serde_json::to_string(&spec.schedule)?,
            cx.env.author,
            cx.now,
            spec.owner,
            spec.to_wallet_id,
        ],
    )?;
    Ok(cx.env.id)
}

pub(super) fn update_recurring(
    cx: Cx<'_>,
    recurring_id: Uuid,
    patch: &RecurringPatch,
) -> Result<()> {
    let current = load_template(cx.tx, cx.env.vault_id, recurring_id)?;
    refuse_if(current.archived, "recurring is archived")?;
    refuse_if(patch.is_empty(), "nothing to update")?;
    let is_transfer = current.kind == TransactionKind::TransferWallet;
    if is_transfer {
        refuse_if(
            patch.flow_id.is_some()
                || patch
                    .category
                    .as_deref()
                    .is_some_and(|c| !c.trim().is_empty())
                || explicit_person(patch.owner.as_deref()).is_some(),
            "a transfer has no envelope, category or owner",
        )?;
    } else if patch.to_wallet_id.is_some() {
        return Err(DomainError::invalid_command(
            "only a transfer has a destination wallet",
        ));
    }

    let amount = patch.amount.unwrap_or(current.amount);
    check_amount(amount)?;
    let schedule = patch.schedule.unwrap_or(current.schedule);
    schedule.validate()?;
    check_wallet(cx.tx, cx.env.vault_id, patch.wallet_id)?;
    let wallet_id = patch.wallet_id.or(current.wallet_id);
    let to_wallet_id = patch.to_wallet_id.or(current.to_wallet_id);
    if is_transfer && (patch.wallet_id.is_some() || patch.to_wallet_id.is_some()) {
        check_transfer_wallets(cx.tx, cx.env.vault_id, wallet_id, to_wallet_id)?;
    }
    check_flow(cx.tx, cx.env.vault_id, patch.flow_id)?;
    let flow_id = patch.flow_id.or(current.flow_id);
    let category = match patch.category.as_deref() {
        Some(text) => normalize_category(Some(text))?,
        None => current.category,
    };
    let note = super::patched_note(patch.note.as_deref(), current.note);
    let enabled = patch.enabled.unwrap_or(current.enabled);
    // A blank owner gives the template back to whoever created it.
    let owner = match patch.owner.as_deref() {
        Some(text) => match explicit_person(Some(text)) {
            Some(name) => name.to_string(),
            None => template_creator(cx.tx, recurring_id)?,
        },
        None => current.owner,
    };

    cx.tx.execute(
        "UPDATE recurring_templates
         SET amount = ?1, wallet_id = ?2, flow_id = ?3, category = ?4, note = ?5,
             schedule = ?6, enabled = ?7, owner = ?8, to_wallet_id = ?9
         WHERE id = ?10",
        params![
            amount,
            wallet_id,
            flow_id,
            category,
            note,
            serde_json::to_string(&schedule)?,
            enabled,
            owner,
            to_wallet_id,
            recurring_id,
        ],
    )?;
    Ok(())
}

pub(super) fn set_recurring_archived(cx: Cx<'_>, recurring_id: Uuid, archived: bool) -> Result<()> {
    let current = load_template(cx.tx, cx.env.vault_id, recurring_id)?.archived;
    super::set_archived_at(
        cx,
        "recurring_templates",
        "recurring",
        recurring_id,
        current,
        archived,
    )
}

/// Borrowed view of `Command::ExecuteRecurring`.
#[derive(Clone, Copy)]
pub(super) struct Execution<'a> {
    pub recurring_id: Uuid,
    pub period_date: Date,
    pub occurred_at: OffsetDateTime,
    pub person: Option<&'a str>,
    /// The period's own amount, `None` = the template's.
    pub amount: Option<i64>,
}

/// Posts the template as an entry (a refund included) or as a wallet transfer,
/// then records the run. `person` is the
/// command's, never the template's owner (see `Command::ExecuteRecurring`);
/// `amount`, when given, is the entry's instead of the template's.
pub(super) fn execute_recurring(cx: Cx<'_>, execution: &Execution<'_>) -> Result<Uuid> {
    let Execution {
        recurring_id,
        period_date,
        occurred_at,
        person,
        amount,
    } = *execution;
    let template = due_template(cx.tx, cx.env.vault_id, recurring_id, period_date)?;
    // Checked like any other when it is posted: `> 0`.
    let amount = amount.unwrap_or(template.amount);
    if template.kind == TransactionKind::TransferWallet {
        refuse_if(
            explicit_person(person).is_some(),
            "a transfer has no person",
        )?;
        let (Some(from), Some(to)) = (template.wallet_id, template.to_wallet_id) else {
            return Err(DomainError::invalid_command(
                "a transfer needs both wallets",
            ));
        };
        super::transfer_wallet(
            cx.tx,
            cx.env,
            amount,
            from,
            to,
            template.note.as_deref(),
            occurred_at,
        )?;
    } else {
        let entry = Entry {
            amount,
            wallet_id: template.wallet_id,
            flow_id: template.flow_id,
            category: template.category,
            note: template.note,
            occurred_at,
            person: person.map(str::to_string),
        };
        super::entry(cx.tx, cx.env, template.kind, &entry)?;
    }
    insert_run(
        cx,
        recurring_id,
        period_date,
        RunOutcome::Executed,
        Some(cx.env.id),
    )?;
    Ok(cx.env.id)
}

pub(super) fn skip_recurring(cx: Cx<'_>, recurring_id: Uuid, period_date: Date) -> Result<()> {
    due_template(cx.tx, cx.env.vault_id, recurring_id, period_date)?;
    insert_run(cx, recurring_id, period_date, RunOutcome::Skipped, None)
}

impl Core {
    /// Templates of a vault, oldest first.
    pub fn list_recurring(
        &self,
        vault_id: Uuid,
        include_archived: bool,
    ) -> Result<Vec<RecurringView>> {
        query_all(
            &self.conn,
            &format!(
                "SELECT {TEMPLATE_COLUMNS} FROM recurring_templates
                 WHERE vault_id = ?1 AND (?2 OR archived_at IS NULL)
                 ORDER BY created_at, id"
            ),
            params![vault_id, include_archived],
            template_view,
        )
    }

    /// Enabled, non-archived templates with at least one period that has
    /// neither been executed nor skipped, `today` included.
    ///
    /// `today` comes from the caller (system timezone): the core never guesses
    /// a timezone.
    pub fn pending_recurring(&self, vault_id: Uuid, today: Date) -> Result<Vec<PendingRecurring>> {
        let templates = self.list_recurring(vault_id, false)?;
        let mut stmt = self
            .conn
            .prepare("SELECT period_date FROM recurring_runs WHERE recurring_id = ?1")?;
        let mut out = Vec::new();
        for template in templates {
            if !template.enabled {
                continue;
            }
            let mut due = template.schedule.due_until(today);
            if due.is_empty() {
                continue;
            }
            let handled: HashSet<Date> = stmt
                .query_map(params![template.id], |r| parse_column(r, 0, parse_date))?
                .collect::<rusqlite::Result<_>>()?;
            due.retain(|date| !handled.contains(date));
            if !due.is_empty() {
                out.push(PendingRecurring { template, due });
            }
        }
        Ok(out)
    }

    /// Periods of a template the user has already decided on, oldest first.
    pub fn recurring_runs(
        &self,
        vault_id: Uuid,
        recurring_id: Uuid,
    ) -> Result<Vec<RecurringRunView>> {
        load_template(&self.conn, vault_id, recurring_id)?;
        query_all(
            &self.conn,
            "SELECT period_date, outcome, transaction_id FROM recurring_runs
             WHERE recurring_id = ?1 ORDER BY period_date",
            params![recurring_id],
            |r| {
                Ok(RecurringRunView {
                    period_date: parse_column(r, 0, parse_date)?,
                    outcome: r.get(1)?,
                    transaction_id: r.get(2)?,
                })
            },
        )
    }
}

const TEMPLATE_COLUMNS: &str = "id, kind, amount, wallet_id, flow_id, category, note, schedule, \
     enabled, archived_at, owner, to_wallet_id";

/// A [`RecurringView`] from a [`TEMPLATE_COLUMNS`] row.
fn template_view(r: &Row<'_>) -> rusqlite::Result<RecurringView> {
    Ok(RecurringView {
        id: r.get(0)?,
        kind: r.get(1)?,
        amount: r.get(2)?,
        wallet_id: r.get(3)?,
        flow_id: r.get(4)?,
        category: r.get(5)?,
        note: r.get(6)?,
        schedule: json_column(r, 7)?,
        enabled: r.get(8)?,
        archived: r.get::<_, Option<i64>>(9)?.is_some(),
        owner: r.get(10)?,
        to_wallet_id: r.get(11)?,
    })
}

/// The author of the template's `CreateRecurring`, the owner a blank one
/// falls back to.
fn template_creator(tx: &Transaction<'_>, recurring_id: Uuid) -> Result<String> {
    Ok(tx.query_row(
        "SELECT created_by FROM recurring_templates WHERE id = ?1",
        params![recurring_id],
        |r| r.get(0),
    )?)
}

fn load_template(conn: &Connection, vault_id: Uuid, recurring_id: Uuid) -> Result<RecurringView> {
    query_one(
        conn,
        "recurring",
        &format!(
            "SELECT {TEMPLATE_COLUMNS} FROM recurring_templates WHERE id = ?1 AND vault_id = ?2"
        ),
        params![recurring_id, vault_id],
        template_view,
    )
}

/// The template of a period that can still be executed or skipped.
fn due_template(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    recurring_id: Uuid,
    period_date: Date,
) -> Result<RecurringView> {
    let template = load_template(tx, vault_id, recurring_id)?;
    refuse_if(template.archived, "recurring is archived")?;
    refuse_if(!template.enabled, "recurring is disabled")?;
    refuse_if(
        !template.schedule.is_occurrence(period_date),
        "period_date is not a due date",
    )?;
    let handled = exists(
        tx,
        "SELECT 1 FROM recurring_runs WHERE recurring_id = ?1 AND period_date = ?2",
        params![recurring_id, when::date_text(period_date)],
    )?;
    if handled {
        return Err(DomainError::AlreadyExists(format!(
            "run for {}",
            when::date_text(period_date)
        )));
    }
    Ok(template)
}

fn insert_run(
    cx: Cx<'_>,
    recurring_id: Uuid,
    period_date: Date,
    outcome: RunOutcome,
    transaction_id: Option<Uuid>,
) -> Result<()> {
    cx.tx.execute(
        "INSERT INTO recurring_runs
            (recurring_id, period_date, outcome, transaction_id, command_id, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            recurring_id,
            when::date_text(period_date),
            outcome,
            transaction_id,
            cx.env.id,
            cx.now,
        ],
    )?;
    Ok(())
}

/// A transfer template moves between two different, active wallets, both
/// named: unlike an entry there is no "the only wallet" to fall back on.
fn check_transfer_wallets(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    from: Option<Uuid>,
    to: Option<Uuid>,
) -> Result<()> {
    let (Some(from), Some(to)) = (from, to) else {
        return Err(DomainError::invalid_command(
            "a transfer needs both wallets",
        ));
    };
    refuse_if(from == to, "from and to must differ")?;
    check_wallet(tx, vault_id, Some(from))?;
    check_wallet(tx, vault_id, Some(to))
}

fn check_wallet(tx: &Transaction<'_>, vault_id: Uuid, wallet_id: Option<Uuid>) -> Result<()> {
    if wallet_id.is_some() {
        super::resolve_wallet(tx, vault_id, wallet_id)?;
    }
    Ok(())
}

fn check_flow(tx: &Transaction<'_>, vault_id: Uuid, flow_id: Option<Uuid>) -> Result<()> {
    match flow_id {
        Some(id) => require_active_flow(tx, vault_id, id),
        None => Ok(()),
    }
}

/// Category text kept as typed; only its normalized key is checked here, the
/// category itself is created (or matched by alias) at execution time.
fn normalize_category(input: Option<&str>) -> Result<Option<String>> {
    let Some(raw) = input.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    normalize_category_key(raw)?;
    Ok(Some(raw.to_string()))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use crate::{
        Command, CommandEnvelope, Currency, FlowMode, TransactionView, recurring::Frequency,
    };

    /// An executed period is the entry its template describes: the same row
    /// and legs as an expense typed with the template's fields, for the
    /// person the command names.
    #[test]
    fn an_execution_posts_the_entry_of_its_template() {
        let mut core = Core::open_in_memory().unwrap();
        let vault = core
            .execute(CommandEnvelope::create_vault(
                "alice",
                "Casa",
                Currency::Eur,
            ))
            .unwrap()
            .command_id;
        let mut run = |command| {
            core.execute(CommandEnvelope::new(vault, "alice", command))
                .unwrap()
                .result_id
                .unwrap()
        };
        let at: OffsetDateTime = "2026-01-01T09:00:00+01:00".parse().unwrap();
        let wallet = run(Command::CreateWallet {
            name: "Cash".to_string(),
            opening_balance: 10_000,
            occurred_at: at,
        });
        let flow = run(Command::CreateFlow {
            name: "Home".to_string(),
            mode: FlowMode::Unlimited,
            allow_negative: false,
            opening_allocation: 5_000,
            occurred_at: at,
        });
        let entry = Entry {
            amount: 2_500,
            wallet_id: Some(wallet),
            flow_id: Some(flow),
            category: Some(" Rent ".to_string()),
            note: Some(" monthly ".to_string()),
            occurred_at: at,
            person: Some("bob".to_string()),
        };
        let template = run(Command::CreateRecurring {
            transaction_kind: TransactionKind::Expense,
            amount: entry.amount,
            wallet_id: entry.wallet_id,
            flow_id: entry.flow_id,
            category: entry.category.clone(),
            note: entry.note.clone(),
            schedule: Schedule {
                frequency: Frequency::Monthly { day: 1 },
                interval: 1,
                start_date: at.local_date(),
                end_date: None,
            },
            owner: None,
            to_wallet_id: None,
        });
        let executed = run(Command::ExecuteRecurring {
            recurring_id: template,
            period_date: at.local_date(),
            occurred_at: at,
            person: entry.person.clone(),
            amount: None,
        });
        let typed = run(Command::Expense(entry));

        let executed = core.transaction(vault, executed).unwrap();
        let typed = core.transaction(vault, typed).unwrap();
        assert_eq!(
            TransactionView {
                id: typed.id,
                ..executed
            },
            typed
        );
        assert_eq!(typed.person, "bob");
    }
}
