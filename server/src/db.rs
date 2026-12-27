//! `server.sqlite`: accounts, tokens, vault memberships and invites. The vault
//! log and its projection live in the other database, a
//! [`sparagne_core::Core`]; this one only knows who may touch them.

use std::{path::Path, time::Duration};

use rusqlite::{
    Connection, OptionalExtension, Params, Row, Transaction, TransactionBehavior, params,
};
use sparagne_core::sync::{MemberEntry, MemberRole};
use uuid::Uuid;

use crate::error::{ApiError, ApiResult};

const SCHEMA_V1: &str = "\
CREATE TABLE users (
    id            BLOB PRIMARY KEY,
    username      TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    created_at    INTEGER NOT NULL
);

CREATE TABLE tokens (
    hash       TEXT PRIMARY KEY,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX ix_tokens_user ON tokens(user_id);

CREATE TABLE vault_memberships (
    vault_id   BLOB NOT NULL,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    role       TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (vault_id, user_id)
);
CREATE INDEX ix_memberships_user ON vault_memberships(user_id);
";
/// Invites to a vault. A binary that only knows version 1 still opens the
/// file: it never looks at this table.
const SCHEMA_V2: &str = "\
CREATE TABLE vault_invites (
    id         BLOB PRIMARY KEY,
    hash       TEXT NOT NULL UNIQUE,
    vault_id   BLOB NOT NULL,
    role       TEXT NOT NULL,
    created_by BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    used_by    BLOB REFERENCES users(id) ON DELETE SET NULL,
    used_at    INTEGER
);
CREATE INDEX ix_invites_vault ON vault_invites(vault_id);
";
/// What takes the file from each version to the next.
const MIGRATIONS: [&str; 2] = [SCHEMA_V1, SCHEMA_V2];
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// An account as the API sees it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct User {
    pub id: Uuid,
    pub username: String,
}

/// An invite to a vault, without its token: only the digest is stored, and
/// it never leaves this file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Invite {
    pub id: Uuid,
    pub vault_id: Uuid,
    /// What it grants: editor or viewer.
    pub role: MemberRole,
    /// Username of the owner who made it.
    pub created_by: String,
    pub created_at: i64,
    pub expires_at: i64,
    pub used_at: Option<i64>,
    pub used_by: Option<String>,
}

/// What [`ServerDb::insert_invite`] stores.
#[derive(Clone, Copy, Debug)]
pub struct NewInvite {
    pub vault_id: Uuid,
    pub role: MemberRole,
    pub created_by: Uuid,
    pub created_at: i64,
    pub expires_at: i64,
}

/// The current time in unix seconds, as the tables here store it.
pub(crate) fn now() -> i64 {
    jiff::Timestamp::now().as_second()
}

/// Handle to the server's own database.
pub struct ServerDb {
    conn: Connection,
}

impl ServerDb {
    /// Open (or create) the file and migrate it.
    pub fn open(path: impl AsRef<Path>) -> ApiResult<Self> {
        Self::init(Connection::open(path)?)
    }

    /// Fresh in-memory database, for tests.
    pub fn open_in_memory() -> ApiResult<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> ApiResult<Self> {
        // The server and `sparagne-server user …` may hold the file at once:
        // a writer waits for the other instead of failing with SQLITE_BUSY.
        conn.busy_timeout(BUSY_TIMEOUT)?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        let _journal: String =
            conn.pragma_update_and_check(None, "journal_mode", "WAL", |row| row.get(0))?;
        let db = Self { conn };
        if db.version()? < MIGRATIONS.len() {
            // Read again inside: the server and the CLI may both have found
            // an old file.
            db.transaction(|db| {
                for migration in MIGRATIONS.iter().skip(db.version()?) {
                    db.conn.execute_batch(migration)?;
                }
                db.conn
                    .pragma_update(None, "user_version", MIGRATIONS.len() as i64)?;
                Ok(())
            })?;
        }
        Ok(db)
    }

    /// How many of [`MIGRATIONS`] the file has been through.
    fn version(&self) -> ApiResult<usize> {
        let version: i64 = self
            .conn
            .pragma_query_value(None, "user_version", |row| row.get(0))?;
        Ok(usize::try_from(version).unwrap_or_default())
    }

    /// Runs `work` as one write: all of it, or none when it fails. The lock
    /// is taken first, so what `work` reads still holds when it writes, the
    /// CLI's own writes included.
    pub fn transaction<T>(&self, work: impl FnOnce(&Self) -> ApiResult<T>) -> ApiResult<T> {
        let tx = Transaction::new_unchecked(&self.conn, TransactionBehavior::Immediate)?;
        let out = work(self)?;
        tx.commit()?;
        Ok(out)
    }

    fn rows<T>(
        &self,
        sql: &str,
        args: impl Params,
        row: impl FnMut(&Row<'_>) -> rusqlite::Result<T>,
    ) -> ApiResult<Vec<T>> {
        let mut stmt = self.conn.prepare(sql)?;
        let rows = stmt.query_map(args, row)?.collect::<Result<_, _>>()?;
        Ok(rows)
    }

    /// Inserts an account; the username is unique.
    pub fn insert_user(&self, username: &str, password_hash: &str, now: i64) -> ApiResult<User> {
        let id = Uuid::now_v7();
        let changed = self.conn.execute(
            "INSERT OR IGNORE INTO users (id, username, password_hash, created_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![id, username, password_hash, now],
        )?;
        if changed == 0 {
            return Err(ApiError::already_exists("username already taken"));
        }
        Ok(User {
            id,
            username: username.to_string(),
        })
    }

    pub fn user_with_hash(&self, username: &str) -> ApiResult<Option<(User, String)>> {
        let row = self
            .conn
            .query_row(
                "SELECT id, username, password_hash FROM users WHERE username = ?1",
                params![username],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        Ok(row.map(|(id, username, hash)| (User { id, username }, hash)))
    }

    pub fn user_by_username(&self, username: &str) -> ApiResult<Option<User>> {
        Ok(self.user_with_hash(username)?.map(|(user, _)| user))
    }

    pub fn set_password_hash(&self, user_id: Uuid, password_hash: &str) -> ApiResult<()> {
        self.conn.execute(
            "UPDATE users SET password_hash = ?2 WHERE id = ?1",
            params![user_id, password_hash],
        )?;
        Ok(())
    }

    /// Every account with its creation time (unix seconds), by username.
    pub fn users(&self) -> ApiResult<Vec<(String, i64)>> {
        self.rows(
            "SELECT username, created_at FROM users ORDER BY username",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
    }

    /// Stores a token by its sha256 hex digest.
    pub fn insert_token(
        &self,
        token_hash: &str,
        user_id: Uuid,
        now: i64,
        expires_at: i64,
    ) -> ApiResult<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO tokens (hash, user_id, created_at, expires_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![token_hash, user_id, now, expires_at],
        )?;
        Ok(())
    }

    /// The account a still valid token belongs to. Expired rows are dropped.
    pub fn user_for_token(&self, token_hash: &str, now: i64) -> ApiResult<Option<User>> {
        let row = self
            .conn
            .query_row(
                "SELECT u.id, u.username, t.expires_at
                 FROM tokens t JOIN users u ON u.id = t.user_id
                 WHERE t.hash = ?1",
                params![token_hash],
                |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)?)),
            )
            .optional()?;
        match row {
            Some((id, username, expires_at)) if expires_at > now => Ok(Some(User { id, username })),
            Some(_) => self.delete_token(token_hash).map(|()| None),
            None => Ok(None),
        }
    }

    pub fn delete_token(&self, token_hash: &str) -> ApiResult<()> {
        self.conn
            .execute("DELETE FROM tokens WHERE hash = ?1", params![token_hash])?;
        Ok(())
    }

    /// Revokes every token of an account but `keep` (the digest of the one
    /// in use, when there is one), and the invites it made that nobody used:
    /// whoever is being logged out may have made them. Returns how many
    /// tokens were revoked.
    pub fn delete_tokens_of_user(&self, user_id: Uuid, keep: Option<&str>) -> ApiResult<usize> {
        self.conn.execute(
            "DELETE FROM vault_invites WHERE created_by = ?1 AND used_at IS NULL",
            params![user_id],
        )?;
        Ok(self.conn.execute(
            "DELETE FROM tokens WHERE user_id = ?1 AND hash IS NOT ?2",
            params![user_id, keep],
        )?)
    }

    pub fn purge_expired_tokens(&self, now: i64) -> ApiResult<()> {
        self.conn
            .execute("DELETE FROM tokens WHERE expires_at <= ?1", params![now])?;
        Ok(())
    }

    /// The role of an account on a vault, `None` when it is not a member.
    pub fn membership(&self, vault_id: Uuid, user_id: Uuid) -> ApiResult<Option<MemberRole>> {
        Ok(self
            .conn
            .query_row(
                "SELECT role FROM vault_memberships WHERE vault_id = ?1 AND user_id = ?2",
                params![vault_id, user_id],
                |r| r.get(0),
            )
            .optional()?)
    }

    /// Adds or changes a membership.
    pub fn set_membership(
        &self,
        vault_id: Uuid,
        user_id: Uuid,
        role: MemberRole,
        now: i64,
    ) -> ApiResult<()> {
        self.conn.execute(
            "INSERT INTO vault_memberships (vault_id, user_id, role, created_at)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(vault_id, user_id) DO UPDATE SET role = excluded.role",
            params![vault_id, user_id, role, now],
        )?;
        Ok(())
    }

    pub fn remove_membership(&self, vault_id: Uuid, user_id: Uuid) -> ApiResult<()> {
        self.conn.execute(
            "DELETE FROM vault_memberships WHERE vault_id = ?1 AND user_id = ?2",
            params![vault_id, user_id],
        )?;
        Ok(())
    }

    pub fn memberships_of_user(&self, user_id: Uuid) -> ApiResult<Vec<(Uuid, MemberRole)>> {
        self.rows(
            "SELECT vault_id, role FROM vault_memberships WHERE user_id = ?1",
            params![user_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
    }

    /// Members of a vault: the owner first, then editors, then viewers.
    pub fn members_of_vault(&self, vault_id: Uuid) -> ApiResult<Vec<MemberEntry>> {
        self.rows(
            "SELECT u.username, m.role
             FROM vault_memberships m JOIN users u ON u.id = m.user_id
             WHERE m.vault_id = ?1
             ORDER BY CASE m.role WHEN 'owner' THEN 0 WHEN 'editor' THEN 1 ELSE 2 END,
                      lower(u.username)",
            params![vault_id],
            |r| {
                Ok(MemberEntry {
                    username: r.get(0)?,
                    role: r.get(1)?,
                })
            },
        )
    }

    /// Stores an invite by its token's sha256 hex digest, and drops those
    /// that expired unused before `stale`.
    pub fn insert_invite(&self, hash: &str, invite: NewInvite, stale: i64) -> ApiResult<Uuid> {
        self.conn.execute(
            "DELETE FROM vault_invites WHERE used_at IS NULL AND expires_at <= ?1",
            params![stale],
        )?;
        let id = Uuid::now_v7();
        self.conn.execute(
            "INSERT INTO vault_invites
                 (id, hash, vault_id, role, created_by, created_at, expires_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                id,
                hash,
                invite.vault_id,
                invite.role,
                invite.created_by,
                invite.created_at,
                invite.expires_at
            ],
        )?;
        Ok(id)
    }

    fn select_invites(&self, filter: &str, args: impl Params) -> ApiResult<Vec<Invite>> {
        self.rows(
            &format!(
                "SELECT i.id, i.vault_id, i.role, c.username, i.created_at, i.expires_at,
                        i.used_at, u.username
                 FROM vault_invites i
                 JOIN users c ON c.id = i.created_by
                 LEFT JOIN users u ON u.id = i.used_by
                 {filter} ORDER BY i.created_at DESC, i.id DESC"
            ),
            args,
            |r| {
                Ok(Invite {
                    id: r.get(0)?,
                    vault_id: r.get(1)?,
                    role: r.get(2)?,
                    created_by: r.get(3)?,
                    created_at: r.get(4)?,
                    expires_at: r.get(5)?,
                    used_at: r.get(6)?,
                    used_by: r.get(7)?,
                })
            },
        )
    }

    /// Every invite on the server, newest first.
    pub fn invites(&self) -> ApiResult<Vec<Invite>> {
        self.select_invites("", [])
    }

    pub fn invites_of_vault(&self, vault_id: Uuid) -> ApiResult<Vec<Invite>> {
        self.select_invites("WHERE i.vault_id = ?1", params![vault_id])
    }

    pub fn invite(&self, id: Uuid) -> ApiResult<Option<Invite>> {
        Ok(self.select_invites("WHERE i.id = ?1", params![id])?.pop())
    }

    pub fn invite_by_hash(&self, hash: &str) -> ApiResult<Option<Invite>> {
        Ok(self
            .select_invites("WHERE i.hash = ?1", params![hash])?
            .pop())
    }

    /// Spends an invite, once.
    pub fn use_invite(&self, id: Uuid, user_id: Uuid, now: i64) -> ApiResult<()> {
        let changed = self.conn.execute(
            "UPDATE vault_invites SET used_by = ?2, used_at = ?3
             WHERE id = ?1 AND used_at IS NULL",
            params![id, user_id, now],
        )?;
        if changed == 0 {
            return Err(ApiError::invite_used());
        }
        Ok(())
    }

    /// Deletes an invite nobody used. A used one stays: it is a member by
    /// now, and says who let them in.
    pub fn delete_invite(&self, id: Uuid) -> ApiResult<()> {
        let changed = self.conn.execute(
            "DELETE FROM vault_invites WHERE id = ?1 AND used_at IS NULL",
            params![id],
        )?;
        if changed == 0 {
            return Err(ApiError::invite_used());
        }
        Ok(())
    }
}
