# Sparagne v2 — Running the server

> 2026-09-12, updated 2026-09-23 (login limits, accounts from the command
> line), 2026-10-08 (image on GHCR, §3.2; release binary, §3.3),
> 2026-11-10 (trusted proxies, §2.1; a proxy on another machine, §3.3) and
> 2026-12-27 (quick start; daily backup with Compose, §4; the upgrade notes
> of every version together, §8; invites, §2.2).
> See also: `server/Dockerfile`, `server/deploy/`,
> `.github/workflows/release.yml`.

## Quick start

A host with Docker, ports 80 and 443 reachable, and a DNS record pointing
at it:

```sh
git clone --depth 1 https://github.com/Oghma/Sparagne && cd Sparagne/server/deploy
cp .env.example .env
nano .env                            # DOMAIN, and SPARAGNE_VERSION: the release to run
docker compose up -d                 # the server, Caddy with HTTPS, a daily backup
curl https://your-domain/health      # {"status":"ok"}
```

Registration is closed in `.env.example`, so the first account is made on
the host, then logged in from the app at `https://your-domain`:

```sh
printf '%s\n' "$PW" | docker compose exec -T sparagne sparagne-server user add alice
```

- Each step explained, and accounts from the command line: §3.
- No Docker, or a local network without a domain: §3.3.
- Backups and restoring one: §4, §5.
- Upgrading: §6, after reading the notes of the new version in §8.

## 1. TLS is required

The macOS app uses App Transport Security, which refuses `http://` to any
host other than `localhost`. The server therefore **always sits behind a
reverse proxy with a certificate**: `server/deploy/compose.yml` includes
Caddy, which obtains and renews a Let's Encrypt certificate on its own (all
it needs is a reachable port 80/443 and a DNS record pointing at the
domain). The URL typed in the app's settings is `https://your-domain`, never
`http://`; on a local network without a domain, `https://<address>` with a
certificate from Caddy's internal CA (§3.3).

## 2. Environment variables

| Variable | Default (in the container) | Meaning |
|---|---|---|
| `SPARAGNE_BIND` | `0.0.0.0:3000` | address:port to listen on. The Docker image already sets `0.0.0.0:3000` (Caddy is in front); without Docker, prefer `127.0.0.1:3000` with the proxy on the same machine. |
| `SPARAGNE_DATA_DIR` | `/data` | directory holding `vaults.sqlite` and `server.sqlite`. |
| `SPARAGNE_ALLOW_REGISTRATION` | `true` | when `false`, `POST /auth/register` answers `403 registration_disabled`. |
| `SPARAGNE_INVITE_REGISTRATION` | `true` | whether an invite to a vault makes an account while registration is closed (§2.2); when `false`, `POST /invites/register` answers `403 registration_disabled` too, and only people who have an account can use one. |
| `SPARAGNE_INVITE_TTL_DAYS` | `3` | how many days an invite waits to be used. |
| `SPARAGNE_TOKEN_TTL_DAYS` | `30` | how long a login token stays valid. |
| `SPARAGNE_TRUST_PROXY` | `false` (`true` in `compose.yml`) | when `true`, the client's address is the last entry of `X-Forwarded-For` instead of the TCP peer, whoever the peer is (§2.1). |
| `SPARAGNE_TRUSTED_PROXIES` | (empty) | the proxies, as addresses or CIDRs separated by commas (`192.168.1.10`, `172.16.0.0/12,::1`): `X-Forwarded-For` counts only when the TCP peer is one of them. It wins over `SPARAGNE_TRUST_PROXY`; an entry that is not an address or a CIDR stops the server at start (§2.1). |
| `SPARAGNE_LOGIN_MAX_FAILURES` | `5` | failed logins for one username within the window, after which the username is locked for another window; `0` removes the limit. |
| `SPARAGNE_LOGIN_WINDOW_SECS` | `900` | the window of the two login limits, in seconds. |
| `SPARAGNE_IP_MAX_FAILURES` | `30` | failed logins from one address within the window; `0` removes the limit. |
| `RUST_LOG` | (empty, no explicit filter) | `tracing-subscriber` env-filter syntax, e.g. `info` or `sparagne_server=debug,info`. |

TLS is the reverse proxy's job; the login limits are the server's own
(§2.1), the proxy has none.

### 2.1 Login limits

The server slows down anyone guessing a password, in memory (a restart
resets the counts) and before computing any hash:

- **Per username**: 5 failed logins in 15 minutes lock the username for 15
  minutes. While it is locked, even the right password gets `429
  too_many_requests` with a `Retry-After` header (seconds). A successful
  login resets the count. A username that does not exist locks the same
  way, so the lock does not reveal which accounts exist; a wrong current
  password in `POST /auth/password` also counts as a failed login.
- **Per address**: 30 failed logins in 15 minutes from the same address
  (for IPv6, the same /64) → `429`, whatever the username.
- **Registration**: at most 10 attempts an hour per address, valid or not,
  those with an invite included.
- **Invites**: a token the server never issued counts as a failed login of
  the address, in the same count.

**Which address.** Without a proxy it is the TCP peer. Behind a proxy the
peer is always the proxy, and every client would share one count: told to
trust the proxy, the server uses the **last** entry of `X-Forwarded-For`
instead, the one the proxy appends itself and the client cannot forge
(anyone can write the entries further left). The proxy has to append the
client's address: Caddy does by default, nginx with `proxy_set_header
X-Forwarded-For $proxy_add_x_forwarded_for;`. Two settings say whom to
trust:

- `SPARAGNE_TRUSTED_PROXIES=192.168.1.10` (addresses or CIDRs, separated by
  commas): the header counts only when the TCP peer is in the list, and
  anyone else is counted by their own address whatever they send. This is
  the one for a proxy **on another machine**, where the server's port is
  open to the network (§3.3). A peer that reaches an IPv6 socket as
  `::ffff:192.168.1.10` matches the entry `192.168.1.10`.
- `SPARAGNE_TRUST_PROXY=true`: the header counts from **any** peer. Right
  only where nothing but the proxy reaches the server: `compose.yml` turns
  it on because port 3000 is not published and only Caddy, whose address in
  the Docker network is not fixed, reaches the container; so does
  `install.sh`, with the server on `127.0.0.1`. **Never** with the server's
  port reachable directly: anyone could pick their own address and the
  per-address limit would be worthless (the per-username one stays).

With both set the list wins, and the log says so at start.

### 2.2 Invites

The owner of a vault can share it with a link instead of a username: Share…
in the app makes one, and it is sent by any channel. The link is
`https://your-domain/invite#<token>`; the invited person pastes it in the
app, which reads the server's address and the token from it. Opened in a
browser it only shows a page that says so, and the token, being in the
fragment, never reaches the server or the proxy's log that way.

| Endpoint | Who | What |
|---|---|---|
| `POST /vaults/{id}/invites` | the owner | `{"role": "editor"}` or `"viewer"` → `201` with the `token`, shown this once |
| `GET /vaults/{id}/invites` | the owner | the pending ones, and those used (by whom) or expired in the last 30 days |
| `DELETE /vaults/{id}/invites/{invite}` | the owner | cancels it; `410 invite_used` when somebody already joined with it: remove the member instead |
| `POST /invites/preview` | the holder | `{"token"}` → the vault's name, who invites, the role, whether an account can be made; spends nothing |
| `POST /invites/accept` | the holder, logged in | joins the vault; `409 already_member` changes nothing |
| `POST /invites/register` | the holder | `{"token", "username", "password"}` → an account, already in the vault and logged in, or nothing at all |

- A token is 32 random bytes, stored as its sha256 like a session's. It works
  **once**, for `SPARAGNE_INVITE_TTL_DAYS`, on one vault and with one role.
  One that was never issued, was cancelled, or whose vault was deleted is
  `404 invite_invalid`; one too old or spent is `410 invite_expired` or
  `410 invite_used`.
- Whoever holds the link can use it, so it is worth a private channel. If the
  wrong person joined, the owner sees the name in the list and removes them.
- **It makes accounts even with registration closed.** Closing registration
  keeps out whoever merely reaches the server; an invite comes from somebody
  who has an account. A new account sees the vault it was invited to and
  nothing else, but it can create vaults of its own and invite others in
  turn: with `SPARAGNE_INVITE_REGISTRATION=false` only `user add` makes
  accounts.
- Changing a password, `user passwd` and `user revoke` also cancel the
  invites of that account nobody used, as they end its other sessions.
- `invite list` and `invite revoke` (§3.1) see every vault's.

## 3. First start

1. `cd server/deploy && cp .env.example .env`, then set `DOMAIN` (the real
   domain: `compose.yml` hands it to Caddy, whose `Caddyfile` needs no
   edit), `SPARAGNE_VERSION` (the release to run, §3.2) and the other
   variables.
2. `docker compose up -d` (pulls `ghcr.io/oghma/sparagne-server` at the
   version in `.env` and starts `sparagne` + `caddy`). The host only needs
   `server/deploy/` and Docker: no sources, no Rust.
3. Check `curl https://your-domain/health` → `{"status":"ok"}`.
4. Create the accounts you need with the CLI (§3.1). `.env.example` keeps
   registration closed; the server's own default, for an `.env` without the
   variable, is still open.
5. To let people sign up from the app instead, set
   `SPARAGNE_ALLOW_REGISTRATION=true` in `.env`, then `docker compose up -d`
   again (it recreates only the `sparagne` container with the new
   variable), and close it again once they have: anyone who can reach the
   server can sign up while it is open. For one person an invite does the
   same without opening it (§2.2). **Sharing with a username does not create
   accounts**: `PUT /vaults/{id}/members` with one that does not exist
   answers `404 not_found`.

### 3.1 Accounts from the command line

The same binary manages the accounts: `sparagne-server` (or
`sparagne-server serve`) runs the server, `sparagne-server user …` works on
the accounts, `sparagne-server invite …` on the invites (§2.2), and exits. It opens only `server.sqlite` in the data directory
(`--data-dir`, else `SPARAGNE_DATA_DIR`, else `./data`) and refuses a
directory that does not hold one instead of creating an empty one. It is
meant for a running server: SQLite in WAL mode with a busy timeout copes
with the two processes, and a revoked token stops working on its next
request. It ignores `SPARAGNE_ALLOW_REGISTRATION`: it is precisely the way
to create accounts with registration closed.

| Command | Effect |
|---|---|
| `user add <name>` | creates the account; password from the first line of stdin |
| `user passwd <name>` | new password from the first line of stdin, and revokes every token of the account (it has to log in again everywhere) |
| `user list` | one account per line: username, tab, creation date (UTC) |
| `user revoke <name>` | revokes every token of the account, the password stays |
| `invite list` | one invite per line: id, vault, role, who made it, and whether it is pending, used (by whom) or expired |
| `invite revoke <id>` | cancels an invite nobody used yet |

Usernames and passwords follow the registration rules (username 3-32
characters of `[a-z0-9_.-]`, lowercased; password at least 8 characters).
The password is never an argument, so it ends up neither in the shell's
history nor in `ps`. With Docker Compose, from `server/deploy/` (`-T` lets
`exec` pass stdin through):

```sh
read -rs PW    # typed without echo
printf '%s\n' "$PW" | docker compose exec -T sparagne sparagne-server user add alice
printf '%s\n' "$PW" | docker compose exec -T sparagne sparagne-server user passwd alice
docker compose exec sparagne sparagne-server user list
docker compose exec sparagne sparagne-server user revoke alice
```

Without Docker, as the service's user (so SQLite's `-wal`/`-shm` files stay
its own); `runuser` needs root and is there even where `sudo` is not:

```sh
printf '%s\n' "$PW" | runuser -u sparagne -- env SPARAGNE_DATA_DIR=/var/lib/sparagne \
    /usr/local/bin/sparagne-server user add alice
```

On an error the command prints the reason on stderr and exits with 1 (2
for a malformed command). From the app, a user changes their own password
with `POST /auth/password`, which asks for the current one.

### 3.2 The image and where it comes from

Every version tag (`v2.0.0`) publishes the image for linux/amd64 and
linux/arm64 (`.github/workflows/release.yml`), tagged `2.0.0`, `2.0` and
`latest`; a pre-release (`v2.1.0-beta.1`) only under its own tag.
`compose.yml` takes it by version number, never `latest`, so an upgrade is
a choice made after a backup (§6).

The workflow attaches to the image a provenance attestation signed by
GitHub: it says the image was built by that workflow, from that commit of
the repository. Before using it (or upgrading):

```sh
gh attestation verify oci://ghcr.io/oghma/sparagne-server:2.0.0 --repo Oghma/Sparagne
```

To build it from the sources instead (a change not released yet, a host
that must not download anything): from a checkout of the repository,
`docker compose -f compose.yml -f compose.build.yml up -d --build`
(`server/deploy/compose.build.yml`).

### 3.3 Without Docker: the release binary (LXC, VM, bare metal)

Every release also carries the server as a static Linux binary (musl, with
SQLite built in), for amd64 and arm64, so it runs on any distribution:
`sparagne-server-<version>-x86_64-unknown-linux-musl.tar.gz` (or
`aarch64-…`), holding the binary, the systemd unit, `.env.example`,
`backup.sh` (§4) and the two scripts below, plus its `.sha256`.

**With the scripts.** On a fresh Debian host (a Proxmox LXC with Debian 13,
a VM), as root:

```sh
curl -fLO https://github.com/Oghma/Sparagne/releases/latest/download/install.sh
sh install.sh                 # --pre for pre-releases, or a version: sh install.sh 2.1.0
```

`install.sh` installs the packages it needs, fetches the archive for the
host's architecture and checks it (its checksum, and its provenance too
when `gh` is logged in), then creates the `sparagne` user, the data and
backup directories and `/etc/sparagne.env` (registration closed unless
`--allow-registration`), and installs the unit, a daily backup timer (03:30,
kept 30 days) and the update script. By default it puts Caddy in front with
HTTPS from Caddy's internal CA on the host's address (`--address` picks
another); `--http` leaves Caddy out and serves plain HTTP on port 3000. It
ends with the address to type in the app and what is left to do: trusting
the CA's root on the Macs, the accounts. It refuses a host where Sparagne
is already installed.

`sh /root/update.sh` updates it: the latest release (`--pre` includes
pre-releases, or name a version). It backs up both databases, installs the
new binary, unit and backup script, starts the server and checks
`/health`; a release that does not come up is rolled back, the databases
included, since the new binary may already have migrated them.
`/etc/sparagne.env` is never touched, and settings a new release adds are
listed. A host installed by hand before the scripts existed adopts them
with one run of `update.sh`, downloaded from a release.

**By hand**, the same steps:

```sh
V=2.0.0-beta.1; T=x86_64-unknown-linux-musl
base=https://github.com/Oghma/Sparagne/releases/download/v$V
curl -fLO "$base/sparagne-server-$V-$T.tar.gz"
curl -fLO "$base/sparagne-server-$V-$T.tar.gz.sha256"
sha256sum -c "sparagne-server-$V-$T.tar.gz.sha256"
tar xzf "sparagne-server-$V-$T.tar.gz"
```

The archive has its own provenance attestation too: on a machine with
`gh`, `gh attestation verify sparagne-server-$V-$T.tar.gz --repo
Oghma/Sparagne`.

Then `sparagne-server.service`, in the archive: the comment at its top
lists the commands (dedicated user, data directory, `/etc/sparagne.env`,
start), to run as root (without `sudo` where you already are root, as in a
container). The server listens on `127.0.0.1:3000`; the reverse proxy with
TLS (§1) is a separate service, on the same machine or another one.

**The proxy on another machine** (one reverse proxy for the whole network,
say). The server has to listen on the network and to know the proxy's
address (§2.1). The unit is replaced by every update, so the address goes
in a drop-in, `/etc/systemd/system/sparagne-server.service.d/listen.conf`:

```
[Service]
Environment=SPARAGNE_BIND=0.0.0.0:3000
```

and in `/etc/sparagne.env` (the list wins over `SPARAGNE_TRUST_PROXY`, which
is best removed all the same):

```
SPARAGNE_TRUSTED_PROXIES=192.168.1.10
```

Then `systemctl daemon-reload && systemctl restart sparagne-server`; the
`listening` line of the log (§7) shows `trust_proxy=192.168.1.10`. The
proxy forwards to `http://<server>:3000`: that stretch is plain HTTP, so
it belongs on a network you trust.

**Local network only, no domain.** Caddy on the same machine also issues a
certificate for an IP address, signed by its own internal CA:

```
https://192.168.178.81 {
	reverse_proxy 127.0.0.1:3000
}
```

The root of that CA (with the Debian package:
`/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt`) has to
be trusted on every Mac that syncs: `sudo security add-trusted-cert -d -r
trustRoot -k /Library/Keychains/System.keychain root.crt`. The app's URL is
then `https://192.168.178.81`. The rest of this page applies unchanged;
once there is a domain, only the Caddyfile's first line changes.

## 4. Backup

`backup.sh` (`server/deploy/`, and in the release archive) takes an online
backup (no downtime) of `vaults.sqlite` and `server.sqlite` with `sqlite3
<db> ".backup '<dest>'"`, checks the dump's integrity with `PRAGMA
integrity_check`, and applies a retention in days.

- **Docker Compose**: the script and `sqlite3` are already in the image
  (`server/Dockerfile`); `compose.yml` mounts `./backups` on the host at
  `/backups` in the container. From `server/deploy/`:

  ```sh
  docker compose exec sparagne backup.sh
  ```

  The dump appears directly in `server/deploy/backups/<timestamp>/` on the
  host, and dumps older than `SPARAGNE_BACKUP_RETENTION_DAYS` in `.env` (30
  days if unset) are deleted. For another retention once: `docker compose
  exec sparagne env RETENTION_DAYS=60 backup.sh`.

  If it answers `Permission denied`, Docker created `./backups` as root's:
  `docker compose exec -u root sparagne chown sparagne /backups` hands it to
  the image's user, once. The daily backup below does so by itself.

- **Without Docker** (it needs the `sqlite3` command):

  ```sh
  DATA_DIR=/var/lib/sparagne BACKUP_DIR=/var/backups/sparagne \
      backup.sh
  ```

**Every day, by itself:**

- **Docker Compose**: the `backup` service, which runs the same `backup.sh`
  from the same image. It is on when `.env` has these lines, as
  `.env.example` does (only the first is required):

  ```sh
  COMPOSE_PROFILES=backup
  SPARAGNE_BACKUP_TIME=03:30          # HH:MM, UTC
  SPARAGNE_BACKUP_RETENTION_DAYS=30   # days a backup is kept, 0 for ever
  ```

  An `.env` older than the service does not have them: add them, then
  `docker compose up -d`. The first backup is taken at once, as whenever the
  service starts and the last day has none; `docker compose logs backup`
  shows it and the time of the next. If a backup fails, `docker compose ps`
  shows the service as `unhealthy` until one succeeds. To turn it off,
  `docker compose rm -sf backup`, then remove the `COMPOSE_PROFILES` line.
- **Without Docker**: `install.sh` sets up a systemd timer (03:30, kept 30
  days; §3.3). Installed by hand, schedule the command above with cron or a
  systemd timer, whichever the platform has.

`./backups` is on the same disk as the databases: copy it to another
machine too.

## 5. Restore

1. Stop the server (`docker compose stop`, or `systemctl stop
   sparagne-server` without Docker): the two SQLite files must not be
   touched while the process writes.
2. Copy `vaults.sqlite` and `server.sqlite` from the chosen backup over the
   files in `SPARAGNE_DATA_DIR` (also remove any `-wal`/`-shm` left over
   from the old files, so SQLite starts from a clean state).
3. Start the server again.

With Docker Compose, from `server/deploy/`, with a directory of `./backups`
as the backup:

```sh
B=20261227T033000Z
docker compose stop
docker compose run --rm --no-deps --entrypoint sh sparagne -c \
    "rm -f /data/*.sqlite-wal /data/*.sqlite-shm && cp /backups/$B/*.sqlite /data/"
docker compose up -d
```

A `.backup` dump is a complete, consistent SQLite file: it needs no replay
or manual migration, only the normal start (§6).

## 6. Upgrading

1. Back up (§4), then:
   - Compose: in `.env` set `SPARAGNE_VERSION` to the new release (after
     verifying it, §3.2), then `docker compose pull sparagne && docker
     compose up -d sparagne` (Caddy stays as it is). From an install that
     built the image from the sources, before 2.0.0: also update
     `compose.yml` and add `SPARAGNE_VERSION` to `.env` (`.env.example`).
     When `compose.yml` itself changes, see also §8.6.
   - Compose from the sources: `git pull`, then `docker compose -f
     compose.yml -f compose.build.yml up -d --build sparagne`.
   - Without Docker: `sh /root/update.sh` (§3.3), which takes this backup
     itself. By hand: download and verify the new release's archive,
     `install -m 755 sparagne-server /usr/local/bin/sparagne-server`,
     `systemctl restart sparagne-server`.
2. The schema of `vaults.sqlite` **upgrades itself at start**: `Core::open`
   (`core/src/store.rs`) reads `PRAGMA user_version`, applies the missing
   migration when the version on disk is older than the code's, and updates
   `user_version` accordingly, in the same opening of the connection. There
   is no separate migration command to run: starting the new binary on the
   existing files is enough. If the `user_version` on disk were newer than
   the one the binary knows (an upgrade, then a downgrade), opening fails
   with an explicit error instead of corrupting the data: in that case put
   back an up-to-date binary or restore an earlier backup.
3. Back up (§4) before any major upgrade regardless.
4. Read the notes of every version in between (§8): some fix the order in
   which the server and the apps are upgraded, and going back from a new
   schema is a restore.

## 7. Logs and health check

- Structured logs on stdout through `tracing`, controlled by `RUST_LOG`
  (`docker compose logs -f sparagne`, or `journalctl -u sparagne-server -f`
  without Docker).
- `GET /health` answers `{"status":"ok"}` without authentication: it is
  also the Docker image's `HEALTHCHECK` (`docker ps` shows `healthy`).
- At start, the `listening` line reports the effective configuration,
  limits and `trust_proxy` included (`none`, `any` or the list of
  `SPARAGNE_TRUSTED_PROXIES`): that is where to check that the proxy is
  seen the way it should be.

## 8. Upgrade notes by version

What each version asks for beyond the steps of §6, oldest first.

### 8.1 Moving to schema v3

The 2026-09-23 version takes the core's schema to version 3 (vault names
become labels and may repeat) and adds password changes, leaving a vault
and the login limits' `429` to the API (§2.1). The order matters:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker.
2. **Every app first, then the server.** Upgrade the app on every Mac that
   syncs, and only then the server (§6). The other way round, an old app
   that pulls two vaults with the same name (the new server accepts them)
   diverges from the server.
3. **Going back is a restore.** A v3 database does not open with a binary
   or an app of the previous version (opening fails, §6 point 2): going
   back means putting the old binary back **and** restoring (§5) the backup
   of point 1, losing what reached the server in the meantime. The same
   holds for the local database of an app already upgraded.

### 8.2 Moving to schema v4 (person and owner)

The 2026-10-08 version takes the core's schema to version 4: a transaction
has a **person** distinct from its author (`transactions.person`) and a
recurring template has an **owner** (`recurring_templates.owner`). Existing
rows fill themselves in with their author. The server also refuses, command
by command, a command naming as person or owner someone who is not a member
of the vault (`not_a_member`). The order matters, and it is **the reverse
of §8.1**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker.
2. **The server first, then the apps.** An old server, answering a pull,
   re-serializes the commands and **silently drops** the new fields: the
   person and the owner vanish from the log the other Macs download. It also
   refuses an edit that changes only the person (to it, an empty patch).
3. **Then every app, right away.** An old app does not know the new fields:
   it does not show them and, downloading them, loses them. Upgrade every
   Mac that syncs as soon as the server is up.
4. **Nobody records "on behalf of" until every Mac is upgraded.** While an
   old one remains, a person other than the author, or an owner chosen
   there, does not reach that Mac, and there the row shows as the author's.
5. **Going back is a restore.** A v4 database does not open with a binary
   or an app of the previous version (§6 point 2): going back means putting
   the old binary back **and** restoring (§5) the backup of point 1, losing
   what reached the server in the meantime. The same holds for the local
   database of an app already upgraded.

### 8.3 Moving to schema v5 (allocation plan)

This version takes the core's schema to version 5: two new tables,
`allocation_plans` (a vault's plan) and `allocation_runs` (the periods
decided, one row per plan and period), and five new command kinds in the
log: `create_allocation_plan`, `update_allocation_plan`,
`execute_allocation`, `skip_allocation` and `reopen_allocation`. The order
matters, and it is **the same as §8.2**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker.
2. **The server first, then the apps.** An old server refuses with `400`
   the whole push of an app that carries a command kind it does not know,
   so that Mac stops syncing altogether until the server is upgraded. The
   other way round is worse: an old app cannot pull a vault whose log holds
   one of these commands.
3. **Then every app, right away.** Upgrade every Mac that syncs as soon as
   the server is up.
4. **Nobody creates a plan until every Mac of the vault runs the new app.**
   Once the plan is in the log, an app of the previous version stops pulling
   that vault.
5. **Going back is a restore.** A v5 database does not open with a binary
   or an app of the previous version (§6 point 2): going back means putting
   the old binary back **and** restoring (§5) the backup of point 1, losing
   what reached the server in the meantime. The same holds for the local
   database of an app already upgraded.

### 8.4 Moving to schema v6 (loans)

This version takes the core's schema to version 6: two new tables, `loans`
(a vault's loans and mortgages) and `loan_events` (their rate changes and
early repayments), and seven new command kinds in the log: `create_loan`,
`update_loan`, `set_loan_recurring`, `archive_loan`, `restore_loan`,
`add_loan_event` and `remove_loan_event`. It also adds an optional field,
`amount`, to the existing `execute_recurring` command: the installment of a
linked loan, which the app reads from the schedule. Two hazards come
together: the **new kinds** (as in §8.3) and the **new field** (as in
§8.2). The order matters, and it is **the same as §8.2 and §8.3**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker.
2. **The server first, then the apps.** An old server refuses with `400`
   the whole push of an app that carries a command kind it does not know,
   so that Mac stops syncing altogether until the server is upgraded. It
   also **silently drops** `amount` when it re-serializes a command: the
   other Macs download an installment recorded at the template's amount.
3. **Then every app, right away.** An old app cannot pull a vault whose log
   holds one of the new kinds, and it records a linked installment at the
   template's amount instead of the schedule's, so its projection diverges
   from the others'. Upgrade every Mac that syncs as soon as the server is
   up.
4. **Nobody creates a loan, nor records an installment of a linked
   template, until every Mac of the vault runs the new app.** Once a loan
   is in the log, an app of the previous version stops pulling that vault;
   and an installment recorded with `amount` is wrong on any Mac that
   ignores the field.
5. **Going back is a restore.** A v6 database does not open with a binary
   or an app of the previous version (§6 point 2): going back means putting
   the old binary back **and** restoring (§5) the backup of point 1, losing
   what reached the server in the meantime. The same holds for the local
   database of an app already upgraded.

### 8.5 Moving to schema v7 (homes, owners, loan payers, recurring refunds and transfers)

This version takes the core's schema to version 7: a new table `assets`
(the homes), `loan_payers` (the templates that pay a loan, each with its
part), two new columns of `loans` (`asset_id`, `owners`), a new column of
`recurring_templates` (`to_wallet_id`, the destination of a transfer), and
**seven new command kinds** in the log: `create_asset`, `update_asset`,
`archive_asset`, `restore_asset`, `set_loan_asset`, `set_loan_owners` and
`set_loan_payers`. Two existing commands also take a wider value:
`create_recurring` and `update_recurring` accept the refund and transfer
kinds, and `to_wallet_id`. The migration has one data step: the template a
loan was linked to (`loans.recurring_id`, which is dropped) becomes its one
payer, taking every installment, so the real mortgage's link survives as a
single payer. The order matters, and it is **the same as §8.2 to §8.4**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker, and/or a snapshot of the container.
2. **The server first, then the apps.** An old server refuses with `400`
   the whole push of an app that carries a command kind it does not know
   (naming it: `unknown variant set_loan_payers`), so that Mac stops
   syncing altogether until the server is upgraded; the push stays in its
   outbox and goes through once the server is new. For the widened values
   it is loud too: the old engine refuses a refund or transfer template
   command one by one (`rejected`, shown in the refused changes). A kind
   change («Cambia in…») to a refund or a transfer is then **half applied**:
   its batch archives the template and creates the copy, and the old server
   applies the archive and refuses the copy. To recover, restore the
   archived template («Ripristina» in Ricorrenze) and change its kind again
   once the server is new. Nothing is dropped silently. The release is one: tag it on the
   merged master, let `release.yml` build the server image, upgrade the
   server (§6; without Docker, `pct exec 114 -- /root/update.sh <version>`
   or `sh /root/update.sh <version>` on the machine) and check
   `/health` behind the proxy before touching any Mac.
3. **Then every Mac, right away.** An old app cannot pull a vault whose log
   holds one of the new kinds: it stops with `malformed pull response:
   unknown variant …` until it is upgraded. A refund or transfer template
   in the log stops it with a sync divergence instead (`create_recurring …
   no longer applies`). Both are loud, and the app's own data stays as it
   was. But an old app can still **push** while it cannot pull, and the new
   server applies what it sends: a loan write on it brings the linked
   template back to the whole installment, over a payer's part, until that
   Mac is upgraded. **Never open a version 7 app on a Mac that holds the real vault
   before the server is on version 7**: the local migration of the app's own
   database is irreversible, and that Mac would push commands the old server
   refuses.
4. **Nobody creates a home, sets owners or payers, or creates a refund or a
   transfer template (by hand or with «Cambia in…») until every Mac of the
   vault runs the new app.** Until
   then, work as before: a loan already linked to a template keeps working
   on every version of the app that ran before this one.
5. **Going back is a restore.** A v7 database does not open with a binary
   or an app of the previous version (§6 point 2): going back means putting
   the old binary back **and** restoring (§5) the backup of point 1, losing
   what reached the server in the meantime. The same holds for the local
   database of an app already upgraded, which must be restored from its own
   backup (File › Export, or the copy of the vault made before).
6. **After the upgrade**, on the Mac that holds the real vault, open the
   mortgage and check «Chi paga le rate»: the template that was linked is
   the one payer, taking the whole installment. To split it between two
   templates (a fixed part and the rest), set the second payer there; the
   templates' amounts then follow their parts. The loans that existed
   before have no owner set: they show as the creator's, «da confermare»,
   until someone sets them or puts them on a home.

### 8.6 The Compose files: the domain from `.env`, the daily backup

For a Compose install whose `server/deploy/` predates these two changes; the
schema is not involved, and nothing changes until the files are replaced.

1. **The domain.** It used to be written in `Caddyfile` by hand, and nothing
   read `DOMAIN` in `.env`. Now `compose.yml` hands `DOMAIN` to Caddy and
   refuses to run without it. Before replacing the files, check that
   `DOMAIN` in `.env` is the real domain and not still
   `sparagne.example.com`. A `Caddyfile` with changes of its own can stay as
   it is: the domain written in it keeps working.
2. **Run `docker compose up -d` once without a service name**, so Caddy is
   recreated with the new file and variable. The certificate is kept.
3. **The daily backup** is off until `.env` has `COMPOSE_PROFILES=backup`
   (§4). A cron job that runs `docker compose exec sparagne backup.sh` keeps
   working and is no longer needed with the service on.
4. **Retention.** `backup.sh` run in the `sparagne` container keeps 30 days
   unless told otherwise, where it kept 14: set
   `SPARAGNE_BACKUP_RETENTION_DAYS=14` in `.env` to go back.

### 8.7 Moving to schema v8 (restoring a deleted row, undoing a new loan or home)

Coming from v7, do this one and §8.9 **as a single upgrade**: the version to
install is the one with schema v10, and the order below is the same for both.

This version takes the core's schema to version 8. No table changes: what is
new is **four command kinds** in the log: `restore_transaction`, which brings
a deleted row back as the same row, with its links to the recurring period, the
loan and the statement line; and `delete_loan`, `delete_asset` and
`clear_loan_owners`, with which ⌘Z takes back a new loan, a new home and a
loan's first owners. The version moves so that a binary or an app that does not
know the kinds refuses the file instead of failing on its log later.
The order matters, and it is **the same as §8.2 to §8.5**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker, and/or a snapshot of the container.
2. **The server first, then the apps.** An old server refuses with `400` the
   whole push that carries one of them (`unknown variant restore_transaction`):
   that Mac stops pushing until the server is upgraded, its changes waiting
   in the outbox, and nothing is lost. The new server takes everything an old
   app sends, so it can go first safely; until somebody uses one, an
   old app pulls from it as before.
3. **Then every Mac, right away.** An old app cannot pull a vault whose log
   holds one of them: it stops with `malformed pull response: unknown variant …`
   and asks to be updated, its own data as it was, until it is upgraded.
   Nothing diverges silently.
4. **Nobody restores a deleted row until every Mac of the vault runs the new
   app**: neither with Restore in a deleted row's menu, nor with ⌘Z once the
   delete's toast is gone (⌘Z while the toast is up writes nothing), nor with
   ⇧⌘Z on a row just added. The same goes for ⌘Z on a new loan, a
   new home or a loan's first owners, and for ⇧⌘Z on an early repayment
   recorded with its expense.
5. **Going back is a restore.** A v8 database does not open with a binary or
   an app of the previous version (§6 point 2): going back means putting the
   old binary back **and** restoring (§5) the backup of point 1, losing what
   reached the server in the meantime. The same holds for the local database
   of an app already upgraded.

Rows restored by an earlier version stay as they are: copies under a new id,
beside the deleted row they came from. Do not restore that one as well, or the
movement counts twice; to have the original back with its links, delete the
copy first.

### 8.8 Invites to a vault

The vaults and their schema are not involved. `server.sqlite` goes to
version 2 by itself at start: one new table, `vault_invites`.

1. **Registration closed is a little less closed.** After the upgrade
   whoever owns a vault can let a new person in with an invite, account
   included. To keep it as it was, set `SPARAGNE_INVITE_REGISTRATION=false`
   **before** starting the new version. A `compose.yml` from before this
   version does not hand the variable to the container: replace it too.
2. **Server and apps in any order.** An app older than the server has no
   invites and shares by username as before. An app newer than the server
   says, in the Share sheet, that the server does not support them yet.
3. **Going back needs no restore**: an older binary opens the new
   `server.sqlite` and ignores the table. The links sent meanwhile stop
   working, until the new version is back.

### 8.9 Moving to schema v10 (investments, their purchases and savings plans)

This version takes the core's schema to version 10, in two steps that a
database takes by itself the first time it is opened, from v7, v8 or v9:

- v9: two new tables, `holdings` and `holding_prices`, empty at first, and
  **seven command kinds** in the log: `create_holding`, `update_holding`,
  `archive_holding`, `restore_holding`, `delete_holding`, `set_holding_price`
  and `remove_holding_price`;
- v10: two more, `holding_operations` and `holding_skips`, a `plan` column on
  `holdings`, and **seven more kinds**: `add_holding_operation`,
  `update_holding_operation`, `remove_holding_operation`,
  `restore_holding_operation`, `set_holding_plan`, `skip_holding_installment`
  and `reopen_holding_installment`. An investment made on a v9 database keeps
  its quantity and what was paid: they count as held before its first purchase.

**From v7 it is one upgrade, not three.** v8 and v9 were never released on
their own. Install this version directly: it goes through all of them at once,
and what §8.7 says of its four kinds holds from the same moment. A v9 database
of a test build follows the same order, for its server and every Mac. The order
is **the same as §8.2 to §8.7**:

1. **Back up the server** (§4): `docker compose exec sparagne backup.sh`,
   or `backup.sh` without Docker, and/or a snapshot of the container.
2. **The server first, then the apps.** An old server refuses with `400` the
   whole push that carries one of the new kinds (`unknown variant
   create_holding`): that Mac stops pushing until the server is upgraded, its
   changes waiting in the outbox, and nothing is lost. The new server takes
   everything an old app sends.
3. **Then every Mac, right away.** An old app cannot pull a vault whose log
   holds one of them: it stops with `malformed pull response: unknown variant …`
   and asks to be updated, its own data as it was, until it is upgraded.
4. **Nobody adds an investment until every Mac of the vault runs the new
   app**, nor does what §8.7 point 4 lists when coming from v7. Until the first
   investment there is nothing whose price would be written either.
5. **Going back is a restore.** A v10 database does not open with a binary or
   an app of the previous version (§6 point 2): going back means putting the
   old binary back **and** restoring (§5) the backup of point 1, losing what
   reached the server in the meantime. The same holds for the local database
   of an app already upgraded.

The server asks nobody for prices: each app does, straight from CoinGecko
(`api.coingecko.com`) for the coins and from Yahoo Finance
(`query1.finance.yahoo.com`) for ETFs and shares, over HTTPS, and the price
travels in the log like any other change. To confirm the installments of a
savings plan, the app asks the same two for the closes of those days. A network
that filters outgoing traffic has to let the Macs reach them, or prices are
typed by hand. Settings › General › Investments turns both requests off on that
Mac, until somebody presses a button that asks.
