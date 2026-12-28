//! SQLite connection and schema management, and the helpers every reader
//! shares: rows decoded in one pass, and the enums stored as text.

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, Params, Row};
use serde::de::DeserializeOwned;

use crate::{DomainError, Result};

/// Full schema, as created for a new database: already at [`SCHEMA_VERSION`].
const SCHEMA: &str = include_str!("schema.sql");
/// Version 1 databases (before sync) gain the server sequence column.
const MIGRATION_V2: &str = "
ALTER TABLE commands ADD COLUMN server_seq INTEGER;
CREATE UNIQUE INDEX ux_commands_vault_server_seq ON commands(vault_id, server_seq);
";
/// Vault names become labels: an owner may keep two vaults with the same
/// name, so replaying a vault's log never trips over a name another vault
/// took in the meantime.
const MIGRATION_V3: &str = "DROP INDEX IF EXISTS ux_vaults_owner_name;";
/// A transaction gets a person apart from its author, and a recurring template
/// an owner apart from its creator. Before version 4 no command named anybody
/// else, so both start as the author: exactly what replaying the same log on
/// version 4 gives, since a command without a person defaults to its author.
const MIGRATION_V4: &str = "
ALTER TABLE transactions ADD COLUMN person TEXT NOT NULL DEFAULT '';
UPDATE transactions SET person = created_by;
ALTER TABLE recurring_templates ADD COLUMN owner TEXT NOT NULL DEFAULT '';
UPDATE recurring_templates SET owner = created_by;
";
/// The allocation plan and its decided periods. Before version 5 no command
/// made a plan, so both tables start empty, as replaying the same log gives.
/// The index on `transactions.command_id` is how a run finds its transfers;
/// it is created only if missing, since a file taken back to an older version
/// by dropping the newer tables may still hold it.
const MIGRATION_V5: &str = "
CREATE TABLE allocation_plans (
    id         BLOB PRIMARY KEY,
    vault_id   BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    schedule   TEXT NOT NULL,
    lines      TEXT NOT NULL,
    enabled    INTEGER NOT NULL DEFAULT 1,
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX ux_allocation_plans_vault ON allocation_plans(vault_id);
CREATE TABLE allocation_runs (
    plan_id     BLOB NOT NULL REFERENCES allocation_plans(id) ON DELETE CASCADE,
    period_date TEXT NOT NULL,
    outcome     TEXT NOT NULL,
    total       INTEGER NOT NULL,
    command_id  BLOB NOT NULL,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    PRIMARY KEY (plan_id, period_date)
);
CREATE INDEX IF NOT EXISTS ix_transactions_command ON transactions(command_id);
";
/// Loans and their events. Before version 6 no command made a loan, so both
/// tables start empty, as replaying the same log gives.
const MIGRATION_V6: &str = "
CREATE TABLE loans (
    id              BLOB PRIMARY KEY,
    vault_id        BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    note            TEXT,
    principal       INTEGER NOT NULL,
    annual_rate_ppm INTEGER NOT NULL,
    months          INTEGER NOT NULL,
    first_due       TEXT NOT NULL,
    installment     TEXT NOT NULL,
    upfront_fees    INTEGER NOT NULL DEFAULT 0,
    installment_fee INTEGER NOT NULL DEFAULT 0,
    recurring_id    BLOB,
    archived_at     INTEGER,
    created_by      TEXT NOT NULL,
    created_at      INTEGER NOT NULL
);
CREATE INDEX ix_loans_vault ON loans(vault_id);
CREATE UNIQUE INDEX ux_loans_recurring ON loans(recurring_id) WHERE recurring_id IS NOT NULL;
CREATE TABLE loan_events (
    id         BLOB PRIMARY KEY,
    loan_id    BLOB NOT NULL REFERENCES loans(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,
    kind       TEXT NOT NULL,
    payload    TEXT NOT NULL,
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX ix_loan_events_loan ON loan_events(loan_id);
";
/// Homes and their owners, owners on loans, recurring transfers, and the
/// payers of a loan in place of its single linked template. The one data
/// step moves each link to a payer taking the rest of every installment:
/// exactly what replaying `CreateLoan.recurring_id` or `SetLoanRecurring`
/// writes on version 7. Before version 7 no command made an asset, named a
/// loan's owners or a transfer's destination, so the rest starts empty.
const MIGRATION_V7: &str = "
CREATE TABLE assets (
    id          BLOB PRIMARY KEY,
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,
    name        TEXT NOT NULL,
    note        TEXT,
    value       INTEGER NOT NULL,
    acquired_on TEXT NOT NULL,
    owners      TEXT NOT NULL,
    archived_at INTEGER,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL
);
CREATE INDEX ix_assets_vault ON assets(vault_id);
ALTER TABLE loans ADD COLUMN asset_id BLOB REFERENCES assets(id) ON DELETE SET NULL;
ALTER TABLE loans ADD COLUMN owners TEXT;
ALTER TABLE recurring_templates ADD COLUMN to_wallet_id BLOB;
CREATE TABLE loan_payers (
    loan_id      BLOB NOT NULL REFERENCES loans(id) ON DELETE CASCADE,
    ordinal      INTEGER NOT NULL,
    recurring_id BLOB NOT NULL,
    share_bp     INTEGER,
    fixed_amount INTEGER,
    PRIMARY KEY (loan_id, ordinal),
    CHECK (share_bp IS NULL OR fixed_amount IS NULL)
);
CREATE UNIQUE INDEX ux_loan_payers_recurring ON loan_payers(recurring_id);
INSERT INTO loan_payers (loan_id, ordinal, recurring_id, share_bp, fixed_amount)
    SELECT id, 0, recurring_id, NULL, NULL FROM loans WHERE recurring_id IS NOT NULL;
DROP INDEX ux_loans_recurring;
ALTER TABLE loans DROP COLUMN recurring_id;
";
/// No table changes. The version tells apart the cores that read
/// `restore_transaction`, `delete_loan`, `clear_loan_owners` and
/// `delete_asset`: an older one could not replay a log holding them, so it
/// must refuse the file rather than fail at its next sync.
const MIGRATION_V8: &str = "";
/// Holdings and their prices. Before version 9 no command made a holding, so
/// both tables start empty, as replaying the same log gives.
const MIGRATION_V9: &str = "
CREATE TABLE holdings (
    id          BLOB PRIMARY KEY,
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    details     TEXT NOT NULL,
    name        TEXT NOT NULL,
    owners      TEXT NOT NULL,
    archived_at INTEGER,
    deleted_at  INTEGER,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL
);
CREATE INDEX ix_holdings_vault ON holdings(vault_id);
CREATE TABLE holding_prices (
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,
    price      TEXT NOT NULL,
    value      INTEGER NOT NULL,
    source     TEXT NOT NULL,
    PRIMARY KEY (holding_id, date)
);
";
/// The purchases and sales of a holding, its savings plan and the installments
/// skipped. Before version 10 no command made one, so nothing is there yet, as
/// replaying the same log gives; a holding's typed totals stay what it held
/// before its first operation. A step of its own although version 9 was never
/// released: files already at 9 exist, and a core of version 9 cannot replay
/// the new commands, so it must refuse the file.
const MIGRATION_V10: &str = "
ALTER TABLE holdings ADD COLUMN plan TEXT;
CREATE TABLE holding_operations (
    id         BLOB PRIMARY KEY,
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    operation  TEXT NOT NULL,
    plan_date  TEXT,
    deleted_at INTEGER,
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX ix_holding_operations_holding ON holding_operations(holding_id);
CREATE TABLE holding_skips (
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,
    PRIMARY KEY (holding_id, date)
);
";
/// Every step, keyed by the version it leads to: a database at version `v`
/// runs, in order, each step whose key is above `v`.
const MIGRATIONS: &[(i64, &str)] = &[
    (2, MIGRATION_V2),
    (3, MIGRATION_V3),
    (4, MIGRATION_V4),
    (5, MIGRATION_V5),
    (6, MIGRATION_V6),
    (7, MIGRATION_V7),
    (8, MIGRATION_V8),
    (9, MIGRATION_V9),
    (10, MIGRATION_V10),
];
const SCHEMA_VERSION: i64 = 10;

/// Handle to one local database (one file per account, many vaults).
pub struct Core {
    pub(crate) conn: Connection,
}

impl std::fmt::Debug for Core {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Core").finish_non_exhaustive()
    }
}

impl Core {
    /// Open (or create) a database file and migrate it.
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        Self::init(Connection::open(path)?)
    }

    /// Fresh in-memory database, for tests and replay.
    pub fn open_in_memory() -> Result<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    /// A new database gets [`SCHEMA`], an older one every migration above its
    /// version; either way in one transaction with the new `user_version`, so
    /// a step that fails leaves the file as it was. The pragmas stay outside:
    /// SQLite does not switch the journal mode inside a transaction.
    fn init(mut conn: Connection) -> Result<Self> {
        conn.pragma_update(None, "foreign_keys", "ON")?;
        let _journal: String =
            conn.pragma_update_and_check(None, "journal_mode", "WAL", |row| row.get(0))?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
        if version == SCHEMA_VERSION {
            return Ok(Self { conn });
        }
        if !(0..SCHEMA_VERSION).contains(&version) {
            return Err(DomainError::Storage(format!(
                "database schema version {version} is newer than this core ({SCHEMA_VERSION})"
            )));
        }
        let tx = conn.transaction()?;
        if version == 0 {
            tx.execute_batch(SCHEMA)?;
        } else {
            for (_, step) in MIGRATIONS.iter().filter(|(target, _)| *target > version) {
                tx.execute_batch(step)?;
            }
        }
        tx.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        tx.commit()?;
        Ok(Self { conn })
    }
}

/// Every row `sql` returns, each decoded by `row`.
pub(crate) fn query_all<T>(
    conn: &Connection,
    sql: &str,
    args: impl Params,
    row: impl FnMut(&Row<'_>) -> rusqlite::Result<T>,
) -> Result<Vec<T>> {
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt
        .query_map(args, row)?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

/// The one row `sql` returns, decoded by `row`, or [`DomainError::NotFound`]
/// for `what`.
pub(crate) fn query_one<T>(
    conn: &Connection,
    what: &str,
    sql: &str,
    args: impl Params,
    row: impl FnOnce(&Row<'_>) -> rusqlite::Result<T>,
) -> Result<T> {
    conn.query_row(sql, args, row)
        .optional()?
        .ok_or_else(|| DomainError::not_found(what))
}

/// Whether `sql`, a `SELECT` of its own, returns any row.
pub(crate) fn exists(conn: &Connection, sql: &str, args: impl Params) -> Result<bool> {
    Ok(conn.prepare(sql)?.exists(args)?)
}

/// Column `idx`, JSON text.
pub(crate) fn json_column<T: DeserializeOwned>(row: &Row<'_>, idx: usize) -> rusqlite::Result<T> {
    parse_column(row, idx, |text| serde_json::from_str(text))
}

/// Column `idx` as text, decoded by `parse` inside the row closure: a value
/// `parse` refuses fails the read like a column of the wrong type, which
/// reaches the caller as [`DomainError::Storage`].
pub(crate) fn parse_column<T, E>(
    row: &Row<'_>,
    idx: usize,
    parse: impl FnOnce(&str) -> std::result::Result<T, E>,
) -> rusqlite::Result<T>
where
    E: Into<Box<dyn std::error::Error + Send + Sync>>,
{
    let value = row.get_ref(idx)?;
    let failed = |err: Box<dyn std::error::Error + Send + Sync>| {
        rusqlite::Error::FromSqlConversionFailure(idx, value.data_type(), err)
    };
    let text = value.as_str().map_err(|err| failed(Box::new(err)))?;
    parse(text).map_err(|err| failed(err.into()))
}

/// `as_str`, `ToSql` and `FromSql` for an enum stored as text, all three from
/// one table of variants and strings, so a column and the variant it names
/// cannot drift apart. The enum keeps its own docs and derives. A string no
/// variant names fails the read as a conversion error, which reaches the
/// caller as [`DomainError::Storage`]. The strings live in users' databases:
/// never change one.
macro_rules! str_enum {
    ($name:ident { $($variant:ident => $text:literal),+ $(,)? }) => {
        impl $name {
            /// The string this variant is stored as.
            #[must_use]
            pub const fn as_str(self) -> &'static str {
                match self {
                    $(Self::$variant => $text,)+
                }
            }
        }

        impl rusqlite::types::ToSql for $name {
            fn to_sql(&self, a: rusqlite::types::Assign<'_>) -> rusqlite::Result<()> {
                rusqlite::types::ToSql::to_sql(self.as_str(), a)
            }
        }

        impl rusqlite::types::FromSql for $name {
            fn column_result(
                value: rusqlite::types::ValueRef<'_>,
            ) -> rusqlite::types::FromSqlResult<Self> {
                match value.as_str()? {
                    $($text => Ok(Self::$variant),)+
                    other => Err(rusqlite::types::FromSqlError::Other(
                        format!("unknown {} '{other}'", stringify!($name)).into(),
                    )),
                }
            }
        }
    };
}
pub(crate) use str_enum;

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use std::path::PathBuf;

    use uuid::Uuid;

    use rusqlite::types::{FromSql, ToSql};

    use super::*;
    use crate::{
        Command, CommandEnvelope, Currency, MergeConflictKind, RunOutcome, TargetKind,
        TransactionFilter, TransactionKind, sync::MemberRole,
    };

    fn has_column(conn: &Connection, table: &str, column: &str) -> bool {
        let mut stmt = conn
            .prepare(&format!("PRAGMA table_info({table})"))
            .unwrap();
        stmt.query_map([], |r| r.get::<_, String>(1))
            .unwrap()
            .map(|name| name.unwrap())
            .any(|name| name == column)
    }

    fn has_table(conn: &Connection, name: &str) -> bool {
        conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1)",
            [name],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn has_index(conn: &Connection, name: &str) -> bool {
        conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ?1)",
            [name],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn user_version(conn: &Connection) -> i64 {
        conn.pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap()
    }

    fn temp_database() -> PathBuf {
        std::env::temp_dir().join(format!("sparagne-migrate-{}.sqlite", Uuid::now_v7()))
    }

    fn remove_database(path: &Path) {
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
        }
    }

    fn create_vault(core: &mut Core, name: &str) -> Uuid {
        core.execute(CommandEnvelope::create_vault("alice", name, Currency::Eur))
            .unwrap()
            .command_id
    }

    /// A file as `version` left it, holding alice's vault "Casa": before
    /// version 10 the operations and the plan are gone, before
    /// version 9 the holdings are gone, before
    /// version 7 the assets, the payers and the transfer destination are gone,
    /// at version 6 the
    /// loan tables are back as version 6 made them, before it they are gone
    /// too, before version 5 the allocation tables and the index
    /// on the transactions' command too, before version 4 the person and
    /// owner columns, before version 3 the index on the owner and the vault
    /// name is back, and before version 2 the server seq column is gone too.
    fn old_database(version: i64) -> (PathBuf, Uuid) {
        let path = temp_database();
        let casa = create_vault(&mut Core::open(&path).unwrap(), "Casa");
        let conn = Connection::open(&path).unwrap();
        if version < 10 {
            conn.execute_batch(
                "DROP TABLE holding_operations; DROP TABLE holding_skips;
                 ALTER TABLE holdings DROP COLUMN plan;",
            )
            .unwrap();
        }
        if version < 9 {
            conn.execute_batch("DROP TABLE holding_prices; DROP TABLE holdings;")
                .unwrap();
        }
        if version < 7 {
            conn.execute_batch(
                "DROP TABLE loan_payers;
                 DROP TABLE loan_events;
                 DROP TABLE loans;
                 DROP TABLE assets;
                 ALTER TABLE recurring_templates DROP COLUMN to_wallet_id;",
            )
            .unwrap();
        }
        if version == 6 {
            conn.execute_batch(MIGRATION_V6).unwrap();
        }
        if version < 5 {
            conn.execute_batch(
                "DROP TABLE allocation_runs;
                 DROP TABLE allocation_plans;
                 DROP INDEX ix_transactions_command;",
            )
            .unwrap();
        }
        if version < 4 {
            conn.execute_batch(
                "ALTER TABLE transactions DROP COLUMN person;
                 ALTER TABLE recurring_templates DROP COLUMN owner;",
            )
            .unwrap();
        }
        if version < 3 {
            conn.execute_batch(
                "CREATE UNIQUE INDEX ux_vaults_owner_name ON vaults(owner_user_id, lower(name));",
            )
            .unwrap();
        }
        if version < 2 {
            conn.execute_batch(
                "DROP INDEX ux_commands_vault_server_seq;
                 ALTER TABLE commands DROP COLUMN server_seq;",
            )
            .unwrap();
        }
        conn.pragma_update(None, "user_version", version).unwrap();
        (path, casa)
    }

    /// Opens an [`old_database`]: the schema reaches the current version, the
    /// vault survives, and its owner may now reuse its name.
    fn migrates_from(version: i64) {
        let (path, casa) = old_database(version);
        let mut core = Core::open(&path).unwrap();
        assert_eq!(user_version(&core.conn), SCHEMA_VERSION);
        assert!(has_column(&core.conn, "commands", "server_seq"));
        assert!(has_index(&core.conn, "ux_commands_vault_server_seq"));
        assert!(!has_index(&core.conn, "ux_vaults_owner_name"));
        assert!(has_column(&core.conn, "transactions", "person"));
        assert!(has_column(&core.conn, "recurring_templates", "owner"));
        assert!(has_table(&core.conn, "allocation_plans"));
        assert!(has_table(&core.conn, "allocation_runs"));
        assert!(has_index(&core.conn, "ix_transactions_command"));
        assert!(has_table(&core.conn, "loans"));
        assert!(has_table(&core.conn, "loan_events"));
        assert!(!has_index(&core.conn, "ux_loans_recurring"));
        assert!(!has_column(&core.conn, "loans", "recurring_id"));
        assert!(has_column(&core.conn, "loans", "asset_id"));
        assert!(has_column(&core.conn, "loans", "owners"));
        assert!(has_table(&core.conn, "assets"));
        assert!(has_table(&core.conn, "loan_payers"));
        assert!(has_table(&core.conn, "holdings"));
        assert!(has_table(&core.conn, "holding_prices"));
        assert!(has_column(&core.conn, "holdings", "plan"));
        assert!(has_table(&core.conn, "holding_operations"));
        assert!(has_table(&core.conn, "holding_skips"));
        assert!(has_index(&core.conn, "ux_loan_payers_recurring"));
        assert!(has_column(
            &core.conn,
            "recurring_templates",
            "to_wallet_id"
        ));

        let vaults = core.vaults().unwrap();
        assert_eq!(vaults.len(), 1);
        assert_eq!(vaults[0].id, casa);
        assert_eq!(vaults[0].name, "Casa");
        assert_eq!(core.last_seq(casa).unwrap(), 1);

        let twin = create_vault(&mut core, "casa");
        assert_ne!(twin, casa);
        assert_eq!(core.vaults().unwrap().len(), 2);
        drop(core);
        remove_database(&path);
    }

    #[test]
    fn a_new_database_starts_at_the_current_version() {
        let core = Core::open_in_memory().unwrap();
        assert_eq!(user_version(&core.conn), SCHEMA_VERSION);
        assert!(has_column(&core.conn, "commands", "server_seq"));
        assert!(!has_index(&core.conn, "ux_vaults_owner_name"));
        assert!(has_column(&core.conn, "transactions", "person"));
        assert!(has_column(&core.conn, "recurring_templates", "owner"));
        assert!(has_table(&core.conn, "allocation_plans"));
        assert!(has_table(&core.conn, "allocation_runs"));
        assert!(has_index(&core.conn, "ix_transactions_command"));
        assert!(has_table(&core.conn, "loans"));
        assert!(has_table(&core.conn, "loan_events"));
        assert!(!has_index(&core.conn, "ux_loans_recurring"));
        assert!(!has_column(&core.conn, "loans", "recurring_id"));
        assert!(has_column(&core.conn, "loans", "asset_id"));
        assert!(has_column(&core.conn, "loans", "owners"));
        assert!(has_table(&core.conn, "assets"));
        assert!(has_table(&core.conn, "loan_payers"));
        assert!(has_table(&core.conn, "holdings"));
        assert!(has_table(&core.conn, "holding_prices"));
        assert!(has_column(&core.conn, "holdings", "plan"));
        assert!(has_table(&core.conn, "holding_operations"));
        assert!(has_table(&core.conn, "holding_skips"));
        assert!(has_index(&core.conn, "ux_loan_payers_recurring"));
        assert!(has_column(
            &core.conn,
            "recurring_templates",
            "to_wallet_id"
        ));
    }

    #[test]
    fn a_version_1_database_migrates_to_the_current_version() {
        migrates_from(1);
    }

    #[test]
    fn a_version_2_database_migrates_to_the_current_version() {
        migrates_from(2);
    }

    #[test]
    fn a_version_3_database_migrates_to_the_current_version() {
        migrates_from(3);
    }

    #[test]
    fn a_version_4_database_migrates_to_the_current_version() {
        migrates_from(4);
    }

    #[test]
    fn a_version_5_database_migrates_to_the_current_version() {
        migrates_from(5);
    }

    #[test]
    fn a_version_6_database_migrates_to_the_current_version() {
        migrates_from(6);
    }

    #[test]
    fn a_version_7_database_migrates_to_the_current_version() {
        migrates_from(7);
    }

    #[test]
    fn a_version_8_database_migrates_to_the_current_version() {
        migrates_from(8);
    }

    #[test]
    fn a_version_9_database_migrates_to_the_current_version() {
        migrates_from(9);
    }

    /// A position typed on version 9 reads the same after the step.
    #[test]
    fn a_version_9_holding_keeps_its_totals() {
        let (path, casa) = old_database(9);
        let id = Uuid::now_v7();
        Connection::open(&path)
            .unwrap()
            .execute(
                "INSERT INTO holdings
                    (id, vault_id, details, name, owners, created_by, created_at)
                 VALUES (?1, ?2,
                    '{\"holding_kind\":\"etf\",\"name\":\"World\",\"quantity\":\"2.5\",\"invested\":100}',
                    'World', '[{\"person\":\"alice\",\"share_bp\":10000}]', 'alice', 0)",
                rusqlite::params![id, casa],
            )
            .unwrap();
        let core = Core::open(&path).unwrap();
        let holding = core.holdings(casa).unwrap().remove(0);
        assert_eq!(holding.id, id);
        assert_eq!(holding.quantity.to_string(), "2.5");
        assert_eq!(holding.invested, Some(100));
        assert!(holding.operations.is_empty() && holding.plan.is_none());
        drop(core);
        remove_database(&path);
    }

    /// A version 6 loan linked to a template gets that template as its only
    /// payer, taking the rest of every installment; an unlinked one gets none.
    #[test]
    fn a_linked_version_6_loan_becomes_a_loan_with_one_payer() {
        let (path, casa) = old_database(6);
        let (linked, unlinked, template) = (Uuid::now_v7(), Uuid::now_v7(), Uuid::now_v7());
        {
            let conn = Connection::open(&path).unwrap();
            for (loan, link) in [(linked, Some(template)), (unlinked, None)] {
                conn.execute(
                    "INSERT INTO loans
                        (id, vault_id, name, principal, annual_rate_ppm, months, first_due,
                         installment, recurring_id, created_by, created_at)
                     VALUES (?1, ?2, 'Mutuo', 100000, 0, 10, '2026-01-31',
                             '{\"installment\":\"computed\"}', ?3, 'alice', 0)",
                    rusqlite::params![loan, casa, link],
                )
                .unwrap();
            }
        }
        let core = Core::open(&path).unwrap();
        type PayerRow = (Uuid, i64, Uuid, Option<i64>, Option<i64>);
        let payers: Vec<PayerRow> = query_all(
            &core.conn,
            "SELECT loan_id, ordinal, recurring_id, share_bp, fixed_amount FROM loan_payers",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
        )
        .unwrap();
        assert_eq!(payers, vec![(linked, 0, template, None, None)]);
        drop(core);
        remove_database(&path);
    }

    #[test]
    fn a_migration_that_fails_halfway_leaves_the_file_as_it_was() {
        let (path, _) = old_database(1);
        {
            // The index version 2 creates already has a namesake, so that step
            // fails after its `ALTER TABLE` went through.
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch("CREATE INDEX ux_commands_vault_server_seq ON vaults(name);")
                .unwrap();
        }
        assert!(matches!(Core::open(&path), Err(DomainError::Storage(_))));

        let conn = Connection::open(&path).unwrap();
        assert_eq!(user_version(&conn), 1);
        assert!(!has_column(&conn, "commands", "server_seq"));
        assert!(has_index(&conn, "ux_vaults_owner_name"));
        drop(conn);
        remove_database(&path);
    }

    /// Writes each value into a text column and reads it back, as a string
    /// and as the enum.
    fn round_trip<T>(cases: &[(T, &str)])
    where
        T: ToSql + FromSql + PartialEq + std::fmt::Debug,
    {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("CREATE TABLE stored (value TEXT NOT NULL)")
            .unwrap();
        for (value, text) in cases {
            conn.execute("DELETE FROM stored", []).unwrap();
            conn.execute("INSERT INTO stored (value) VALUES (?1)", [value])
                .unwrap();
            let (raw, back): (String, T) = conn
                .query_row("SELECT value, value FROM stored", [], |r| {
                    Ok((r.get(0)?, r.get(1)?))
                })
                .unwrap();
            assert_eq!((raw.as_str(), &back), (*text, value));
        }
        let unknown = conn
            .query_row("SELECT 'bogus'", [], |r| r.get::<_, T>(0))
            .unwrap_err();
        assert!(matches!(
            DomainError::from(unknown),
            DomainError::Storage(_)
        ));
    }

    /// The strings every enum stored as text is written as: existing
    /// databases hold them, so none may change.
    #[test]
    fn the_enums_stored_as_text_keep_their_strings() {
        round_trip(&[
            (TransactionKind::Income, "income"),
            (TransactionKind::Expense, "expense"),
            (TransactionKind::Refund, "refund"),
            (TransactionKind::TransferWallet, "transfer_wallet"),
            (TransactionKind::TransferFlow, "transfer_flow"),
        ]);
        round_trip(&[(TargetKind::Wallet, "wallet"), (TargetKind::Flow, "flow")]);
        round_trip(&[
            (RunOutcome::Executed, "executed"),
            (RunOutcome::Skipped, "skipped"),
        ]);
        round_trip(&[
            (MemberRole::Owner, "owner"),
            (MemberRole::Editor, "editor"),
            (MemberRole::Viewer, "viewer"),
        ]);
        round_trip(&[
            (MergeConflictKind::SameCategory, "same_category"),
            (MergeConflictKind::SourceSystem, "source_system"),
            (MergeConflictKind::TargetArchived, "target_archived"),
        ]);
    }

    /// A stored kind no variant names fails the ledger's read instead of
    /// reading as an expense.
    #[test]
    fn a_corrupt_kind_fails_the_ledger_read() {
        let mut core = Core::open_in_memory().unwrap();
        let casa = create_vault(&mut core, "Casa");
        let wallet = Command::CreateWallet {
            name: "Conto".to_string(),
            opening_balance: 1000,
            occurred_at: "2026-01-05T10:00:00+01:00".parse().unwrap(),
        };
        core.execute(CommandEnvelope::new(casa, "alice", wallet))
            .unwrap();
        let ledger =
            |core: &Core| core.list_transactions(casa, &TransactionFilter::default(), 10, None);
        assert_eq!(ledger(&core).unwrap().items.len(), 1);

        core.conn
            .execute("UPDATE transactions SET kind = 'bogus'", [])
            .unwrap();
        assert!(matches!(ledger(&core), Err(DomainError::Storage(_))));
    }

    #[test]
    fn a_newer_database_is_refused() {
        let conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "user_version", 99).unwrap();
        assert!(matches!(Core::init(conn), Err(DomainError::Storage(_))));
    }
}
