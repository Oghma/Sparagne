//! Aggregations behind the ledger's summary panel and the summary views. Every
//! query takes a half-open `[from, to)` range in UTC, or the boundaries of
//! consecutive ranges so that a whole year costs one query: the app works the
//! boundaries out in the system timezone, so the core never has to know about
//! calendars or offsets. Voided rows are always out, and so are transfers
//! except in [`Core::balance_breakdown`], which follows the money.
//!
//! Refunds net against expenses, and the net is floored at zero once, at
//! the grain the figure is read at: `net_expense` is `max(expense - refund,
//! 0)` of its own row. A household figure floors the household's sum, as
//! [`Core::bucket_totals`] does with no person, never a sum of per-person or
//! per-pair floors, so a refund of an earlier purchase lowers the month's
//! expense whoever gets it. Hence [`BucketPersonTotals::expense`] is not
//! floored at all. The per-pair rows (the envelope x person matrix, the
//! category rows, the envelope x category ribbons, the months x categories
//! grid) floor their `net_expense` for the pair shown on its own, and all but
//! the grid also carry the raw `expense` and `refund`: a reader that adds
//! pairs up sums those and floors the sum. Pair floors summed instead exceed
//! the household figure by what the refunds gave back beyond their own pair's
//! expenses, and agree with it while no pair has more refunds than expenses.
//!
//! A wallet's opening balance is posted as an income (an expense when
//! negative) on Unallocated with the system category `Opening`, but it is
//! neither earned nor spent: every income, expense and savings figure leaves
//! it out (`without_openings`), so they all agree, while
//! [`Core::year_breakdown`] reads it on purpose, for FONDO CASSA, and
//! [`Core::balance_breakdown`] counts it as money that is there.

use std::cmp::Reverse;
use std::collections::BTreeMap;

use crate::when::{OffsetDateTime, unix_seconds};
use jiff::Timestamp;
use rusqlite::{Connection, Row, params, params_from_iter, types::Value};
use uuid::Uuid;

use crate::{
    Core, DomainError, PeriodTotals, Result, TransactionKind,
    category::OPENING_KEY,
    query::{blob, check_range, to_fixed},
    store::{query_all, str_enum},
};

/// Income, expense and refund on one envelope for one person.
///
/// Amounts come from the flow legs, not from `transactions.amount`, so a
/// future expense split across two envelopes lands on both.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FlowPersonTotals {
    pub flow_id: Uuid,
    /// `transactions.person`: who the rows are for, the PERSONA column.
    pub person: String,
    pub income: i64,
    pub expense: i64,
    pub refund: i64,
    /// `max(expense - refund, 0)`.
    pub net_expense: i64,
}

/// What moves between envelopes put into and took out of one envelope for
/// one person: the other half of an envelope's year beside
/// [`FlowPersonTotals`], whose rows are income, expense and refund only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FlowTransferTotals {
    pub flow_id: Uuid,
    /// `transactions.person`: who made the move.
    pub person: String,
    /// Moved in from another envelope, the allocation plan's shares included.
    pub moved_in: i64,
    /// Moved out to another envelope.
    pub moved_out: i64,
}

/// One row of the category breakdown.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CategoryTotals {
    pub category_id: Uuid,
    pub name: String,
    /// `true` for `Uncategorized`, which the app localizes; `Opening` never
    /// reaches this row, its balances being neither earned nor spent.
    pub is_system: bool,
    pub income: i64,
    pub expense: i64,
    pub refund: i64,
    /// `max(expense - refund, 0)`.
    pub net_expense: i64,
    /// Transactions behind the row, voided excluded.
    pub count: u32,
}

/// What one envelope spent on one category: the ribbons from the flows to
/// the categories of the RIEPILOGO's cash-flow Sankey.
///
/// Amounts come from the flow legs, like [`FlowPersonTotals`], so a future
/// expense split across two envelopes lands on both.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FlowCategoryTotals {
    pub flow_id: Uuid,
    pub category_id: Uuid,
    pub name: String,
    /// `true` for `Uncategorized`, which the app localizes; `Opening` never
    /// reaches this row, its balances being neither earned nor spent.
    pub is_system: bool,
    pub expense: i64,
    pub refund: i64,
    /// `max(expense - refund, 0)` for the pair.
    pub net_expense: i64,
}

/// One line of "top uscite del mese".
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TopExpense {
    pub transaction_id: Uuid,
    pub occurred_at: OffsetDateTime,
    pub note: Option<String>,
    pub category: String,
    pub category_is_system: bool,
    /// `transactions.person`.
    pub person: String,
    pub amount: i64,
}

/// One person's movement inside one bucket of the year summary, split the way
/// the RIEPILOGO reads it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BucketPersonTotals {
    /// Index of the gap between consecutive `bounds`: 0 is `[b0, b1)`.
    pub bucket: u32,
    /// `transactions.person`.
    pub person: String,
    /// Income other than opening balances.
    pub income: i64,
    /// Opening balances of wallets (system category `Opening`), signed: an
    /// income counts positive, an expense negative.
    pub opening: i64,
    /// Expense less refund on every envelope, Cash among them: each one is
    /// money kept for something, and what it pays out is spent all the same.
    /// Not floored, so it is negative when the person's refunds exceed their
    /// expenses: the reader sums the persons it shows and floors the sum at
    /// zero once (module doc).
    pub expense: i64,
}

/// One category's net expense inside one bucket: the months x categories
/// grid of the RIEPILOGO.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BucketCategoryTotals {
    /// Index of the gap between consecutive `bounds`: 0 is `[b0, b1)`.
    pub bucket: u32,
    pub category_id: Uuid,
    pub name: String,
    /// `true` for `Uncategorized`, which the app localizes; `Opening` never
    /// reaches this row, its balances being neither earned nor spent.
    pub is_system: bool,
    /// `max(expense - refund, 0)` inside the bucket, for the category on its
    /// own: the cells of a month sum to more than its household expense by
    /// what the refunds gave back beyond their category's expenses.
    pub net_expense: i64,
    /// Expense and refund rows behind the figure, voided excluded.
    pub count: u32,
}

/// Which side of the legs a balance breakdown reads.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum TargetKind {
    Wallet,
    Flow,
}

// `legs.target_kind`.
str_enum!(TargetKind {
    Wallet => "wallet",
    Flow => "flow",
});

/// What one wallet or envelope gained or lost inside one bucket: the signed
/// sum of its legs, transfers included, voided rows excluded. Bucket 0 of the
/// RIEPILOGO's bounds is everything before January, so it is the balance the
/// year starts with.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BucketTargetTotals {
    /// Index of the gap between consecutive `bounds`: 0 is `[b0, b1)`.
    pub bucket: u32,
    /// The wallet or the envelope, by `target`.
    pub target_id: Uuid,
    pub delta: i64,
}

/// The income, expense and refund of a group, a column each summing `amount`.
fn sums(amount: &str) -> String {
    ["income", "expense", "refund"]
        .map(|kind| format!("SUM(CASE t.kind WHEN '{kind}' THEN {amount} ELSE 0 END)"))
        .join(", ")
}

/// `max(expense - refund, 0)`: see the module doc for the grain it is for.
fn net(expense: i64, refund: i64) -> i64 {
    (expense - refund).max(0)
}

/// `bounds` in Unix seconds, rejected when they cannot describe consecutive
/// half-open buckets.
fn edges(bounds: &[Timestamp], query: &str) -> Result<Vec<i64>> {
    if bounds.len() < 2 {
        return Err(DomainError::invalid_command(format!(
            "{query} needs at least two boundaries"
        )));
    }
    if bounds.windows(2).any(|w| w[0] >= w[1]) {
        return Err(DomainError::invalid_command(format!(
            "{query} boundaries must be strictly increasing"
        )));
    }
    Ok(bounds.iter().map(|b| unix_seconds(*b)).collect())
}

/// The bucket `at` falls in: bucket `i` is `[edges[i], edges[i + 1])`, so a
/// row exactly on an edge belongs to the later bucket. `None` outside
/// `[edges[0], edges[last])`.
fn bucket_of(edges: &[i64], at: i64) -> Option<usize> {
    // partition_point gives the first edge strictly greater than `at`; minus
    // one is the bucket that contains it.
    let bucket = edges.partition_point(|&edge| edge <= at).checked_sub(1)?;
    (bucket + 1 < edges.len()).then_some(bucket)
}

/// Hands each row of `sql`, whose range is the outer one of `edges`, to `each`
/// with the bucket its first column, `occurred_at`, falls in. Bucketed in Rust
/// rather than in SQL: a year of a personal ledger is a few thousand rows, and
/// the SQL stays free of a generated CASE ladder.
fn bucketed(
    conn: &Connection,
    edges: &[i64],
    sql: &str,
    args: &[Value],
    mut each: impl FnMut(usize, &Row<'_>) -> Result<()>,
) -> Result<()> {
    let mut stmt = conn.prepare(sql)?;
    let mut rows = stmt.query(params_from_iter(args))?;
    while let Some(row) = rows.next()? {
        if let Some(bucket) = bucket_of(edges, row.get(0)?) {
            each(bucket, row)?;
        }
    }
    Ok(())
}

/// [`BucketPersonTotals::bucket`] and its likes.
fn bucket_index(bucket: usize) -> u32 {
    u32::try_from(bucket).unwrap_or(u32::MAX)
}

/// Narrows a [`scope`] to rows other than wallets' opening balances, for the
/// queries that join `categories c`.
fn without_openings((mut sql, mut args): (String, Vec<Value>)) -> (String, Vec<Value>) {
    sql.push_str(" AND NOT (c.is_system AND c.name_norm = ?)");
    args.push(Value::Text(OPENING_KEY.to_string()));
    (sql, args)
}

/// [`scope`] of a checked `[from, to)`, the opening balances left out.
fn range_scope(
    vault_id: Uuid,
    from: Timestamp,
    to: Timestamp,
    person: Option<&str>,
) -> Result<(String, Vec<Value>)> {
    check_range(from, to)?;
    let range = [unix_seconds(from), unix_seconds(to)];
    Ok(without_openings(scope(vault_id, &range, person)))
}

/// `WHERE` shared by every aggregation: one vault, live rows, entries only,
/// from the first of `edges` to the last, optionally one person: who the rows are for
/// (`transactions.person`), not who recorded them.
fn scope(vault_id: Uuid, edges: &[i64], person: Option<&str>) -> (String, Vec<Value>) {
    let mut sql = String::from(
        " WHERE t.vault_id = ? AND t.voided_at IS NULL
            AND t.kind IN ('income', 'expense', 'refund')
            AND t.occurred_at >= ? AND t.occurred_at < ?",
    );
    let mut args = vec![
        blob(vault_id),
        Value::Integer(edges[0]),
        Value::Integer(edges[edges.len() - 1]),
    ];
    if let Some(person) = person {
        sql.push_str(" AND t.person = ?");
        args.push(Value::Text(person.to_string()));
    }
    (sql, args)
}

impl Core {
    /// Distinct persons of live transactions, ordered case-insensitively.
    /// Feeds the `TUTTI / ELISA / MATTEO` segmented control.
    pub fn people(&self, vault_id: Uuid) -> Result<Vec<String>> {
        query_all(
            &self.conn,
            "SELECT DISTINCT person FROM transactions
             WHERE vault_id = ?1 AND voided_at IS NULL
             ORDER BY lower(person)",
            [blob(vault_id)],
            |r| r.get(0),
        )
    }

    /// Envelope x person matrix over the range, opening balances left out
    /// (module doc). Only pairs with movement are returned; the app fills the
    /// gaps with zeros.
    pub fn flow_person_totals(
        &self,
        vault_id: Uuid,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<FlowPersonTotals>> {
        let (where_sql, args) = range_scope(vault_id, from, to, None)?;
        let sql = format!(
            "SELECT l.target_id, t.person, {}
             FROM transactions t
             JOIN legs l ON l.transaction_id = t.id AND l.target_kind = 'flow'
             JOIN categories c ON c.id = t.category_id
             {where_sql}
             GROUP BY l.target_id, t.person
             ORDER BY lower(t.person)",
            sums("ABS(l.amount)")
        );
        query_all(&self.conn, &sql, params_from_iter(args), |r| {
            let (expense, refund) = (r.get(3)?, r.get(4)?);
            Ok(FlowPersonTotals {
                flow_id: r.get(0)?,
                person: r.get(1)?,
                income: r.get(2)?,
                expense,
                refund,
                net_expense: net(expense, refund),
            })
        })
    }

    /// Envelope x person moves between envelopes over the range, voided ones
    /// left out: each move is in on one envelope and out on the other. Only
    /// pairs with a move are returned, ordered by person case-insensitively,
    /// then by envelope id.
    pub fn flow_transfer_totals(
        &self,
        vault_id: Uuid,
        from: Timestamp,
        to: Timestamp,
    ) -> Result<Vec<FlowTransferTotals>> {
        check_range(from, to)?;
        query_all(
            &self.conn,
            "SELECT l.target_id, t.person,
                    SUM(CASE WHEN l.amount > 0 THEN l.amount ELSE 0 END),
                    SUM(CASE WHEN l.amount < 0 THEN -l.amount ELSE 0 END)
             FROM transactions t
             JOIN legs l ON l.transaction_id = t.id AND l.target_kind = 'flow'
             WHERE t.vault_id = ?1 AND t.voided_at IS NULL AND t.kind = 'transfer_flow'
               AND t.occurred_at >= ?2 AND t.occurred_at < ?3
             GROUP BY l.target_id, t.person
             ORDER BY lower(t.person), l.target_id",
            params![blob(vault_id), unix_seconds(from), unix_seconds(to)],
            |r| {
                Ok(FlowTransferTotals {
                    flow_id: r.get(0)?,
                    person: r.get(1)?,
                    moved_in: r.get(2)?,
                    moved_out: r.get(3)?,
                })
            },
        )
    }

    /// Category breakdown over the range, heaviest net expense first, opening
    /// balances left out (module doc), so `Opening` never has a row.
    pub fn category_totals(
        &self,
        vault_id: Uuid,
        from: Timestamp,
        to: Timestamp,
        person: Option<String>,
    ) -> Result<Vec<CategoryTotals>> {
        let (where_sql, args) = range_scope(vault_id, from, to, person.as_deref())?;
        let sql = format!(
            "SELECT t.category_id, c.name, c.is_system, COUNT(*), {}
             FROM transactions t JOIN categories c ON c.id = t.category_id
             {where_sql}
             GROUP BY t.category_id",
            sums("t.amount")
        );
        let mut out = query_all(&self.conn, &sql, params_from_iter(args), |r| {
            let (expense, refund) = (r.get(5)?, r.get(6)?);
            Ok(CategoryTotals {
                category_id: r.get(0)?,
                name: r.get(1)?,
                is_system: r.get(2)?,
                income: r.get(4)?,
                expense,
                refund,
                net_expense: net(expense, refund),
                count: r.get(3)?,
            })
        })?;
        out.sort_by_cached_key(|c| {
            (
                Reverse(c.net_expense),
                Reverse(c.income),
                c.name.to_lowercase(),
            )
        });
        Ok(out)
    }

    /// Expense and refund per (envelope, category) over `[from, to)`, opening
    /// balances left out, optionally for one person (`transactions.person`):
    /// what each flow spent on what, for the cash-flow Sankey. Heaviest net
    /// expense first.
    pub fn flow_category_totals(
        &self,
        vault_id: Uuid,
        from: Timestamp,
        to: Timestamp,
        person: Option<String>,
    ) -> Result<Vec<FlowCategoryTotals>> {
        let (where_sql, args) = range_scope(vault_id, from, to, person.as_deref())?;
        let sql = format!(
            "SELECT l.target_id, t.category_id, c.name, c.is_system, {}
             FROM transactions t
             JOIN legs l ON l.transaction_id = t.id AND l.target_kind = 'flow'
             JOIN categories c ON c.id = t.category_id
             {where_sql} AND t.kind IN ('expense', 'refund')
             GROUP BY l.target_id, t.category_id",
            sums("ABS(l.amount)")
        );
        let mut out = query_all(&self.conn, &sql, params_from_iter(args), |r| {
            let (expense, refund) = (r.get(5)?, r.get(6)?);
            Ok(FlowCategoryTotals {
                flow_id: r.get(0)?,
                category_id: r.get(1)?,
                name: r.get(2)?,
                is_system: r.get(3)?,
                expense,
                refund,
                net_expense: net(expense, refund),
            })
        })?;
        out.retain(|f| f.expense != 0 || f.refund != 0);
        out.sort_by_cached_key(|f| (Reverse(f.net_expense), f.name.to_lowercase(), f.flow_id));
        Ok(out)
    }

    /// Totals of the `bounds.len() - 1` consecutive ranges the boundaries
    /// describe: `[b0, b1)`, `[b1, b2)`, ... The app passes 13 month starts to
    /// get the twelve bars of a year, so leap years and DST stay in Swift.
    /// Opening balances are left out (module doc).
    pub fn bucket_totals(
        &self,
        vault_id: Uuid,
        bounds: Vec<Timestamp>,
        person: Option<String>,
    ) -> Result<Vec<PeriodTotals>> {
        let edges = edges(&bounds, "bucket_totals")?;
        let (where_sql, args) = without_openings(scope(vault_id, &edges, person.as_deref()));
        let sql = format!(
            "SELECT t.occurred_at, t.kind, t.amount
             FROM transactions t JOIN categories c ON c.id = t.category_id
             {where_sql}"
        );
        let mut out = vec![PeriodTotals::default(); edges.len() - 1];
        bucketed(&self.conn, &edges, &sql, &args, |bucket, row| {
            let (kind, amount): (_, i64) = (row.get(1)?, row.get(2)?);
            let sums = &mut out[bucket];
            match kind {
                TransactionKind::Income => sums.income += amount,
                TransactionKind::Expense => sums.expense += amount,
                TransactionKind::Refund => sums.refund += amount,
                TransactionKind::TransferWallet | TransactionKind::TransferFlow => {}
            }
            sums.net_expense = net(sums.expense, sums.refund);
            Ok(())
        })?;
        Ok(out)
    }

    /// Bucket x person breakdown behind the RIEPILOGO.
    ///
    /// The app passes the epoch followed by thirteen month starts, so bucket 0
    /// is everything that happened before the year. Amounts come from the flow
    /// legs, like [`Core::flow_person_totals`], so a future split lands on both
    /// envelopes. Only pairs with movement come back; the app fills the gaps
    /// with zeros.
    ///
    /// `expense` is each person's expense less refund, not floored, so the
    /// persons of a bucket sum to the household's figure: floored at zero,
    /// that sum is [`Core::bucket_totals`]' `net_expense` with no person.
    pub fn year_breakdown(
        &self,
        vault_id: Uuid,
        bounds: Vec<Timestamp>,
    ) -> Result<Vec<BucketPersonTotals>> {
        let edges = edges(&bounds, "year_breakdown")?;
        let (where_sql, args) = scope(vault_id, &edges, None);
        let sql = format!(
            "SELECT t.occurred_at, t.person, t.kind, c.is_system AND c.name_norm = '{OPENING_KEY}',
                    ABS(l.amount)
             FROM transactions t
             JOIN legs l ON l.transaction_id = t.id AND l.target_kind = 'flow'
             JOIN categories c ON c.id = t.category_id
             {where_sql}"
        );
        let mut out: Vec<BucketPersonTotals> = Vec::new();
        bucketed(&self.conn, &edges, &sql, &args, |bucket, row| {
            let bucket = bucket_index(bucket);
            let person: String = row.get(1)?;
            let amount: i64 = row.get(4)?;
            let known = out
                .iter()
                .position(|s| s.bucket == bucket && s.person == person);
            let index = known.unwrap_or(out.len());
            if known.is_none() {
                out.push(BucketPersonTotals {
                    bucket,
                    person,
                    income: 0,
                    opening: 0,
                    expense: 0,
                });
            }
            let slot = &mut out[index];
            // An opening balance only ever feeds FONDO CASSA.
            match (row.get(2)?, row.get(3)?) {
                (TransactionKind::Income, true) => slot.opening += amount,
                (TransactionKind::Expense, true) => slot.opening -= amount,
                (TransactionKind::Income, false) => slot.income += amount,
                (TransactionKind::Expense, false) => slot.expense += amount,
                (TransactionKind::Refund, false) => slot.expense -= amount,
                _ => {}
            }
            Ok(())
        })?;
        out.sort_by_cached_key(|s| (s.bucket, s.person.to_lowercase()));
        Ok(out)
    }

    /// Bucket x category net expense over the ranges `bounds` describe, for
    /// one person (`transactions.person`) or everybody: the RIEPILOGO's
    /// months x categories grid.
    ///
    /// Expense and refund rows only, live, transfers and opening balances out
    /// (module doc); each (bucket, category) pair nets on its own,
    /// `max(expense - refund, 0)`, and `count` is the expense and refund rows
    /// behind it. Only pairs with at least one row come back, a refund alone
    /// among them at zero. Ordered by bucket, then heaviest first, then by
    /// name case-insensitively, as [`Core::category_totals`] sorts.
    pub fn category_bucket_totals(
        &self,
        vault_id: Uuid,
        bounds: Vec<Timestamp>,
        person: Option<String>,
    ) -> Result<Vec<BucketCategoryTotals>> {
        let edges = edges(&bounds, "category_bucket_totals")?;
        let (where_sql, args) = without_openings(scope(vault_id, &edges, person.as_deref()));
        let sql = format!(
            "SELECT t.occurred_at, t.category_id, c.name, c.is_system,
                    CASE t.kind WHEN 'expense' THEN t.amount ELSE -t.amount END
             FROM transactions t JOIN categories c ON c.id = t.category_id
             {where_sql} AND t.kind IN ('expense', 'refund')"
        );
        let mut slots: BTreeMap<(usize, Uuid), BucketCategoryTotals> = BTreeMap::new();
        bucketed(&self.conn, &edges, &sql, &args, |bucket, row| {
            let category_id: Uuid = row.get(1)?;
            let (name, is_system) = (row.get(2)?, row.get(3)?);
            let slot = slots
                .entry((bucket, category_id))
                .or_insert_with(|| BucketCategoryTotals {
                    bucket: bucket_index(bucket),
                    category_id,
                    name,
                    is_system,
                    net_expense: 0,
                    count: 0,
                });
            slot.net_expense += row.get::<_, i64>(4)?;
            slot.count += 1;
            Ok(())
        })?;

        let mut out: Vec<BucketCategoryTotals> = slots.into_values().collect();
        for slot in &mut out {
            slot.net_expense = slot.net_expense.max(0);
        }
        out.sort_by_cached_key(|s| {
            let name = s.name.to_lowercase();
            (s.bucket, Reverse(s.net_expense), name, s.category_id)
        });
        Ok(out)
    }

    /// Bucket x wallet (or x envelope) signed movement over the ranges
    /// `bounds` describe: the sum of the `target` legs of every live row of
    /// the vault, of any kind, transfers included, voided rows out.
    ///
    /// A pair comes back when the target has at least one leg in the bucket,
    /// even if its legs net to zero there; an archived wallet or envelope with
    /// legs in the range is among them. Ordered by bucket, then by `target_id`
    /// byte by byte (`Uuid`'s order, and the order SQLite sorts the id's BLOB
    /// in).
    ///
    /// Summing one target's deltas over buckets `0..=m` gives its balance at
    /// the end of bucket `m`, at `bounds[m + 1]`, as long as `bounds[0]` is
    /// before the vault's first row (the app passes the epoch). On the
    /// envelope side, the deltas of every envelope in a bucket sum to
    /// `income + opening - expense` of [`Core::year_breakdown`] for that
    /// bucket, summed over its persons: transfers between envelopes net to
    /// zero. `year_breakdown` does not floor, so this holds whatever the
    /// refunds.
    pub fn balance_breakdown(
        &self,
        vault_id: Uuid,
        bounds: Vec<Timestamp>,
        target: TargetKind,
    ) -> Result<Vec<BucketTargetTotals>> {
        let edges = edges(&bounds, "balance_breakdown")?;
        // Not `scope`: it keeps entries only, and here a transfer moves money
        // like any other row.
        let sql = "SELECT t.occurred_at, l.target_id, l.amount
                   FROM transactions t
                   JOIN legs l ON l.transaction_id = t.id AND l.target_kind = ?1
                   WHERE t.vault_id = ?2 AND t.voided_at IS NULL
                     AND t.occurred_at >= ?3 AND t.occurred_at < ?4";
        let args = [
            Value::Text(target.as_str().to_string()),
            blob(vault_id),
            Value::Integer(edges[0]),
            Value::Integer(edges[edges.len() - 1]),
        ];
        // The map's key order is the output order.
        let mut deltas: BTreeMap<(usize, Uuid), i64> = BTreeMap::new();
        bucketed(&self.conn, &edges, sql, &args, |bucket, row| {
            *deltas.entry((bucket, row.get(1)?)).or_default() += row.get::<_, i64>(2)?;
            Ok(())
        })?;

        Ok(deltas
            .into_iter()
            .map(|((bucket, target_id), delta)| BucketTargetTotals {
                bucket: bucket_index(bucket),
                target_id,
                delta,
            })
            .collect())
    }

    /// The heaviest expenses of the range, largest first. The opening balance
    /// of a wallet opened below zero is left out (module doc).
    pub fn top_expenses(
        &self,
        vault_id: Uuid,
        from: Timestamp,
        to: Timestamp,
        person: Option<String>,
        limit: u32,
    ) -> Result<Vec<TopExpense>> {
        // The opening's argument goes in before the LIMIT's: both are
        // positional.
        let (where_sql, mut args) = range_scope(vault_id, from, to, person.as_deref())?;
        let sql = format!(
            "SELECT t.id, t.occurred_at, t.occurred_offset, t.note, c.name, c.is_system,
                    t.person, t.amount
             FROM transactions t JOIN categories c ON c.id = t.category_id
             {where_sql} AND t.kind = 'expense'
             ORDER BY t.amount DESC, t.occurred_at DESC, t.id DESC
             LIMIT ?"
        );
        args.push(Value::Integer(i64::from(limit)));
        query_all(&self.conn, &sql, params_from_iter(args), |r| {
            Ok(TopExpense {
                transaction_id: r.get(0)?,
                occurred_at: to_fixed(r.get(1)?, r.get(2)?),
                note: r.get(3)?,
                category: r.get(4)?,
                category_is_system: r.get(5)?,
                person: r.get(6)?,
                amount: r.get(7)?,
            })
        })
    }
}
