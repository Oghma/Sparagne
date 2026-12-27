//! Invites to a vault: made, listed and revoked by its owner, used once by
//! somebody with an account or by somebody who makes one with the invite,
//! and the `invite` commands of the admin CLI (`docs/DEPLOY.md` §2.2).

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use axum::http::{Method, StatusCode};
use common::{Api, Client, PASSWORD, Res, basics, projection};
use serde_json::{Value, json};
use sparagne_core::{
    Command,
    sync::{MemberEntry, MemberRole, TokenResponse, VaultSummary},
};
use sparagne_server::{
    AppState, Config,
    admin::{self, AdminError},
    db::ServerDb,
    invites::{CreatedInvite, InviteEntry, InvitePreview, InviteState},
    router,
};
use uuid::Uuid;

/// alice, an account made before registration closed, with her vault synced.
async fn closed_server() -> (Api, Client, Uuid) {
    let api = Api::with_config(Config {
        allow_registration: false,
        ..Config::default()
    });
    let alice = account(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    (api, alice, vault)
}

async fn with_vault(api: &Api, mut owner: Client) -> (Client, Uuid) {
    let vault = owner.create_vault("Casa");
    owner.sync(api, vault).await;
    (owner, vault)
}

/// An account as `sparagne-server user add` makes it, logged in.
async fn account(api: &Api, username: &str) -> Client {
    let hash = sparagne_server::auth::hash_with(api.state.argon(), PASSWORD).unwrap();
    api.state.db().insert_user(username, &hash, 0).unwrap();
    let res = api.login(username, PASSWORD).await;
    assert_eq!(res.status, StatusCode::OK, "{:?}", res.body);
    Client::new(res.json::<TokenResponse>().token, username)
}

async fn create(api: &Api, token: &str, vault: Uuid, role: &str) -> Res {
    api.post(
        &format!("/vaults/{vault}/invites"),
        token,
        json!({ "role": role }),
    )
    .await
}

/// The token of a fresh invite.
async fn invite(api: &Api, owner: &Client, vault: Uuid, role: &str) -> String {
    let res = create(api, &owner.token, vault, role).await;
    assert_eq!(res.status, StatusCode::CREATED, "{:?}", res.body);
    res.json::<CreatedInvite>().token
}

async fn list(api: &Api, owner: &Client, vault: Uuid) -> Vec<InviteEntry> {
    let res = api
        .get(&format!("/vaults/{vault}/invites"), &owner.token)
        .await;
    assert_eq!(res.status, StatusCode::OK, "{:?}", res.body);
    res.json()
}

async fn preview(api: &Api, invite: &str) -> Res {
    let body = json!({ "token": invite });
    api.call(Method::POST, "/invites/preview", None, Some(body))
        .await
}

async fn accept(api: &Api, token: &str, invite: &str) -> Res {
    api.post("/invites/accept", token, json!({ "token": invite }))
        .await
}

async fn register(api: &Api, invite: &str, username: &str) -> Res {
    let body = json!({ "token": invite, "username": username, "password": PASSWORD });
    api.call(Method::POST, "/invites/register", None, Some(body))
        .await
}

async fn members(api: &Api, client: &Client, vault: Uuid) -> Vec<(String, MemberRole)> {
    api.get(&format!("/vaults/{vault}/members"), &client.token)
        .await
        .json::<Vec<MemberEntry>>()
        .into_iter()
        .map(|member| (member.username, member.role))
        .collect()
}

fn assert_refused(res: &Res, status: StatusCode, code: &str) {
    assert_eq!((res.status, res.code().as_str()), (status, code));
}

#[tokio::test]
async fn an_invite_makes_an_account_on_a_closed_server_and_joins_it() {
    let (api, alice, vault) = closed_server().await;
    let link = invite(&api, &alice, vault, "editor").await;

    let shown: InvitePreview = preview(&api, &link).await.json();
    assert_eq!(shown.vault_name, "Casa");
    assert_eq!(shown.invited_by, "alice");
    assert_eq!(shown.role, MemberRole::Editor);
    assert!(shown.may_register);

    // The name is normalized as everywhere.
    let res = register(&api, &link, " Bob ").await;
    assert_eq!(res.status, StatusCode::CREATED, "{:?}", res.body);
    let session: TokenResponse = res.json();
    assert_eq!(session.username, "bob");
    let mut bob = Client::new(session.token, "bob");
    let vaults: Vec<VaultSummary> = api.get("/vaults", &bob.token).await.json();
    assert_eq!(
        vaults.iter().map(|v| (v.id, v.role)).collect::<Vec<_>>(),
        [(vault, MemberRole::Editor)]
    );
    bob.join(&api, vault).await;
    assert_eq!(projection(&bob.core, vault), projection(&alice.core, vault));
    // An account like any other, on a server still closed to the rest.
    assert_eq!(api.login("bob", PASSWORD).await.status, StatusCode::OK);
    let stranger = api.register_as("mallory", PASSWORD).await;
    assert_refused(&stranger, StatusCode::FORBIDDEN, "registration_disabled");

    let listed = list(&api, &alice, vault).await;
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].state, InviteState::Used);
    assert_eq!(listed[0].used_by.as_deref(), Some("bob"));
}

#[tokio::test]
async fn somebody_with_an_account_accepts_an_invite() {
    let (api, alice, vault) = closed_server().await;
    let bob = account(&api, "bob").await;
    let link = invite(&api, &alice, vault, "viewer").await;

    // Pasted with a line break at the end.
    let res = accept(&api, &bob.token, &format!("{link}\n")).await;
    assert_eq!(res.status, StatusCode::NO_CONTENT, "{:?}", res.body);
    assert_eq!(
        members(&api, &alice, vault).await,
        [
            ("alice".to_string(), MemberRole::Owner),
            ("bob".to_string(), MemberRole::Viewer)
        ]
    );
    // Accepting is a session's: without one there is nobody to join.
    let body = json!({ "token": link });
    let anonymous = api
        .call(Method::POST, "/invites/accept", None, Some(body))
        .await;
    assert_refused(&anonymous, StatusCode::UNAUTHORIZED, "unauthorized");
}

#[tokio::test]
async fn an_invite_is_used_once() {
    let (api, alice, vault) = closed_server().await;
    let bob = account(&api, "bob").await;
    let carol = account(&api, "carol").await;
    let link = invite(&api, &alice, vault, "editor").await;
    assert_eq!(
        accept(&api, &bob.token, &link).await.status,
        StatusCode::NO_CONTENT
    );

    for res in [
        accept(&api, &carol.token, &link).await,
        register(&api, &link, "dave").await,
        preview(&api, &link).await,
    ] {
        assert_refused(&res, StatusCode::GONE, "invite_used");
    }
    assert!(api.state.db().user_by_username("dave").unwrap().is_none());

    // Nor by the same person, once the owner took them out.
    let removed = api
        .delete(&format!("/vaults/{vault}/members/bob"), &alice.token)
        .await;
    assert_eq!(removed.status, StatusCode::NO_CONTENT);
    let again = accept(&api, &bob.token, &link).await;
    assert_refused(&again, StatusCode::GONE, "invite_used");
    assert_eq!(members(&api, &alice, vault).await.len(), 1);
}

#[tokio::test]
async fn two_people_racing_for_an_invite_get_one_place() {
    let (api, alice, vault) = closed_server().await;
    let link = invite(&api, &alice, vault, "editor").await;
    let (bob, carol) = tokio::join!(register(&api, &link, "bob"), register(&api, &link, "carol"));
    let mut statuses = [bob.status, carol.status];
    statuses.sort();
    assert_eq!(statuses, [StatusCode::CREATED, StatusCode::GONE]);
    // The one who lost left no account behind.
    assert_eq!(api.state.db().users().unwrap().len(), 2);
    assert_eq!(members(&api, &alice, vault).await.len(), 2);
}

#[tokio::test]
async fn an_expired_invite_is_refused() {
    let api = Api::with_config(Config {
        invite_ttl_days: 0,
        ..Config::default()
    });
    let alice = Client::register(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    let bob = api.register("bob").await;
    let link = invite(&api, &alice, vault, "editor").await;

    for res in [
        preview(&api, &link).await,
        accept(&api, &bob, &link).await,
        register(&api, &link, "carol").await,
    ] {
        assert_refused(&res, StatusCode::GONE, "invite_expired");
    }
    let listed = list(&api, &alice, vault).await;
    assert_eq!(listed[0].state, InviteState::Expired);
    // The owner may clear it from the list.
    let uri = format!("/vaults/{vault}/invites/{}", listed[0].id);
    assert_eq!(
        api.delete(&uri, &alice.token).await.status,
        StatusCode::NO_CONTENT
    );
    assert!(list(&api, &alice, vault).await.is_empty());
}

#[tokio::test]
async fn an_invite_lasts_three_days_unless_told_otherwise() {
    let (api, alice, vault) = closed_server().await;
    invite(&api, &alice, vault, "editor").await;
    let listed = list(&api, &alice, vault).await;
    assert_eq!(listed[0].state, InviteState::Pending);
    assert_eq!(listed[0].expires_at - listed[0].created_at, 3 * 86_400);
}

#[tokio::test]
async fn a_revoked_invite_never_existed() {
    let (api, alice, vault) = closed_server().await;
    let bob = account(&api, "bob").await;
    let link = invite(&api, &alice, vault, "editor").await;
    let id = list(&api, &alice, vault).await[0].id;
    let uri = format!("/vaults/{vault}/invites/{id}");

    let res = api.delete(&uri, &alice.token).await;
    assert_eq!(res.status, StatusCode::NO_CONTENT, "{:?}", res.body);
    for res in [
        preview(&api, &link).await,
        accept(&api, &bob.token, &link).await,
        register(&api, &link, "carol").await,
        api.delete(&uri, &alice.token).await,
    ] {
        assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    }
    assert!(list(&api, &alice, vault).await.is_empty());
}

#[tokio::test]
async fn revoking_a_used_invite_does_not_pretend_to_undo_the_sharing() {
    let (api, alice, vault) = closed_server().await;
    let link = invite(&api, &alice, vault, "editor").await;
    register(&api, &link, "bob").await;
    let id = list(&api, &alice, vault).await[0].id;
    let res = api
        .delete(&format!("/vaults/{vault}/invites/{id}"), &alice.token)
        .await;
    assert_refused(&res, StatusCode::GONE, "invite_used");
    assert_eq!(members(&api, &alice, vault).await.len(), 2);
}

#[tokio::test]
async fn an_invite_belongs_to_its_vault() {
    let api = Api::new();
    let alice = Client::register(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    let bob = Client::register(&api, "bob").await;
    let (bob, other) = with_vault(&api, bob).await;
    let link = invite(&api, &alice, vault, "editor").await;
    let id = list(&api, &alice, vault).await[0].id;

    // bob owns another vault: through it he neither sees nor revokes it.
    assert!(list(&api, &bob, other).await.is_empty());
    let res = api
        .delete(&format!("/vaults/{other}/invites/{id}"), &bob.token)
        .await;
    assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    assert_eq!(preview(&api, &link).await.status, StatusCode::OK);

    // And it opens that vault alone.
    let carol = Client::register(&api, "carol").await;
    accept(&api, &carol.token, &link).await;
    let vaults: Vec<VaultSummary> = api.get("/vaults", &carol.token).await.json();
    assert_eq!(vaults.iter().map(|v| v.id).collect::<Vec<_>>(), [vault]);
}

#[tokio::test]
async fn only_the_owner_manages_invites() {
    let api = Api::new();
    let (alice, bob, vault, _) = basics(&api).await;
    let outsider = api.register("mallory").await;
    invite(&api, &alice, vault, "viewer").await;
    let id = list(&api, &alice, vault).await[0].id;
    let uri = format!("/vaults/{vault}/invites");

    // bob is an editor; for mallory the vault does not exist.
    for (token, status, code) in [
        (&bob.token, StatusCode::FORBIDDEN, "forbidden"),
        (&outsider, StatusCode::NOT_FOUND, "not_found"),
    ] {
        assert_refused(&create(&api, token, vault, "viewer").await, status, code);
        assert_refused(&api.get(&uri, token).await, status, code);
        let res = api.delete(&format!("{uri}/{id}"), token).await;
        assert_refused(&res, status, code);
    }
    let res = create(&api, &alice.token, vault, "owner").await;
    assert_refused(&res, StatusCode::BAD_REQUEST, "invalid_request");
    assert_eq!(list(&api, &alice, vault).await.len(), 1);
}

#[tokio::test]
async fn a_member_keeps_their_role_and_the_invite() {
    let api = Api::new();
    let (alice, bob, vault, _) = basics(&api).await;
    let link = invite(&api, &alice, vault, "viewer").await;
    for client in [&alice, &bob] {
        let res = accept(&api, &client.token, &link).await;
        assert_refused(&res, StatusCode::CONFLICT, "already_member");
    }
    assert_eq!(
        members(&api, &alice, vault).await,
        [
            ("alice".to_string(), MemberRole::Owner),
            ("bob".to_string(), MemberRole::Editor)
        ]
    );
    assert_eq!(preview(&api, &link).await.status, StatusCode::OK);
}

#[tokio::test]
async fn a_name_already_taken_does_not_spend_the_invite() {
    let (api, alice, vault) = closed_server().await;
    let link = invite(&api, &alice, vault, "editor").await;
    let taken = register(&api, &link, "alice").await;
    assert_refused(&taken, StatusCode::CONFLICT, "already_exists");
    let invalid = register(&api, &link, "x").await;
    assert_refused(&invalid, StatusCode::BAD_REQUEST, "invalid_request");
    assert_eq!(
        register(&api, &link, "bob").await.status,
        StatusCode::CREATED
    );
}

#[tokio::test]
async fn a_server_may_keep_invites_from_making_accounts() {
    let api = Api::with_config(Config {
        allow_registration: false,
        invite_registration: false,
        ..Config::default()
    });
    let alice = account(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    let link = invite(&api, &alice, vault, "editor").await;

    assert!(
        !preview(&api, &link)
            .await
            .json::<InvitePreview>()
            .may_register
    );
    let res = register(&api, &link, "bob").await;
    assert_refused(&res, StatusCode::FORBIDDEN, "registration_disabled");
    // Whoever has an account still joins with it.
    let bob = account(&api, "bob").await;
    assert_eq!(
        accept(&api, &bob.token, &link).await.status,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn guessing_invites_is_limited_like_logins() {
    let api = Api::with_config(Config {
        allow_registration: false,
        ip_max_failures: 3,
        ..Config::default()
    });
    let alice = account(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    let link = invite(&api, &alice, vault, "editor").await;

    // A real one is no guess, however often it is looked at.
    for _ in 0..5 {
        assert_eq!(preview(&api, &link).await.status, StatusCode::OK);
    }
    // One count over the three routes.
    for res in [
        preview(&api, "wrong").await,
        accept(&api, &alice.token, "wrong").await,
        register(&api, "wrong", "bob").await,
    ] {
        assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    }
    for res in [
        preview(&api, &link).await,
        accept(&api, &alice.token, &link).await,
        register(&api, &link, "bob").await,
        api.login("alice", PASSWORD).await,
    ] {
        assert_refused(&res, StatusCode::TOO_MANY_REQUESTS, "too_many_requests");
        assert!(res.headers.contains_key("retry-after"));
    }
}

#[tokio::test]
async fn an_invite_does_not_tell_for_ever_which_names_are_taken() {
    let (api, alice, vault) = closed_server().await;
    let link = invite(&api, &alice, vault, "editor").await;
    for _ in 0..10 {
        let res = register(&api, &link, "alice").await;
        assert_eq!(res.status, StatusCode::CONFLICT);
    }
    // Ten registrations an hour from one address, the invite's included.
    let res = register(&api, &link, "bob").await;
    assert_refused(&res, StatusCode::TOO_MANY_REQUESTS, "too_many_requests");
}

#[tokio::test]
async fn an_invite_dies_with_its_vault() {
    let (api, mut alice, vault) = closed_server().await;
    let bob = account(&api, "bob").await;
    let link = invite(&api, &alice, vault, "editor").await;
    alice.exec(vault, Command::DeleteVault);
    alice.sync(&api, vault).await;

    for res in [
        preview(&api, &link).await,
        accept(&api, &bob.token, &link).await,
        register(&api, &link, "carol").await,
    ] {
        assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    }
    let res = create(&api, &alice.token, vault, "editor").await;
    assert_refused(&res, StatusCode::NOT_FOUND, "not_found");
}

#[tokio::test]
async fn changing_the_password_cancels_the_invites_waiting() {
    let (api, alice, vault) = closed_server().await;
    let used = invite(&api, &alice, vault, "editor").await;
    register(&api, &used, "bob").await;
    let link = invite(&api, &alice, vault, "editor").await;

    let change = json!({ "current_password": PASSWORD, "new_password": "another passphrase" });
    let res = api.post("/auth/password", &alice.token, change).await;
    assert_eq!(res.status, StatusCode::NO_CONTENT, "{:?}", res.body);
    let res = preview(&api, &link).await;
    assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    // What already happened stays on record.
    let listed = list(&api, &alice, vault).await;
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].used_by.as_deref(), Some("bob"));
}

#[tokio::test]
async fn the_link_opened_in_a_browser_says_where_it_goes() {
    let api = Api::new();
    let res = api.call(Method::GET, "/invite", None, None).await;
    assert_eq!(res.status, StatusCode::OK);
    let kind = res.headers.get("content-type").unwrap().to_str().unwrap();
    assert!(kind.starts_with("text/html"), "{kind}");
    // The body is not JSON.
    assert_eq!(res.body, Value::Null);
}

/// A data directory of the test's own, removed afterwards.
struct DataDir(std::path::PathBuf);

impl DataDir {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("sparagne-invites-{}", Uuid::now_v7()));
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }

    fn admin(&self, args: &[&str]) -> Result<String, AdminError> {
        let mut all = vec!["--data-dir".to_string(), self.0.display().to_string()];
        all.extend(args.iter().map(ToString::to_string));
        let mut output = Vec::new();
        admin::run(&all, &mut "".as_bytes(), &mut output)?;
        Ok(String::from_utf8(output).unwrap())
    }
}

impl Drop for DataDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[tokio::test]
async fn the_cli_lists_and_revokes_the_invites_of_a_running_server() {
    let dir = DataDir::new();
    let state = AppState::open(&dir.0, Config::default()).unwrap();
    let api = Api {
        app: router(state.clone()),
        state,
    };
    assert_eq!(dir.admin(&["invite", "list"]).unwrap(), "");
    let alice = Client::register(&api, "alice").await;
    let (alice, vault) = with_vault(&api, alice).await;
    let used = invite(&api, &alice, vault, "viewer").await;
    register(&api, &used, "bob").await;
    let link = invite(&api, &alice, vault, "editor").await;

    let out = dir.admin(&["invite", "list"]).unwrap();
    let rows: Vec<Vec<&str>> = out.lines().map(|line| line.split('\t').collect()).collect();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0][1..4], [&vault.to_string(), "editor", "alice"]);
    assert!(rows[0][4].starts_with("pending until "), "{out}");
    assert!(rows[1][4].starts_with("used by bob "), "{out}");
    // Neither the token nor its digest.
    assert!(!out.contains(&link));

    let out = dir.admin(&["invite", "revoke", rows[0][0]]).unwrap();
    assert_eq!(out, format!("revoked invite {}\n", rows[0][0]));
    let res = preview(&api, &link).await;
    assert_refused(&res, StatusCode::NOT_FOUND, "invite_invalid");
    let refused = |id: &str, needle: &str| match dir.admin(&["invite", "revoke", id]) {
        Err(AdminError::Failed(message)) => assert!(message.contains(needle), "{message}"),
        other => panic!("expected a failure, got {other:?}"),
    };
    refused(rows[1][0], "already used");
    refused(rows[0][0], "no invite");
    refused("nonsense", "no invite");
}

#[test]
fn a_database_from_before_invites_is_migrated_and_keeps_its_accounts() {
    let dir = DataDir::new();
    let path = dir.0.join("server.sqlite");
    ServerDb::open(&path)
        .unwrap()
        .insert_user("alice", "hash", 7)
        .unwrap();
    // Back to version 1, which had no such table.
    let old = rusqlite::Connection::open(&path).unwrap();
    old.execute_batch("DROP TABLE vault_invites; PRAGMA user_version = 1;")
        .unwrap();
    drop(old);

    for _ in 0..2 {
        let db = ServerDb::open(&path).unwrap();
        assert_eq!(db.users().unwrap(), [("alice".to_string(), 7)]);
        assert!(db.invites().unwrap().is_empty());
    }
}
