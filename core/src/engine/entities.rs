//! Engine: wallet, flow and category management commands, plus the read
//! side that supports them (merge preview, alias list, similar names).

use rusqlite::{Connection, Transaction, params};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Cx;
use crate::{
    CategoryView, Core, DomainError, FlowMode, Result,
    category::{normalize_category_display, normalize_category_key, validate_category_name},
    flow::UNALLOCATED_NAME,
    refuse_if,
    store::{query_all, query_one, str_enum},
};

pub(super) fn rename_wallet(cx: Cx<'_>, wallet_id: Uuid, name: &str) -> Result<()> {
    load_wallet(cx.tx, cx.env.vault_id, wallet_id)?;
    let name = super::normalize_name(name, "wallet")?;
    if super::name_taken(cx.tx, "wallets", cx.env.vault_id, &name, Some(wallet_id))? {
        return Err(DomainError::AlreadyExists(name));
    }
    cx.tx.execute(
        "UPDATE wallets SET name = ?1 WHERE id = ?2",
        params![name, wallet_id],
    )?;
    Ok(())
}

pub(super) fn set_wallet_archived(cx: Cx<'_>, wallet_id: Uuid, archived: bool) -> Result<()> {
    let (balance, current) = load_wallet(cx.tx, cx.env.vault_id, wallet_id)?;
    super::check_archiving("wallet", current, archived)?;
    refuse_if(archived && balance != 0, "wallet has a non-zero balance")?;
    cx.tx.execute(
        "UPDATE wallets SET archived = ?1 WHERE id = ?2",
        params![archived, wallet_id],
    )?;
    Ok(())
}

/// `(balance, archived)` of a wallet of the vault.
pub(super) fn load_wallet(
    tx: &Transaction<'_>,
    vault_id: Uuid,
    wallet_id: Uuid,
) -> Result<(i64, bool)> {
    query_one(
        tx,
        "wallet",
        "SELECT balance, archived FROM wallets WHERE id = ?1 AND vault_id = ?2",
        params![wallet_id, vault_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
}

pub(super) fn update_flow(
    cx: Cx<'_>,
    flow_id: Uuid,
    name: Option<&str>,
    mode: Option<FlowMode>,
    allow_negative: Option<bool>,
) -> Result<()> {
    refuse_if(
        name.is_none() && mode.is_none() && allow_negative.is_none(),
        "nothing to update",
    )?;
    let flow = super::load_flow(cx.tx, cx.env.vault_id, flow_id)?;
    if flow.is_unallocated {
        return Err(DomainError::InvalidFlow(
            "the Unallocated flow cannot be updated".to_string(),
        ));
    }

    let new_name = match name {
        None => flow.name.clone(),
        Some(raw) => {
            let candidate = super::normalize_name(raw, "flow")?;
            if candidate.eq_ignore_ascii_case(UNALLOCATED_NAME) {
                return Err(DomainError::InvalidFlow(
                    "flow name is reserved".to_string(),
                ));
            }
            if super::name_taken(cx.tx, "flows", cx.env.vault_id, &candidate, Some(flow_id))? {
                return Err(DomainError::AlreadyExists(candidate));
            }
            candidate
        }
    };

    if let Some(mode) = mode {
        mode.validate()?;
    }
    let (cap, income_total) = match mode {
        None => (flow.cap, flow.income_total),
        Some(FlowMode::Unlimited) => (None, None),
        Some(FlowMode::NetCapped { cap }) => {
            if flow.balance > cap {
                return Err(DomainError::MaxBalanceReached(flow.name));
            }
            (Some(cap), None)
        }
        Some(FlowMode::IncomeCapped { cap }) => {
            let total = recompute_income_total(cx.tx, cx.env.vault_id, flow_id)?;
            if total > cap {
                return Err(DomainError::MaxBalanceReached(flow.name));
            }
            (Some(cap), Some(total))
        }
    };

    if allow_negative == Some(false) && flow.balance < 0 {
        return Err(DomainError::InsufficientFunds(flow.name));
    }

    cx.tx.execute(
        "UPDATE flows SET name = ?1, cap = ?2, income_total = ?3, allow_negative = ?4 WHERE id = ?5",
        params![
            new_name,
            cap,
            income_total,
            allow_negative.unwrap_or(flow.allow_negative),
            flow_id
        ],
    )?;
    Ok(())
}

pub(super) fn set_flow_archived(cx: Cx<'_>, flow_id: Uuid, archived: bool) -> Result<()> {
    let flow = super::load_flow(cx.tx, cx.env.vault_id, flow_id)?;
    if flow.is_unallocated {
        return Err(DomainError::InvalidFlow(
            "the Unallocated flow cannot be archived".to_string(),
        ));
    }
    super::check_archiving("flow", flow.archived, archived)?;
    if archived && flow.balance != 0 {
        return Err(DomainError::InvalidFlow(
            "flow has a non-zero balance".to_string(),
        ));
    }
    cx.tx.execute(
        "UPDATE flows SET archived = ?1 WHERE id = ?2",
        params![archived, flow_id],
    )?;
    Ok(())
}

/// Cumulative income of a flow: positive legs of its non-voided transactions.
fn recompute_income_total(tx: &Transaction<'_>, vault_id: Uuid, flow_id: Uuid) -> Result<i64> {
    Ok(tx.query_row(
        "SELECT COALESCE(SUM(l.amount), 0) FROM legs l
         JOIN transactions t ON t.id = l.transaction_id
         WHERE l.target_kind = 'flow' AND l.target_id = ?1 AND l.amount > 0
           AND t.vault_id = ?2 AND t.voided_at IS NULL",
        params![flow_id, vault_id],
        |r| r.get(0),
    )?)
}

pub(super) fn rename_category(cx: Cx<'_>, category_id: Uuid, name: &str) -> Result<()> {
    user_category(cx.tx, cx.env.vault_id, category_id)?;
    let (display, key) = validate_category_name(name)?;
    if super::category_key_taken(cx.tx, cx.env.vault_id, &key, Some(category_id))? {
        return Err(DomainError::AlreadyExists(display));
    }
    // The new name may be one of this category's own aliases; the alias then
    // becomes the name and the row goes away.
    cx.tx.execute(
        "DELETE FROM category_aliases WHERE vault_id = ?1 AND category_id = ?2 AND alias_norm = ?3",
        params![cx.env.vault_id, category_id, key],
    )?;
    cx.tx.execute(
        "UPDATE categories SET name = ?1, name_norm = ?2 WHERE id = ?3",
        params![display, key, category_id],
    )?;
    Ok(())
}

pub(super) fn set_category_archived(cx: Cx<'_>, category_id: Uuid, archived: bool) -> Result<()> {
    let category = user_category(cx.tx, cx.env.vault_id, category_id)?;
    super::check_archiving("category", category.archived, archived)?;
    cx.tx.execute(
        "UPDATE categories SET archived = ?1 WHERE id = ?2",
        params![archived, category_id],
    )?;
    Ok(())
}

pub(super) fn add_alias(cx: Cx<'_>, category_id: Uuid, alias: &str) -> Result<Uuid> {
    if user_category(cx.tx, cx.env.vault_id, category_id)?.archived {
        return Err(DomainError::InvalidName("category is archived".to_string()));
    }
    let display = normalize_category_display(alias)?;
    let key = normalize_category_key(&display)?;
    if super::category_key_taken(cx.tx, cx.env.vault_id, &key, None)? {
        return Err(DomainError::AlreadyExists(display));
    }
    insert_alias(cx, cx.env.id, category_id, &display, &key)?;
    Ok(cx.env.id)
}

fn insert_alias(cx: Cx<'_>, id: Uuid, category_id: Uuid, alias: &str, key: &str) -> Result<()> {
    cx.tx.execute(
        "INSERT INTO category_aliases (id, vault_id, category_id, alias, alias_norm)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![id, cx.env.vault_id, category_id, alias, key],
    )?;
    Ok(())
}

pub(super) fn remove_alias(cx: Cx<'_>, category_id: Uuid, alias: &str) -> Result<()> {
    let key = normalize_category_key(alias)?;
    let removed = cx.tx.execute(
        "DELETE FROM category_aliases WHERE vault_id = ?1 AND category_id = ?2 AND alias_norm = ?3",
        params![cx.env.vault_id, category_id, key],
    )?;
    if removed == 0 {
        return Err(DomainError::not_found("alias"));
    }
    Ok(())
}

pub(super) fn merge_category(cx: Cx<'_>, source_id: Uuid, target_id: Uuid) -> Result<()> {
    let conflicts = merge_conflicts(cx.tx, cx.env.vault_id, source_id, target_id)?;
    if !conflicts.is_empty() {
        let kinds = conflicts
            .iter()
            .map(|c| c.kind.as_str())
            .collect::<Vec<_>>()
            .join(", ");
        return Err(DomainError::invalid_command(format!(
            "merge refused: {kinds}"
        )));
    }
    let source = load_category(cx.tx, cx.env.vault_id, source_id)?;
    let target = load_category(cx.tx, cx.env.vault_id, target_id)?;

    cx.tx.execute(
        "UPDATE transactions SET category_id = ?1 WHERE vault_id = ?2 AND category_id = ?3",
        params![target_id, cx.env.vault_id, source_id],
    )?;
    cx.tx.execute(
        "UPDATE category_aliases SET category_id = ?1 WHERE vault_id = ?2 AND category_id = ?3",
        params![target_id, cx.env.vault_id, source_id],
    )?;
    // The source name survives as an alias of the target, so the old name keeps
    // resolving. System categories take no aliases.
    if !target.is_system && source.name_norm != target.name_norm {
        let id = super::derived_id(cx.env.id, "alias");
        insert_alias(cx, id, target_id, &source.name, &source.name_norm)?;
    }
    // Nothing references the source any more: its key must become free.
    cx.tx
        .execute("DELETE FROM categories WHERE id = ?1", params![source_id])?;
    Ok(())
}

struct CategoryRow {
    name: String,
    name_norm: String,
    is_system: bool,
    archived: bool,
}

fn load_category(conn: &Connection, vault_id: Uuid, category_id: Uuid) -> Result<CategoryRow> {
    query_one(
        conn,
        "category",
        "SELECT name, name_norm, is_system, archived FROM categories
         WHERE id = ?1 AND vault_id = ?2",
        params![category_id, vault_id],
        |r| {
            Ok(CategoryRow {
                name: r.get(0)?,
                name_norm: r.get(1)?,
                is_system: r.get(2)?,
                archived: r.get(3)?,
            })
        },
    )
}

fn user_category(conn: &Connection, vault_id: Uuid, category_id: Uuid) -> Result<CategoryRow> {
    let category = load_category(conn, vault_id, category_id)?;
    if category.is_system {
        return Err(DomainError::InvalidName("system category".to_string()));
    }
    Ok(category)
}

/// Why a merge cannot go through.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum MergeConflictKind {
    /// Source and target are the same category.
    SameCategory,
    /// System categories cannot be merged away.
    SourceSystem,
    /// The target is archived.
    TargetArchived,
}

// Never stored: the strings name the conflicts in a refused merge's message.
str_enum!(MergeConflictKind {
    SameCategory => "same_category",
    SourceSystem => "source_system",
    TargetArchived => "target_archived",
});

/// One reason a merge is refused, with the name of the offending category.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergeConflict {
    pub kind: MergeConflictKind,
    pub value: String,
}

/// Outcome of [`Core::preview_merge`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePreview {
    pub ok: bool,
    pub conflicts: Vec<MergeConflict>,
}

/// An alias of a category.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AliasView {
    pub id: Uuid,
    pub category_id: Uuid,
    pub alias: String,
}

fn merge_conflicts(
    conn: &Connection,
    vault_id: Uuid,
    source_id: Uuid,
    target_id: Uuid,
) -> Result<Vec<MergeConflict>> {
    let source = load_category(conn, vault_id, source_id)?;
    let target = load_category(conn, vault_id, target_id)?;
    Ok([
        (
            source_id == target_id,
            MergeConflictKind::SameCategory,
            &source,
        ),
        (source.is_system, MergeConflictKind::SourceSystem, &source),
        (target.archived, MergeConflictKind::TargetArchived, &target),
    ]
    .into_iter()
    .filter(|(refused, ..)| *refused)
    .map(|(_, kind, category)| MergeConflict {
        kind,
        value: category.name.clone(),
    })
    .collect())
}

impl Core {
    /// What `MergeCategory` would refuse, without changing anything.
    pub fn preview_merge(
        &self,
        vault_id: Uuid,
        source_id: Uuid,
        target_id: Uuid,
    ) -> Result<MergePreview> {
        let conflicts = merge_conflicts(&self.conn, vault_id, source_id, target_id)?;
        Ok(MergePreview {
            ok: conflicts.is_empty(),
            conflicts,
        })
    }

    /// Every alias of the vault, ordered by alias.
    pub fn aliases(&self, vault_id: Uuid) -> Result<Vec<AliasView>> {
        query_all(
            &self.conn,
            "SELECT id, category_id, alias FROM category_aliases
             WHERE vault_id = ?1 ORDER BY lower(alias), alias",
            params![vault_id],
            |r| {
                Ok(AliasView {
                    id: r.get(0)?,
                    category_id: r.get(1)?,
                    alias: r.get(2)?,
                })
            },
        )
    }

    /// Active, non-system categories whose key is close to `name`, nearest
    /// first. A suggestion: creating a similar name is never blocked.
    pub fn similar_categories(&self, vault_id: Uuid, name: &str) -> Result<Vec<CategoryView>> {
        let key = normalize_category_key(name)?;
        let threshold = if key.chars().count() <= 6 { 1 } else { 2 };
        let mut scored = query_all(
            &self.conn,
            "SELECT id, name, name_norm FROM categories
             WHERE vault_id = ?1 AND is_system = 0 AND archived = 0",
            params![vault_id],
            |r| {
                let view = CategoryView {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    is_system: false,
                    archived: false,
                };
                Ok((levenshtein(&key, &r.get::<_, String>(2)?), view))
            },
        )?;
        scored.retain(|(distance, _)| (1..=threshold).contains(distance));
        scored.sort_by_cached_key(|(distance, view)| (*distance, view.name.to_lowercase()));
        Ok(scored.into_iter().map(|(_, view)| view).collect())
    }
}

/// Edit distance over chars, ported from the v1 engine.
fn levenshtein(left: &str, right: &str) -> usize {
    let left: Vec<char> = left.chars().collect();
    let right: Vec<char> = right.chars().collect();
    let mut costs: Vec<usize> = (0..=right.len()).collect();
    for (i, left_char) in left.iter().enumerate() {
        let mut last_cost = i;
        costs[0] = i + 1;
        for (j, right_char) in right.iter().enumerate() {
            let next_cost = costs[j + 1];
            let replaced = last_cost + usize::from(left_char != right_char);
            costs[j + 1] = replaced.min(costs[j] + 1).min(next_cost + 1);
            last_cost = next_cost;
        }
    }
    costs[right.len()]
}

#[cfg(test)]
mod tests {
    use super::levenshtein;

    #[test]
    fn distance_counts_edits() {
        assert_eq!(levenshtein("spesa", "spese"), 1);
        assert_eq!(levenshtein("spesa", "spesa"), 0);
        assert_eq!(levenshtein("", "abc"), 3);
        assert_eq!(levenshtein("abc", ""), 3);
        assert_eq!(levenshtein("kitten", "sitting"), 3);
    }
}
