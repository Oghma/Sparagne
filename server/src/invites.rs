//! Invites: a link the owner of a vault sends by any channel, for somebody
//! who may not have an account yet. The token is 32 random bytes, shown once
//! and stored as its sha256 digest like a session's; it is used once, expires
//! ([`Config::invite_ttl_days`](crate::Config)) and can be revoked until then.
//! It grants one role on one vault, both fixed when it is made.
//!
//! With registration closed an invite still makes an account, unless
//! [`Config::invite_registration`](crate::Config) is off: registration is
//! closed to whoever merely reaches the server, and the holder of an invite
//! was let in by somebody with an account.
//!
//! The token travels in bodies, never in a path, so it stays out of the logs
//! of the server and of the proxy. Presenting one counts against the address
//! like a login (`ratelimit`).

use std::time::Instant;

use axum::{extract::State, http::StatusCode, response::Html};
use serde::{Deserialize, Serialize};
use sparagne_core::{
    Core,
    sync::{Credentials, MemberRole, TokenResponse},
};
use uuid::Uuid;

use crate::{
    auth::{CurrentUser, digest, hash_with, issue_token, new_account, new_token},
    client_ip::ClientIp,
    db::{Invite, NewInvite, ServerDb, now},
    error::{ApiError, ApiResult},
    extract::{Json, Path},
    members::require_owner,
    state::AppState,
};

/// How long an invite stays in the owner's list once it was used or expired.
const HISTORY_SECS: i64 = 30 * 86_400;

/// Body of `POST /vaults/{vault_id}/invites`.
#[derive(Clone, Copy, Debug, Deserialize)]
pub struct CreateInviteRequest {
    pub role: MemberRole,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InviteState {
    Pending,
    Used,
    Expired,
}

/// One row of `GET /vaults/{vault_id}/invites`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct InviteEntry {
    pub id: Uuid,
    pub role: MemberRole,
    /// By the server's clock, so an app does not have to trust its own.
    pub state: InviteState,
    /// Unix seconds.
    pub created_at: i64,
    pub expires_at: i64,
    pub used_by: Option<String>,
}

impl InviteEntry {
    fn new(invite: Invite, now: i64) -> Self {
        Self {
            id: invite.id,
            role: invite.role,
            state: match invite.used_at {
                Some(_) => InviteState::Used,
                None if invite.expires_at <= now => InviteState::Expired,
                None => InviteState::Pending,
            },
            created_at: invite.created_at,
            expires_at: invite.expires_at,
            used_by: invite.used_by,
        }
    }
}

/// Response of `POST /vaults/{vault_id}/invites`: the only time the token is
/// shown.
#[derive(Clone, Serialize, Deserialize)]
pub struct CreatedInvite {
    pub id: Uuid,
    pub token: String,
    pub expires_at: i64,
}

/// Body of `POST /invites/preview` and `POST /invites/accept`.
#[derive(Clone, Deserialize)]
pub struct InviteToken {
    pub token: String,
}

/// Body of `POST /invites/register`. No `Debug`: it holds a password.
#[derive(Clone, Deserialize)]
pub struct RegisterWithInvite {
    pub token: String,
    #[serde(flatten)]
    pub credentials: Credentials,
}

/// Response of `POST /invites/preview`: what its holder is about to join.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct InvitePreview {
    pub vault_name: String,
    pub invited_by: String,
    pub role: MemberRole,
    pub expires_at: i64,
    /// Whether `POST /invites/register` would make an account.
    pub may_register: bool,
}

/// `POST /vaults/{vault_id}/invites`: the owner makes an invite.
pub async fn create(
    State(state): State<AppState>,
    user: CurrentUser,
    Path(vault_id): Path<Uuid>,
    Json(request): Json<CreateInviteRequest>,
) -> ApiResult<(StatusCode, Json<CreatedInvite>)> {
    if request.role == MemberRole::Owner {
        return Err(ApiError::invalid_request("the owner cannot be changed"));
    }
    let created = state
        .run(move |state| {
            let core = state.core();
            let db = state.db();
            require_owner(&db, vault_id, user.id)?;
            // A deleted vault keeps its memberships.
            core.vault(vault_id)?.ok_or_else(ApiError::not_found)?;
            let token = new_token();
            let created_at = now();
            let expires_at = created_at.saturating_add(state.config().invite_ttl_seconds());
            let invite = NewInvite {
                vault_id,
                role: request.role,
                created_by: user.id,
                created_at,
                expires_at,
            };
            let id = db.insert_invite(&digest(&token), invite, created_at - HISTORY_SECS)?;
            Ok(CreatedInvite {
                id,
                token,
                expires_at,
            })
        })
        .await?;
    Ok((StatusCode::CREATED, Json(created)))
}

/// `GET /vaults/{vault_id}/invites`, for the owner: the pending ones, and
/// those used or expired in the last 30 days, newest first.
pub async fn list(
    State(state): State<AppState>,
    user: CurrentUser,
    Path(vault_id): Path<Uuid>,
) -> ApiResult<Json<Vec<InviteEntry>>> {
    let entries = state
        .run(move |state| {
            let db = state.db();
            require_owner(&db, vault_id, user.id)?;
            let now = now();
            let recent =
                |invite: &Invite| invite.used_at.unwrap_or(invite.expires_at) > now - HISTORY_SECS;
            Ok(db
                .invites_of_vault(vault_id)?
                .into_iter()
                .filter(recent)
                .map(|invite| InviteEntry::new(invite, now))
                .collect())
        })
        .await?;
    Ok(Json(entries))
}

/// `DELETE /vaults/{vault_id}/invites/{invite_id}`: the owner cancels an
/// invite. One already used is `410 invite_used`, so nobody takes this for
/// undoing the sharing: that is removing the member.
pub async fn revoke(
    State(state): State<AppState>,
    user: CurrentUser,
    Path((vault_id, invite_id)): Path<(Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    state
        .run(move |state| {
            let db = state.db();
            require_owner(&db, vault_id, user.id)?;
            db.invite(invite_id)?
                .filter(|invite| invite.vault_id == vault_id)
                .ok_or_else(ApiError::invite_invalid)?;
            db.delete_invite(invite_id)
        })
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /invites/preview`: needs no account and spends nothing.
pub async fn preview(
    State(state): State<AppState>,
    ClientIp(from): ClientIp,
    Json(InviteToken { token }): Json<InviteToken>,
) -> ApiResult<Json<InvitePreview>> {
    state.limiter().begin_invite(from, Instant::now())?;
    let preview = state
        .run(move |state| {
            let (invite, vault_name) = presented(&state.core(), &state.db(), &token)?;
            // Not a guess, whether or not it can still be used.
            state.limiter().address_succeeded(from);
            usable(&invite)?;
            Ok(InvitePreview {
                vault_name,
                invited_by: invite.created_by,
                role: invite.role,
                expires_at: invite.expires_at,
                may_register: may_register(state),
            })
        })
        .await?;
    Ok(Json(preview))
}

/// `POST /invites/accept`: the caller joins the vault. Somebody already in
/// it is `409 already_member`, and neither their role nor the invite changes:
/// an owner trying their own link must not spend it, nor an editor become a
/// viewer.
pub async fn accept(
    State(state): State<AppState>,
    ClientIp(from): ClientIp,
    user: CurrentUser,
    Json(InviteToken { token }): Json<InviteToken>,
) -> ApiResult<StatusCode> {
    state.limiter().begin_invite(from, Instant::now())?;
    state
        .run(move |state| {
            let core = state.core();
            state.db().transaction(|db| {
                let (invite, _) = presented(&core, db, &token)?;
                state.limiter().address_succeeded(from);
                if db.membership(invite.vault_id, user.id)?.is_some() {
                    return Err(ApiError::already_member());
                }
                join(db, &invite, user.id)
            })
        })
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /invites/register`: makes an account and joins it to the vault, both
/// or neither, and logs it in. It counts as a registration too, so the
/// holder of one invite cannot ask for ever which usernames are taken.
pub async fn register(
    State(state): State<AppState>,
    ClientIp(from): ClientIp,
    Json(request): Json<RegisterWithInvite>,
) -> ApiResult<(StatusCode, Json<TokenResponse>)> {
    if !may_register(&state) {
        return Err(ApiError::registration_disabled());
    }
    state.limiter().begin_register(from, Instant::now())?;
    let RegisterWithInvite { token, credentials } = request;
    let username = new_account(&credentials)?;
    state.limiter().begin_invite(from, Instant::now())?;
    let response = state
        .run(move |state| {
            // Before the hash, which is the expensive part, and again after
            // it: the locks are not held meanwhile.
            let (invite, _) = presented(&state.core(), &state.db(), &token)?;
            // Not a guess, whether or not it can still be used.
            state.limiter().address_succeeded(from);
            usable(&invite)?;
            let hash = hash_with(state.argon(), &credentials.password)?;
            let core = state.core();
            state.db().transaction(|db| {
                let (invite, _) = presented(&core, db, &token)?;
                let now = now();
                let user = db.insert_user(&username, &hash, now)?;
                join(db, &invite, user.id)?;
                tracing::info!(
                    username,
                    invited_by = invite.created_by,
                    "account by invite"
                );
                issue_token(state, db, user, now)
            })
        })
        .await?;
    Ok((StatusCode::CREATED, Json(response)))
}

/// `GET /invite`: where the link leads when it is clicked instead of pasted.
/// The token is in the link's fragment, which a browser keeps to itself.
pub async fn landing() -> Html<&'static str> {
    Html(include_str!("invite.html"))
}

fn may_register(state: &AppState) -> bool {
    state.config().allow_registration || state.config().invite_registration
}

/// The invite `token` belongs to and the name of its vault, whether or not it
/// can still be used.
fn presented(core: &Core, db: &ServerDb, token: &str) -> ApiResult<(Invite, String)> {
    let invite = db
        .invite_by_hash(&digest(token.trim()))?
        .ok_or_else(ApiError::invite_invalid)?;
    let vault = core
        .vault(invite.vault_id)?
        .ok_or_else(ApiError::invite_invalid)?;
    Ok((invite, vault.name))
}

fn usable(invite: &Invite) -> ApiResult<()> {
    if invite.used_at.is_some() {
        return Err(ApiError::invite_used());
    }
    if invite.expires_at <= now() {
        return Err(ApiError::invite_expired());
    }
    Ok(())
}

/// Spends the invite and writes the membership, inside a transaction.
fn join(db: &ServerDb, invite: &Invite, user_id: Uuid) -> ApiResult<()> {
    usable(invite)?;
    let now = now();
    db.use_invite(invite.id, user_id, now)?;
    db.set_membership(invite.vault_id, user_id, invite.role, now)
}
