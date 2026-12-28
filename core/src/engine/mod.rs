//! Applying commands to the projection and appending them to the log. Every
//! command runs inside one SQLite transaction, its own or a savepoint of one
//! it shares: validation, state changes and the log row go in together or not
//! at all.

mod allocation;
mod asset;
pub(crate) mod entities;
mod holding;
mod loan;
mod recurring;
mod update;

use crate::when::OffsetDateTime;
use jiff::civil::Date;
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use uuid::Uuid;

use update::Leg;

use crate::when;
use crate::{
    Command, CommandEnvelope, Core, DomainError, Entry, Flow, FlowMode, Receipt, Result,
    TargetKind, TransactionKind,
    category::{OPENING_KEY, UNCATEGORIZED_KEY, normalize_category_key, validate_category_name},
    command::explicit_person,
    flow::UNALLOCATED_NAME,
    refuse_amount_if, refuse_if,
    store::{exists, query_all, query_one},
};

impl Core {
    /// Apply a command. A command id already in the log is a no-op that
    /// returns the original receipt (idempotency).
    pub fn execute(&mut self, env: CommandEnvelope) -> Result<Receipt> {
        let tx = self.conn.transaction()?;
        let receipt = execute_one(&tx, &env, when::unix_seconds(jiff::Timestamp::now()))?;
        tx.commit()?;
        Ok(receipt)
    }

    /// Applies `envelopes` in order, all of them or none: the first domain
    /// error rolls the batch back and is returned unchanged. Every envelope
    /// must target the same vault (`InvalidCommand` otherwise); an id already
    /// in the log, or repeated in the batch, is deduplicated like in
    /// [`Core::execute`]; an empty batch writes nothing.
    ///
    /// Atomic on this device only: every command keeps its own seq and log
    /// row, so the outbox pushes them one by one and the server (or a later
    /// rebase) accepts or refuses each on its own.
    pub fn execute_batch(&mut self, envelopes: Vec<CommandEnvelope>) -> Result<Vec<Receipt>> {
        let tx = self.conn.transaction()?;
        let receipts = execute_all(&tx, &envelopes)?;
        tx.commit()?;
        Ok(receipts)
    }

    /// Restores the transactions of `ids` still voided, one command each, all
    /// of them or none. A row that is live, or gone, is left out.
    ///
    /// Rows voided together may need one another: an expense the income that
    /// paid for it, an income under a cap the expense that made room. So they
    /// go in the order they were first written, which held once, and the ones
    /// refused are tried again after the others, until none goes through; the
    /// first refusal left is then the error.
    pub fn restore_transactions(
        &mut self,
        vault_id: Uuid,
        author: &str,
        ids: &[Uuid],
    ) -> Result<Vec<Receipt>> {
        let tx = self.conn.transaction()?;
        let now = when::unix_seconds(jiff::Timestamp::now());
        let mut waiting: Vec<(i64, Uuid)> = Vec::new();
        for id in ids {
            let written = tx
                .prepare_cached(
                    "SELECT rowid FROM transactions
                     WHERE id = ?1 AND vault_id = ?2 AND voided_at IS NOT NULL",
                )?
                .query_row(params![id, vault_id], |r| r.get(0))
                .optional()?;
            waiting.extend(written.map(|order| (order, *id)));
        }
        waiting.sort_unstable();
        waiting.dedup();
        let mut receipts = Vec::with_capacity(waiting.len());
        while !waiting.is_empty() {
            let mut refused = Vec::new();
            for &(order, transaction_id) in &waiting {
                let command = Command::RestoreTransaction { transaction_id };
                let env = CommandEnvelope::new(vault_id, author, command);
                match in_savepoint(&tx, || execute_one(&tx, &env, now))? {
                    Ok(receipt) => receipts.push(receipt),
                    Err(err) => refused.push(((order, transaction_id), err)),
                }
            }
            if refused.len() == waiting.len() {
                return Err(refused.swap_remove(0).1);
            }
            waiting = refused.into_iter().map(|(row, _)| row).collect();
        }
        tx.commit()?;
        Ok(receipts)
    }

    /// Runs `work` with a [`Writer`], for a caller with many commands that
    /// stand or fall each on its own: they share one SQLite transaction, so
    /// they cost one commit between them, and a refused one still undoes only
    /// itself.
    ///
    /// What went in before `work` fails stays in, as if every command had
    /// been committed by itself; `work`'s own error is the one returned.
    pub fn write_many<T>(&mut self, work: impl FnOnce(&Writer<'_>) -> Result<T>) -> Result<T> {
        let tx = self.conn.transaction()?;
        let done = work(&Writer { tx: &tx });
        let committed = tx.commit();
        let done = done?;
        committed?;
        Ok(done)
    }
}

/// Executes commands inside the transaction of [`Core::write_many`], each
/// call under a savepoint of its own.
pub struct Writer<'a> {
    tx: &'a Transaction<'a>,
}

impl std::fmt::Debug for Writer<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Writer").finish_non_exhaustive()
    }
}

impl Writer<'_> {
    /// [`Core::execute`].
    pub fn execute(&self, env: &CommandEnvelope) -> Result<Receipt> {
        let now = when::unix_seconds(jiff::Timestamp::now());
        in_savepoint(self.tx, || execute_one(self.tx, env, now))?
    }

    /// [`Core::execute_batch`]: all of `envelopes` or none.
    pub fn execute_batch(&self, envelopes: &[CommandEnvelope]) -> Result<Vec<Receipt>> {
        in_savepoint(self.tx, || execute_all(self.tx, envelopes))?
    }

    /// The receipt [`Self::execute`] answers for a command already in the log,
    /// `None` for one the log does not hold. A server that refuses commands
    /// for reasons the log does not record (who is a member) asks first, so
    /// that pushing the same command twice keeps answering the same seq.
    pub fn receipt(&self, command_id: Uuid) -> Result<Option<Receipt>> {
        existing_receipt(self.tx, command_id)
    }
}

/// `envelopes` in order inside the caller's transaction, which the caller
/// gives up on an error.
fn execute_all(tx: &Transaction<'_>, envelopes: &[CommandEnvelope]) -> Result<Vec<Receipt>> {
    let Some(first) = envelopes.first() else {
        return Ok(Vec::new());
    };
    let vault_id = first.vault_id;
    if let Some(stray) = envelopes.iter().find(|env| env.vault_id != vault_id) {
        return Err(DomainError::invalid_command(format!(
            "batch: command {} belongs to vault {}, not {vault_id}",
            stray.id, stray.vault_id
        )));
    }
    let now = when::unix_seconds(jiff::Timestamp::now());
    envelopes
        .iter()
        .map(|env| execute_one(tx, env, now))
        .collect()
}

/// Runs `work` under a savepoint and undoes it, and only it, when it fails.
/// The outer error is SQLite refusing the savepoint itself: the surrounding
/// transaction is then not to be relied on.
pub(crate) fn in_savepoint<T>(
    tx: &Transaction<'_>,
    work: impl FnOnce() -> Result<T>,
) -> Result<Result<T>> {
    tx.execute_batch("SAVEPOINT sparagne_apply")?;
    let done = work();
    tx.execute_batch(match done {
        Ok(_) => "RELEASE sparagne_apply",
        Err(_) => "ROLLBACK TO sparagne_apply; RELEASE sparagne_apply",
    })?;
    Ok(done)
}

/// One envelope inside the caller's transaction: the original receipt when
/// the log already holds its id, otherwise the command applied at the next
/// seq of its vault.
fn execute_one(tx: &Transaction<'_>, env: &CommandEnvelope, now: i64) -> Result<Receipt> {
    if let Some(receipt) = existing_receipt(tx, env.id)? {
        return Ok(receipt);
    }
    let seq = next_seq(tx, env.vault_id)?;
    let result_id = apply_envelope(tx, env, seq, None, now)?;
    Ok(Receipt {
        command_id: env.id,
        seq,
        result_id,
        deduplicated: false,
    })
}

/// The receipt of a command already in the log (`deduplicated`), `None` for
/// one the log does not hold.
pub(crate) fn existing_receipt(conn: &Connection, command_id: Uuid) -> Result<Option<Receipt>> {
    let row = conn
        .prepare_cached("SELECT seq, result_id FROM commands WHERE id = ?1")?
        .query_row(params![command_id], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, Option<Uuid>>(1)?))
        })
        .optional()?;
    Ok(row.map(|(seq, result_id)| Receipt {
        command_id,
        seq,
        result_id,
        deduplicated: true,
    }))
}

pub(crate) fn check_amount(amount: i64) -> Result<()> {
    refuse_amount_if(amount <= 0, "amount must be > 0")
}

pub(crate) fn require_active_flow(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    flow_id: Uuid,
) -> Result<()> {
    refuse_if(
        load_flow(tx, vault_id, flow_id)?.archived,
        "flow is archived",
    )
}

fn parse_date(value: &str) -> Result<Date> {
    when::parse_date(value)
        .map_err(|_| DomainError::Storage(format!("invalid period date '{value}'")))
}

/// Next free local position in a vault's log. Rejected rows count: seq is a
/// key, not a measure of how much was applied.
pub(crate) fn next_seq(tx: &Transaction<'_>, vault_id: Uuid) -> Result<i64> {
    Ok(tx
        .prepare_cached("SELECT COALESCE(MAX(seq), 0) + 1 FROM commands WHERE vault_id = ?1")?
        .query_row(params![vault_id], |r| r.get(0))?)
}

/// Applies one envelope inside an open transaction at an explicit position and
/// appends its log row. The caller owns the transaction, the seq and the
/// idempotency check, which is what lets a rebase rebuild a whole vault in one
/// transaction.
pub(crate) fn apply_envelope(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    seq: i64,
    server_seq: Option<i64>,
    now: i64,
) -> Result<Option<Uuid>> {
    let result_id = apply(tx, env, now)?;
    log_row(tx, env, seq, server_seq, now, LogRow::Applied(result_id))?;
    Ok(result_id)
}

/// Same as [`apply_envelope`], but a domain failure only rolls the command
/// back: `Ok(Some(err))` means nothing of it was written and the surrounding
/// transaction is still usable.
pub(crate) fn try_apply_envelope(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    seq: i64,
    server_seq: Option<i64>,
    now: i64,
) -> Result<Option<DomainError>> {
    let applied = in_savepoint(tx, || apply_envelope(tx, env, seq, server_seq, now))?;
    Ok(applied.err())
}

/// A command that went through, or one the server or a rebase refused, kept for the UI.
pub(crate) enum LogRow {
    Applied(Option<Uuid>),
    /// `<code>: <message>`.
    Rejected(String),
}

pub(crate) fn log_row(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    seq: i64,
    server_seq: Option<i64>,
    created_at: i64,
    row: LogRow,
) -> Result<()> {
    let (status, result_id, rejection) = match row {
        LogRow::Applied(result_id) => ("applied", result_id, None),
        LogRow::Rejected(reason) => ("rejected", None, Some(reason)),
    };
    tx.prepare_cached(
        "INSERT INTO commands
            (id, vault_id, seq, author, kind, payload, occurred_at, created_at,
             status, rejection, result_id, server_seq)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
    )?
    .execute(params![
        env.id,
        env.vault_id,
        seq,
        env.author,
        env.command.kind_name(),
        serde_json::to_string(&env.command)?,
        env.command.occurred_at().map(|d| d.unix_seconds()),
        created_at,
        status,
        rejection,
        result_id,
        server_seq,
    ])?;
    Ok(())
}

/// What every handler works with: the open transaction, the command's
/// envelope and the instant it is applied at.
#[derive(Clone, Copy)]
struct Cx<'a> {
    tx: &'a Transaction<'a>,
    env: &'a CommandEnvelope,
    now: i64,
}

fn apply(tx: &Transaction<'_>, env: &CommandEnvelope, now: i64) -> Result<Option<Uuid>> {
    let cx = Cx { tx, env, now };
    match &env.command {
        Command::CreateVault { name, currency } => {
            create_vault(tx, env, name, currency.code(), now).map(Some)
        }
        Command::RenameVault { name } => rename_vault(tx, env, name).map(|()| None),
        Command::DeleteVault => delete_vault(tx, env).map(|()| None),
        Command::CreateWallet {
            name,
            opening_balance,
            occurred_at,
        } => create_wallet(tx, env, name, *opening_balance, *occurred_at, now).map(Some),
        Command::CreateFlow {
            name,
            mode,
            allow_negative,
            opening_allocation,
            occurred_at,
        } => create_flow(
            tx,
            env,
            &FlowSpec {
                name,
                mode: *mode,
                allow_negative: *allow_negative,
                opening_allocation: *opening_allocation,
                occurred_at: *occurred_at,
            },
            now,
        )
        .map(Some),
        Command::RenameWallet { wallet_id, name } => {
            entities::rename_wallet(cx, *wallet_id, name).map(|()| None)
        }
        Command::ArchiveWallet { wallet_id } => {
            entities::set_wallet_archived(cx, *wallet_id, true).map(|()| None)
        }
        Command::RestoreWallet { wallet_id } => {
            entities::set_wallet_archived(cx, *wallet_id, false).map(|()| None)
        }
        Command::UpdateFlow {
            flow_id,
            name,
            mode,
            allow_negative,
        } => entities::update_flow(cx, *flow_id, name.as_deref(), *mode, *allow_negative)
            .map(|()| None),
        Command::ArchiveFlow { flow_id } => {
            entities::set_flow_archived(cx, *flow_id, true).map(|()| None)
        }
        Command::RestoreFlow { flow_id } => {
            entities::set_flow_archived(cx, *flow_id, false).map(|()| None)
        }
        Command::CreateCategory { name } => create_category(tx, env, name).map(Some),
        Command::RenameCategory { category_id, name } => {
            entities::rename_category(cx, *category_id, name).map(|()| None)
        }
        Command::ArchiveCategory { category_id } => {
            entities::set_category_archived(cx, *category_id, true).map(|()| None)
        }
        Command::RestoreCategory { category_id } => {
            entities::set_category_archived(cx, *category_id, false).map(|()| None)
        }
        Command::AddAlias { category_id, alias } => {
            entities::add_alias(cx, *category_id, alias).map(Some)
        }
        Command::RemoveAlias { category_id, alias } => {
            entities::remove_alias(cx, *category_id, alias).map(|()| None)
        }
        Command::MergeCategory {
            source_id,
            target_id,
        } => entities::merge_category(cx, *source_id, *target_id).map(|()| None),
        Command::Income(e) => entry(tx, env, TransactionKind::Income, e).map(Some),
        Command::Expense(e) => entry(tx, env, TransactionKind::Expense, e).map(Some),
        Command::Refund(e) => entry(tx, env, TransactionKind::Refund, e).map(Some),
        Command::TransferWallet {
            amount,
            from_wallet_id,
            to_wallet_id,
            note,
            occurred_at,
        } => transfer_wallet(
            tx,
            env,
            *amount,
            *from_wallet_id,
            *to_wallet_id,
            note.as_deref(),
            *occurred_at,
        )
        .map(Some),
        Command::TransferFlow {
            amount,
            from_flow_id,
            to_flow_id,
            note,
            occurred_at,
        } => {
            let category = system_category_id(tx, env.vault_id, UNCATEGORIZED_KEY)?;
            post_transfer_flow(
                tx,
                env,
                FlowTransfer {
                    id: env.id,
                    amount: *amount,
                    from: *from_flow_id,
                    to: *to_flow_id,
                    category_id: category,
                    note: normalize_note(note.as_deref()),
                    occurred_at: *occurred_at,
                },
            )
            .map(Some)
        }
        Command::UpdateTransaction {
            transaction_id,
            patch,
        } => update::update_transaction(tx, env, *transaction_id, patch).map(|()| None),
        Command::VoidTransaction { transaction_id } => {
            void_transaction(tx, env, *transaction_id, now).map(|()| None)
        }
        Command::RestoreTransaction { transaction_id } => {
            restore_transaction(tx, env, *transaction_id).map(|()| None)
        }
        Command::CreateRecurring {
            transaction_kind,
            amount,
            wallet_id,
            flow_id,
            category,
            note,
            schedule,
            owner,
            to_wallet_id,
        } => recurring::create_recurring(
            cx,
            &recurring::RecurringSpec {
                kind: *transaction_kind,
                amount: *amount,
                wallet_id: *wallet_id,
                flow_id: *flow_id,
                category: category.as_deref(),
                note: note.as_deref(),
                schedule: *schedule,
                owner: person_or_author(owner.as_deref(), env),
                to_wallet_id: *to_wallet_id,
            },
        )
        .map(Some),
        Command::UpdateRecurring {
            recurring_id,
            patch,
        } => recurring::update_recurring(cx, *recurring_id, patch).map(|()| None),
        Command::ArchiveRecurring { recurring_id } => {
            recurring::set_recurring_archived(cx, *recurring_id, true).map(|()| None)
        }
        Command::RestoreRecurring { recurring_id } => {
            recurring::set_recurring_archived(cx, *recurring_id, false).map(|()| None)
        }
        Command::ExecuteRecurring {
            recurring_id,
            period_date,
            occurred_at,
            person,
            amount,
        } => recurring::execute_recurring(
            cx,
            &recurring::Execution {
                recurring_id: *recurring_id,
                period_date: *period_date,
                occurred_at: *occurred_at,
                person: person.as_deref(),
                amount: *amount,
            },
        )
        .map(Some),
        Command::SkipRecurring {
            recurring_id,
            period_date,
        } => recurring::skip_recurring(cx, *recurring_id, *period_date).map(|()| None),
        Command::CreateAllocationPlan { schedule, lines } => {
            allocation::create_plan(cx, schedule, lines).map(Some)
        }
        Command::UpdateAllocationPlan { plan_id, patch } => {
            allocation::update_plan(cx, *plan_id, patch).map(|()| None)
        }
        Command::ExecuteAllocation {
            plan_id,
            period_date,
            occurred_at,
            total,
            moves,
            note,
        } => allocation::execute_allocation(
            cx,
            &allocation::ExecuteSpec {
                plan_id: *plan_id,
                period_date: *period_date,
                occurred_at: *occurred_at,
                total: *total,
                moves,
                note: note.as_deref(),
            },
        )
        .map(|()| None),
        Command::SkipAllocation {
            plan_id,
            period_date,
        } => allocation::skip_allocation(cx, *plan_id, *period_date).map(|()| None),
        Command::ReopenAllocation {
            plan_id,
            period_date,
        } => allocation::reopen_allocation(cx, *plan_id, *period_date).map(|()| None),
        Command::CreateLoan {
            name,
            note,
            terms,
            recurring_id,
        } => loan::create_loan(cx, name, note.as_deref(), terms, *recurring_id).map(Some),
        Command::UpdateLoan { loan_id, patch } => {
            loan::update_loan(cx, *loan_id, patch).map(|()| None)
        }
        Command::SetLoanRecurring {
            loan_id,
            recurring_id,
        } => loan::set_loan_recurring(cx, *loan_id, *recurring_id).map(|()| None),
        Command::ArchiveLoan { loan_id } => {
            loan::set_loan_archived(cx, *loan_id, true).map(|()| None)
        }
        Command::RestoreLoan { loan_id } => {
            loan::set_loan_archived(cx, *loan_id, false).map(|()| None)
        }
        Command::AddLoanEvent { loan_id, event } => {
            loan::add_loan_event(cx, *loan_id, event).map(Some)
        }
        Command::RemoveLoanEvent { loan_id, event_id } => {
            loan::remove_loan_event(cx, *loan_id, *event_id).map(|()| None)
        }
        Command::DeleteLoan { loan_id } => loan::delete_loan(cx, *loan_id).map(|()| None),
        Command::SetLoanPayers { loan_id, payers } => {
            loan::set_loan_payers(cx, *loan_id, payers).map(|()| None)
        }
        Command::SetLoanOwners { loan_id, owners } => {
            loan::set_loan_owners(cx, *loan_id, owners).map(|()| None)
        }
        Command::ClearLoanOwners { loan_id } => {
            loan::clear_loan_owners(cx, *loan_id).map(|()| None)
        }
        Command::SetLoanAsset { loan_id, asset_id } => {
            loan::set_loan_asset(cx, *loan_id, *asset_id).map(|()| None)
        }
        Command::CreateAsset {
            asset_kind,
            name,
            note,
            value,
            acquired_on,
            owners,
        } => asset::create_asset(
            cx,
            &asset::AssetSpec {
                kind: *asset_kind,
                name,
                note: note.as_deref(),
                value: *value,
                acquired_on: *acquired_on,
                owners,
            },
        )
        .map(Some),
        Command::UpdateAsset { asset_id, patch } => {
            asset::update_asset(cx, *asset_id, patch).map(|()| None)
        }
        Command::DeleteAsset { asset_id } => asset::delete_asset(cx, *asset_id).map(|()| None),
        Command::ArchiveAsset { asset_id } => {
            asset::set_asset_archived(cx, *asset_id, true).map(|()| None)
        }
        Command::RestoreAsset { asset_id } => {
            asset::set_asset_archived(cx, *asset_id, false).map(|()| None)
        }
        Command::CreateHolding { details, owners } => {
            holding::create_holding(cx, details, owners).map(Some)
        }
        Command::UpdateHolding { holding_id, patch } => {
            holding::update_holding(cx, *holding_id, patch).map(|()| None)
        }
        Command::ArchiveHolding { holding_id } => {
            holding::archive_holding(cx, *holding_id).map(|()| None)
        }
        Command::RestoreHolding { holding_id } => {
            holding::restore_holding(cx, *holding_id).map(|()| None)
        }
        Command::DeleteHolding { holding_id } => {
            holding::delete_holding(cx, *holding_id).map(|()| None)
        }
        Command::SetHoldingPrice { holding_id, price } => {
            holding::set_holding_price(cx, *holding_id, price).map(|()| None)
        }
        Command::RemoveHoldingPrice { holding_id, date } => {
            holding::remove_holding_price(cx, *holding_id, *date).map(|()| None)
        }
        Command::AddHoldingOperation {
            holding_id,
            operation,
            plan_date,
        } => holding::add_operation(cx, *holding_id, operation, *plan_date).map(Some),
        Command::UpdateHoldingOperation {
            holding_id,
            operation_id,
            operation,
        } => holding::update_operation(cx, *holding_id, *operation_id, operation).map(|()| None),
        Command::RemoveHoldingOperation {
            holding_id,
            operation_id,
        } => holding::remove_operation(cx, *holding_id, *operation_id).map(|()| None),
        Command::RestoreHoldingOperation {
            holding_id,
            operation_id,
        } => holding::restore_operation(cx, *holding_id, *operation_id).map(|()| None),
        Command::SetHoldingPlan { holding_id, plan } => {
            holding::set_plan(cx, *holding_id, plan.as_ref()).map(|()| None)
        }
        Command::SkipHoldingInstallment { holding_id, date } => {
            holding::skip_installment(cx, *holding_id, *date).map(|()| None)
        }
        Command::ReopenHoldingInstallment { holding_id, date } => {
            holding::reopen_installment(cx, *holding_id, *date).map(|()| None)
        }
    }
}

/// The name is a label: any non-blank one will do, even one the author
/// already gave another vault. Nothing here may depend on the other vaults in
/// the database, because a rebase replays this command next to whatever
/// vaults the device holds by then.
fn create_vault(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    name: &str,
    currency: &str,
    now: i64,
) -> Result<Uuid> {
    refuse_if(
        env.vault_id != env.id,
        "create_vault: vault_id must equal the command id",
    )?;
    let name = normalize_name(name, "vault")?;
    tx.execute(
        "INSERT INTO vaults (id, name, currency, owner_user_id, created_at) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![env.id, name, currency, env.author, now],
    )?;
    tx.execute(
        "INSERT INTO flows (id, vault_id, name, system_kind, balance, cap, income_total, allow_negative, archived, created_at)
         VALUES (?1, ?2, ?3, 'unallocated', 0, NULL, NULL, 1, 0, ?4)",
        params![derived_id(env.id, "unallocated"), env.id, UNALLOCATED_NAME, now],
    )?;
    insert_category(
        tx,
        env.id,
        derived_id(env.id, "uncategorized"),
        "Uncategorized",
        UNCATEGORIZED_KEY,
        true,
    )?;
    insert_category(
        tx,
        env.id,
        derived_id(env.id, "opening"),
        "Opening",
        OPENING_KEY,
        true,
    )?;
    Ok(env.id)
}

/// Anyone who may write renames, an editor too, and the owner never changes.
/// Like [`create_vault`] the name is only a label: it may repeat another
/// vault's, so the outcome depends on this vault alone and a replay on any
/// device, or on the server, ends the same way.
fn rename_vault(tx: &Transaction<'_>, env: &CommandEnvelope, name: &str) -> Result<()> {
    require_vault(tx, env.vault_id)?;
    let name = normalize_name(name, "vault")?;
    tx.execute(
        "UPDATE vaults SET name = ?1 WHERE id = ?2",
        params![name, env.vault_id],
    )?;
    Ok(())
}

/// Only the owner may delete. Deleting the vault row cascades to every
/// projection table (`schema.sql`); the log is left alone on purpose, so the
/// command reaches the server and the other members like any other, and so
/// that a replay ends where this database is now.
fn delete_vault(tx: &Transaction<'_>, env: &CommandEnvelope) -> Result<()> {
    let owner = vault_owner(tx, env.vault_id)?;
    if env.author != owner {
        return Err(DomainError::Forbidden(format!(
            "only the owner '{owner}' can delete the vault"
        )));
    }
    tx.execute("DELETE FROM vaults WHERE id = ?1", params![env.vault_id])?;
    Ok(())
}

fn create_wallet(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    name: &str,
    opening_balance: i64,
    occurred_at: OffsetDateTime,
    now: i64,
) -> Result<Uuid> {
    require_vault(tx, env.vault_id)?;
    let name = normalize_name(name, "wallet")?;
    if name_taken(tx, "wallets", env.vault_id, &name, None)? {
        return Err(DomainError::AlreadyExists(name));
    }
    tx.execute(
        "INSERT INTO wallets (id, vault_id, name, balance, archived, created_at) VALUES (?1, ?2, ?3, 0, 0, ?4)",
        params![env.id, env.vault_id, name, now],
    )?;
    if opening_balance != 0 {
        let kind = if opening_balance > 0 {
            TransactionKind::Income
        } else {
            TransactionKind::Expense
        };
        post(
            tx,
            env,
            Posting {
                id: derived_id(env.id, "opening"),
                kind,
                legs: Leg::entry(env.id, unallocated_id(tx, env.vault_id)?, opening_balance),
                category_id: system_category_id(tx, env.vault_id, OPENING_KEY)?,
                note: Some(format!("opening balance for wallet '{name}'")),
                occurred_at,
                person: &env.author,
            },
        )?;
    }
    Ok(env.id)
}

/// Borrowed view of `Command::CreateFlow`.
#[derive(Clone, Copy)]
struct FlowSpec<'a> {
    name: &'a str,
    mode: FlowMode,
    allow_negative: bool,
    opening_allocation: i64,
    occurred_at: OffsetDateTime,
}

fn create_flow(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    spec: &FlowSpec<'_>,
    now: i64,
) -> Result<Uuid> {
    let FlowSpec {
        name,
        mode,
        allow_negative,
        opening_allocation,
        occurred_at,
    } = *spec;
    require_vault(tx, env.vault_id)?;
    let name = normalize_name(name, "flow")?;
    if name.eq_ignore_ascii_case(UNALLOCATED_NAME) {
        return Err(DomainError::InvalidFlow(
            "flow name is reserved".to_string(),
        ));
    }
    if name_taken(tx, "flows", env.vault_id, &name, None)? {
        return Err(DomainError::AlreadyExists(name));
    }
    mode.validate()?;
    refuse_amount_if(opening_allocation < 0, "opening allocation must be >= 0")?;
    let (cap, income_total) = match mode {
        FlowMode::Unlimited => (None, None),
        FlowMode::NetCapped { cap } => (Some(cap), None),
        FlowMode::IncomeCapped { cap } => (Some(cap), Some(0)),
    };
    tx.execute(
        "INSERT INTO flows (id, vault_id, name, system_kind, balance, cap, income_total, allow_negative, archived, created_at)
         VALUES (?1, ?2, ?3, NULL, 0, ?4, ?5, ?6, 0, ?7)",
        params![env.id, env.vault_id, name, cap, income_total, allow_negative, now],
    )?;
    if opening_allocation > 0 {
        post_transfer_flow(
            tx,
            env,
            FlowTransfer {
                id: derived_id(env.id, "opening"),
                amount: opening_allocation,
                from: unallocated_id(tx, env.vault_id)?,
                to: env.id,
                category_id: system_category_id(tx, env.vault_id, OPENING_KEY)?,
                note: Some(format!("opening allocation for flow '{name}'")),
                occurred_at,
            },
        )?;
    }
    Ok(env.id)
}

fn create_category(tx: &Transaction<'_>, env: &CommandEnvelope, name: &str) -> Result<Uuid> {
    require_vault(tx, env.vault_id)?;
    let (display, key) = validate_category_name(name)?;
    if category_key_taken(tx, env.vault_id, &key, None)? {
        return Err(DomainError::AlreadyExists(display));
    }
    insert_category(tx, env.vault_id, env.id, &display, &key, false)?;
    Ok(env.id)
}

fn entry(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    kind: TransactionKind,
    e: &Entry,
) -> Result<Uuid> {
    require_vault(tx, env.vault_id)?;
    check_amount(e.amount)?;
    let wallet_id = resolve_wallet(tx, env.vault_id, e.wallet_id)?;
    let flow_id = match e.flow_id {
        None => unallocated_id(tx, env.vault_id)?,
        Some(id) => {
            require_active_flow(tx, env.vault_id, id)?;
            id
        }
    };
    let category_id = resolve_category(tx, env, e.category.as_deref())?;
    let signed = match kind {
        TransactionKind::Expense => -e.amount,
        _ => e.amount,
    };
    post(
        tx,
        env,
        Posting {
            id: env.id,
            kind,
            legs: Leg::entry(wallet_id, flow_id, signed),
            category_id,
            note: normalize_note(e.note.as_deref()),
            occurred_at: e.occurred_at,
            person: person_or_author(e.person.as_deref(), env),
        },
    )?;
    Ok(env.id)
}

/// The checks both transfers start with; their order decides which error a
/// bad transfer gets.
fn check_transfer(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    amount: i64,
    from: Uuid,
    to: Uuid,
) -> Result<()> {
    require_vault(tx, vault_id)?;
    check_amount(amount)?;
    refuse_if(from == to, "from and to must differ")
}

fn transfer_wallet(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    amount: i64,
    from: Uuid,
    to: Uuid,
    note: Option<&str>,
    occurred_at: OffsetDateTime,
) -> Result<Uuid> {
    check_transfer(tx, env.vault_id, amount, from, to)?;
    resolve_wallet(tx, env.vault_id, Some(from))?;
    resolve_wallet(tx, env.vault_id, Some(to))?;
    let category = system_category_id(tx, env.vault_id, UNCATEGORIZED_KEY)?;
    post(
        tx,
        env,
        Posting {
            id: env.id,
            kind: TransactionKind::TransferWallet,
            legs: Leg::transfer(TargetKind::Wallet, from, to, amount),
            category_id: category,
            note: normalize_note(note),
            occurred_at,
            person: &env.author,
        },
    )?;
    Ok(env.id)
}

/// A transfer between flows, as [`post_transfer_flow`] writes it.
struct FlowTransfer {
    /// The transaction's id.
    id: Uuid,
    amount: i64,
    from: Uuid,
    to: Uuid,
    category_id: Uuid,
    /// Already normalized.
    note: Option<String>,
    occurred_at: OffsetDateTime,
}

fn post_transfer_flow(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    transfer: FlowTransfer,
) -> Result<Uuid> {
    let FlowTransfer {
        id,
        amount,
        from,
        to,
        category_id,
        note,
        occurred_at,
    } = transfer;
    check_transfer(tx, env.vault_id, amount, from, to)?;
    // Both flows must exist before either is refused as archived.
    load_flow(tx, env.vault_id, to)?;
    require_active_flow(tx, env.vault_id, from)?;
    require_active_flow(tx, env.vault_id, to)?;
    post(
        tx,
        env,
        Posting {
            id,
            kind: TransactionKind::TransferFlow,
            legs: Leg::transfer(TargetKind::Flow, from, to, amount),
            category_id,
            note,
            occurred_at,
            person: &env.author,
        },
    )?;
    Ok(id)
}

/// A transaction to write, as [`post`] takes it.
struct Posting<'a> {
    id: Uuid,
    kind: TransactionKind,
    legs: [Leg; 2],
    category_id: Uuid,
    /// Already normalized.
    note: Option<String>,
    occurred_at: OffsetDateTime,
    /// Whoever the row is for, which only an entry or an execution may set
    /// apart from the command's author.
    person: &'a str,
}

/// Writes a transaction with its legs and moves every balance they touch.
/// The checks whose order decides which error a bad command gets are the
/// caller's; what is left here is a flow refusing its leg.
///
/// `created_by` is always the author of the command.
fn post(tx: &Transaction<'_>, env: &CommandEnvelope, posting: Posting<'_>) -> Result<()> {
    let Posting {
        id,
        kind,
        legs,
        category_id,
        note,
        occurred_at,
        person,
    } = posting;
    for leg in &legs {
        move_leg(tx, env.vault_id, leg.kind, leg.id, 0, leg.amount)?;
    }
    tx.execute(
        "INSERT INTO transactions
            (id, vault_id, kind, occurred_at, occurred_offset, amount, category_id, note, created_by, command_id, person)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
        params![
            id,
            env.vault_id,
            kind,
            occurred_at.unix_seconds(),
            occurred_at.offset_seconds(),
            legs[1].amount.abs(),
            category_id,
            note,
            env.author,
            env.id,
            person,
        ],
    )?;
    insert_legs(tx, id, &legs)
}

fn void_transaction(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    transaction_id: Uuid,
    now: i64,
) -> Result<()> {
    if is_voided(tx, env.vault_id, transaction_id)? {
        return Err(DomainError::invalid_command("transaction already voided"));
    }
    void_live_transaction(tx, env, transaction_id, now)
}

fn is_voided(tx: &Transaction<'_>, vault_id: Uuid, transaction_id: Uuid) -> Result<bool> {
    tx.query_row(
        "SELECT voided_at IS NOT NULL FROM transactions WHERE id = ?1 AND vault_id = ?2",
        params![transaction_id, vault_id],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| DomainError::not_found("transaction"))
}

/// The inverse of [`void_live_transaction`]: the stored legs move the
/// balances again and the mark goes, so whatever names the row (a recurring
/// run, an allocation run, a statement's claims) finds it live. Unlike a void
/// it passes the cap and the floor a new leg does, and an archived wallet or
/// flow, which holds nothing, must hold nothing after it: it takes back only
/// a void made since it was archived. An archived category is no obstacle,
/// since live rows stay in one too.
fn restore_transaction(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    transaction_id: Uuid,
) -> Result<()> {
    if !is_voided(tx, env.vault_id, transaction_id)? {
        return Err(DomainError::invalid_command("transaction is not voided"));
    }
    if allocation::was_reopened(tx, transaction_id)? {
        return Err(DomainError::invalid_command(
            "the allocation period of the transaction was reopened",
        ));
    }
    for leg in update::load_legs(tx, transaction_id)? {
        let (what, balance, archived) = match leg.kind {
            TargetKind::Wallet => {
                let (balance, archived) = entities::load_wallet(tx, env.vault_id, leg.id)?;
                ("wallet", balance, archived)
            }
            TargetKind::Flow => {
                let flow = load_flow(tx, env.vault_id, leg.id)?;
                ("flow", flow.balance, flow.archived)
            }
        };
        if archived && balance + leg.amount != 0 {
            return Err(DomainError::invalid_command(format!("{what} is archived")));
        }
        move_leg(tx, env.vault_id, leg.kind, leg.id, 0, leg.amount)?;
    }
    tx.execute(
        "UPDATE transactions SET voided_at = NULL, voided_by = NULL WHERE id = ?1",
        params![transaction_id],
    )?;
    Ok(())
}

/// Takes a live transaction of the vault out of the balances and marks it
/// voided by the command's author. Its current legs are reversed with no rule
/// checks, so a row edited since it was written comes out exactly too. The
/// caller has checked that the row exists and is not voided yet.
fn void_live_transaction(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    transaction_id: Uuid,
    now: i64,
) -> Result<()> {
    for leg in update::load_legs(tx, transaction_id)? {
        match leg.kind {
            TargetKind::Wallet => adjust_wallet(tx, leg.id, -leg.amount)?,
            TargetKind::Flow => {
                let mut flow = load_flow(tx, env.vault_id, leg.id)?;
                flow.apply_leg_change_unchecked(leg.amount, 0);
                save_flow(tx, &flow)?;
            }
        }
    }
    tx.execute(
        "UPDATE transactions SET voided_at = ?1, voided_by = ?2 WHERE id = ?3",
        params![now, env.author, transaction_id],
    )?;
    Ok(())
}

/// Ids of entities created inside a command are derived from the command id,
/// so replaying the log yields the same ids.
fn derived_id(command_id: Uuid, role: &str) -> Uuid {
    Uuid::new_v5(&command_id, role.as_bytes())
}

fn normalize_name(value: &str, label: &str) -> Result<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Err(DomainError::InvalidName(format!(
            "{label} name must not be empty"
        )));
    }
    Ok(trimmed.to_string())
}

fn normalize_note(value: Option<&str>) -> Option<String> {
    value
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToString::to_string)
}

/// The note a patch leaves: its own, a blank one clearing it, else `current`.
fn patched_note(patch: Option<&str>, current: Option<String>) -> Option<String> {
    match patch {
        Some(_) => normalize_note(patch),
        None => current,
    }
}

/// Refuses archiving what is archived already and restoring what is active.
fn check_archiving(what: &str, current: bool, archived: bool) -> Result<()> {
    if current == archived {
        let state = if archived { "archived" } else { "active" };
        return Err(DomainError::invalid_command(format!(
            "{what} is already {state}"
        )));
    }
    Ok(())
}

/// Archives or restores row `id` of a `table` that keeps when it was
/// archived.
fn set_archived_at(
    cx: Cx<'_>,
    table: &str,
    what: &str,
    id: Uuid,
    current: bool,
    archived: bool,
) -> Result<()> {
    check_archiving(what, current, archived)?;
    cx.tx.execute(
        &format!("UPDATE {table} SET archived_at = ?1 WHERE id = ?2"),
        params![archived.then_some(cx.now), id],
    )?;
    Ok(())
}

/// The person a command names, trimmed, or its author when it names nobody.
/// Worked out here, when the command is applied, so that a log written before
/// commands could name a person replays with every row on its author.
fn person_or_author<'a>(named: Option<&'a str>, env: &'a CommandEnvelope) -> &'a str {
    explicit_person(named).unwrap_or(&env.author)
}

fn require_vault(tx: &Transaction<'_>, vault_id: Uuid) -> Result<()> {
    if exists(tx, "SELECT 1 FROM vaults WHERE id = ?1", params![vault_id])? {
        Ok(())
    } else {
        Err(DomainError::not_found("vault"))
    }
}

/// The `owner_user_id` of a vault: the author of its `CreateVault`.
fn vault_owner(tx: &Transaction<'_>, vault_id: Uuid) -> Result<String> {
    query_one(
        tx,
        "vault",
        "SELECT owner_user_id FROM vaults WHERE id = ?1",
        params![vault_id],
        |r| r.get(0),
    )
}

fn name_taken(
    tx: &Transaction<'_>,
    table: &str,
    vault_id: Uuid,
    name: &str,
    except: Option<Uuid>,
) -> Result<bool> {
    let sql = format!(
        "SELECT EXISTS(SELECT 1 FROM {table}
         WHERE vault_id = ?1 AND lower(name) = lower(?2) AND id IS NOT ?3)"
    );
    Ok(tx.query_row(&sql, params![vault_id, name, except], |r| r.get(0))?)
}

fn category_key_taken(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    key: &str,
    except: Option<Uuid>,
) -> Result<bool> {
    Ok(tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM categories
                       WHERE vault_id = ?1 AND name_norm = ?2 AND id IS NOT ?3)
             OR EXISTS(SELECT 1 FROM category_aliases
                       WHERE vault_id = ?1 AND alias_norm = ?2 AND category_id IS NOT ?3)",
        params![vault_id, key, except],
        |r| r.get(0),
    )?)
}

fn insert_category(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    id: Uuid,
    name: &str,
    key: &str,
    is_system: bool,
) -> Result<()> {
    tx.execute(
        "INSERT INTO categories (id, vault_id, name, name_norm, is_system, archived) VALUES (?1, ?2, ?3, ?4, ?5, 0)",
        params![id, vault_id, name, key, is_system],
    )?;
    Ok(())
}

fn system_category_id(tx: &Transaction<'_>, vault_id: Uuid, key: &str) -> Result<Uuid> {
    query_one(
        tx,
        &format!("system category '{key}'"),
        "SELECT id FROM categories WHERE vault_id = ?1 AND name_norm = ?2 AND is_system = 1",
        params![vault_id, key],
        |r| r.get(0),
    )
}

fn unallocated_id(conn: &Connection, vault_id: Uuid) -> Result<Uuid> {
    conn.query_row(
        "SELECT id FROM flows WHERE vault_id = ?1 AND system_kind = 'unallocated'",
        params![vault_id],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| DomainError::InvalidFlow("missing Unallocated flow".to_string()))
}

fn resolve_wallet(tx: &Transaction<'_>, vault_id: Uuid, wallet_id: Option<Uuid>) -> Result<Uuid> {
    match wallet_id {
        Some(id) => {
            let archived: bool = query_one(
                tx,
                "wallet",
                "SELECT archived FROM wallets WHERE id = ?1 AND vault_id = ?2",
                params![id, vault_id],
                |r| r.get(0),
            )?;
            refuse_if(archived, "wallet is archived")?;
            Ok(id)
        }
        None => {
            let ids: Vec<Uuid> = query_all(
                tx,
                "SELECT id FROM wallets WHERE vault_id = ?1 AND archived = 0 LIMIT 2",
                params![vault_id],
                |r| r.get(0),
            )?;
            match ids.as_slice() {
                [only] => Ok(*only),
                [] => Err(DomainError::not_found("wallet")),
                _ => Err(DomainError::invalid_command(
                    "wallet_id is required when more than one wallet exists",
                )),
            }
        }
    }
}

/// Free text -> category id: blank = Uncategorized; exact key; alias; else
/// auto-create with an id derived from the command.
fn resolve_category(
    tx: &Transaction<'_>,
    env: &CommandEnvelope,
    input: Option<&str>,
) -> Result<Uuid> {
    let vault_id = env.vault_id;
    let Some(raw) = input.map(str::trim).filter(|s| !s.is_empty()) else {
        return system_category_id(tx, vault_id, UNCATEGORIZED_KEY);
    };
    let key = normalize_category_key(raw)?;
    if key == UNCATEGORIZED_KEY {
        return system_category_id(tx, vault_id, UNCATEGORIZED_KEY);
    }
    let direct = tx
        .query_row(
            "SELECT id, archived FROM categories WHERE vault_id = ?1 AND name_norm = ?2",
            params![vault_id, key],
            |r| Ok((r.get::<_, Uuid>(0)?, r.get::<_, bool>(1)?)),
        )
        .optional()?;
    let via_alias = match direct {
        Some(found) => Some(found),
        None => tx
            .query_row(
                "SELECT c.id, c.archived FROM category_aliases a
                 JOIN categories c ON c.id = a.category_id
                 WHERE a.vault_id = ?1 AND a.alias_norm = ?2",
                params![vault_id, key],
                |r| Ok((r.get::<_, Uuid>(0)?, r.get::<_, bool>(1)?)),
            )
            .optional()?,
    };
    if let Some((id, archived)) = via_alias {
        if archived {
            return Err(DomainError::InvalidName("category is archived".to_string()));
        }
        return Ok(id);
    }
    let (display, key) = validate_category_name(raw)?;
    let id = derived_id(env.id, "category");
    insert_category(tx, vault_id, id, &display, &key, false)?;
    Ok(id)
}

/// Columns of `flows` that [`flow_row`] reads, in its order.
pub(crate) const FLOW_COLUMNS: &str =
    "id, name, system_kind, balance, cap, income_total, allow_negative, archived";

pub(crate) fn flow_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Flow> {
    Ok(Flow {
        id: r.get(0)?,
        name: r.get(1)?,
        is_unallocated: r.get::<_, Option<String>>(2)?.as_deref() == Some("unallocated"),
        balance: r.get(3)?,
        cap: r.get(4)?,
        income_total: r.get(5)?,
        allow_negative: r.get(6)?,
        archived: r.get(7)?,
    })
}

pub(crate) fn load_flow(tx: &Transaction<'_>, vault_id: Uuid, flow_id: Uuid) -> Result<Flow> {
    let flow = query_one(
        tx,
        "flow",
        &format!("SELECT {FLOW_COLUMNS} FROM flows WHERE id = ?1 AND vault_id = ?2"),
        params![flow_id, vault_id],
        flow_row,
    )?;
    flow.validate_mode_fields()?;
    Ok(flow)
}

fn save_flow(tx: &Transaction<'_>, flow: &Flow) -> Result<()> {
    tx.execute(
        "UPDATE flows SET balance = ?1, income_total = ?2 WHERE id = ?3",
        params![flow.balance, flow.income_total, flow.id],
    )?;
    Ok(())
}

fn adjust_wallet(tx: &Transaction<'_>, wallet_id: Uuid, delta: i64) -> Result<()> {
    let changed = tx.execute(
        "UPDATE wallets SET balance = balance + ?1 WHERE id = ?2",
        params![delta, wallet_id],
    )?;
    if changed == 1 {
        Ok(())
    } else {
        Err(DomainError::not_found("wallet"))
    }
}

/// Moves a wallet or a flow from its leg of `old` to one of `new`; a flow
/// checks its cap and its floor.
fn move_leg(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    kind: TargetKind,
    id: Uuid,
    old: i64,
    new: i64,
) -> Result<()> {
    match kind {
        TargetKind::Wallet => adjust_wallet(tx, id, new - old),
        TargetKind::Flow => {
            let mut flow = load_flow(tx, vault_id, id)?;
            flow.apply_leg_change(old, new)?;
            save_flow(tx, &flow)
        }
    }
}

fn insert_legs(tx: &Transaction<'_>, transaction_id: Uuid, legs: &[Leg]) -> Result<()> {
    for (ordinal, leg) in (0_i64..).zip(legs) {
        tx.execute(
            "INSERT INTO legs (transaction_id, ordinal, target_kind, target_id, amount) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![transaction_id, ordinal, leg.kind, leg.id, leg.amount],
        )?;
    }
    Ok(())
}
