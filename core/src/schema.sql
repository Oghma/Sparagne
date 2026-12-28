-- Sparagne v2 core schema, version 8 (`store.rs` migrates older files).
-- UUIDs are 16-byte BLOBs (v7 for entities, v5-derived for entities created
-- inside a command). Timestamps are unix seconds (UTC); `occurred_offset` keeps
-- the user's UTC offset in seconds.

CREATE TABLE vaults (
    id            BLOB PRIMARY KEY,
    name          TEXT NOT NULL,
    currency      TEXT NOT NULL,
    owner_user_id TEXT NOT NULL,
    created_at    INTEGER NOT NULL
);
-- No index on the name: vault names are labels and may repeat, even for the
-- same owner.

CREATE TABLE wallets (
    id         BLOB PRIMARY KEY,
    vault_id   BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    name       TEXT NOT NULL,
    balance    INTEGER NOT NULL DEFAULT 0,
    archived   INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX ux_wallets_vault_name ON wallets(vault_id, lower(name));

CREATE TABLE flows (
    id             BLOB PRIMARY KEY,
    vault_id       BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    name           TEXT NOT NULL,
    system_kind    TEXT,                 -- 'unallocated' or NULL
    balance        INTEGER NOT NULL DEFAULT 0,
    cap            INTEGER,              -- NULL = unlimited
    income_total   INTEGER,              -- non-NULL only for income-capped flows
    allow_negative INTEGER NOT NULL DEFAULT 0,
    archived       INTEGER NOT NULL DEFAULT 0,
    created_at     INTEGER NOT NULL
);
CREATE UNIQUE INDEX ux_flows_vault_name ON flows(vault_id, lower(name));

CREATE TABLE categories (
    id        BLOB PRIMARY KEY,
    vault_id  BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    name      TEXT NOT NULL,
    name_norm TEXT NOT NULL,
    is_system INTEGER NOT NULL DEFAULT 0,
    archived  INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX ux_categories_vault_norm ON categories(vault_id, name_norm);

CREATE TABLE category_aliases (
    id          BLOB PRIMARY KEY,
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    category_id BLOB NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    alias       TEXT NOT NULL,
    alias_norm  TEXT NOT NULL
);
CREATE UNIQUE INDEX ux_aliases_vault_norm ON category_aliases(vault_id, alias_norm);

CREATE TABLE transactions (
    id              BLOB PRIMARY KEY,
    vault_id        BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    kind            TEXT NOT NULL,       -- income|expense|refund|transfer_wallet|transfer_flow
    occurred_at     INTEGER NOT NULL,    -- unix seconds UTC
    occurred_offset INTEGER NOT NULL,    -- seconds east of UTC
    amount          INTEGER NOT NULL,    -- absolute value; sign lives in legs
    category_id     BLOB NOT NULL REFERENCES categories(id),
    note            TEXT,
    created_by      TEXT NOT NULL,       -- author of the command: who recorded it
    voided_at       INTEGER,
    voided_by       TEXT,
    command_id      BLOB NOT NULL,
    -- Who the row is for: the person the command names, else its author. Last
    -- and with a default because version 4 added it with ALTER TABLE.
    person          TEXT NOT NULL DEFAULT ''
);
CREATE INDEX ix_transactions_vault_time ON transactions(vault_id, occurred_at DESC, id DESC);
-- The transactions a command wrote: how an allocation run finds its transfers.
CREATE INDEX ix_transactions_command ON transactions(command_id);

CREATE TABLE legs (
    transaction_id BLOB NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    ordinal        INTEGER NOT NULL,
    target_kind    TEXT NOT NULL,        -- wallet|flow
    target_id      BLOB NOT NULL,
    amount         INTEGER NOT NULL,     -- signed
    PRIMARY KEY (transaction_id, ordinal)
);
CREATE INDEX ix_legs_target ON legs(target_kind, target_id);

-- The log. Truth for the vault; everything above is a projection of it.
CREATE TABLE commands (
    id          BLOB PRIMARY KEY,        -- client-generated, doubles as idempotency key
    vault_id    BLOB NOT NULL,
    seq         INTEGER NOT NULL,        -- total order inside the vault
    author      TEXT NOT NULL,
    kind        TEXT NOT NULL,
    payload     TEXT NOT NULL,           -- JSON of the command
    occurred_at INTEGER,                 -- for transaction commands
    created_at  INTEGER NOT NULL,
    status      TEXT NOT NULL,           -- applied|rejected
    rejection   TEXT,                    -- '<code>: <message>' for rejected rows, or a JSON
                                         -- {code, message, detail} when the refusal named someone
    result_id   BLOB,                    -- id of the entity the command created
    server_seq  INTEGER                  -- seq the server gave it; NULL = outbox
);
CREATE UNIQUE INDEX ux_commands_vault_seq ON commands(vault_id, seq);
-- NULLs are distinct in SQLite, so the outbox is free to hold many rows.
CREATE UNIQUE INDEX ux_commands_vault_server_seq ON commands(vault_id, server_seq);

-- Recurring templates. Never materialized automatically: the app lists the
-- due periods and the user executes or skips each one with a command.
CREATE TABLE recurring_templates (
    id          BLOB PRIMARY KEY,
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,       -- income|expense|refund|transfer_wallet
    amount      INTEGER NOT NULL,    -- absolute, > 0
    wallet_id   BLOB,                -- NULL = the only active wallet at execution time
    flow_id     BLOB,                -- NULL = Unallocated
    category    TEXT,                -- free text, resolved at execution time
    note        TEXT,
    schedule    TEXT NOT NULL,       -- JSON of Schedule
    enabled     INTEGER NOT NULL DEFAULT 1,
    archived_at INTEGER,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    -- Whose template it is: the owner the commands name, else the creator.
    -- Last and with a default because version 4 added it with ALTER TABLE.
    owner       TEXT NOT NULL DEFAULT '',
    to_wallet_id BLOB                -- the destination; non-NULL only when kind = transfer_wallet
);
CREATE INDEX ix_recurring_vault ON recurring_templates(vault_id);

-- One row per period the user has decided on; its absence is what makes a
-- period pending.
CREATE TABLE recurring_runs (
    recurring_id   BLOB NOT NULL REFERENCES recurring_templates(id) ON DELETE CASCADE,
    period_date    TEXT NOT NULL,    -- ISO yyyy-mm-dd
    outcome        TEXT NOT NULL,    -- executed|skipped
    transaction_id BLOB,             -- non-NULL only when executed
    command_id     BLOB NOT NULL,
    created_at     INTEGER NOT NULL,
    PRIMARY KEY (recurring_id, period_date)
);

-- The vault's allocation plan: envelope lines shared out of Unallocated once
-- per period of the schedule. Nothing runs by itself: the app shows the period
-- due and the user executes or skips it with a command. At most one per vault.
CREATE TABLE allocation_plans (
    id         BLOB PRIMARY KEY,         -- the CreateAllocationPlan command id
    vault_id   BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    schedule   TEXT NOT NULL,            -- JSON of Schedule
    lines      TEXT NOT NULL,            -- JSON array of AllocationLine, by priority
    enabled    INTEGER NOT NULL DEFAULT 1,
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX ux_allocation_plans_vault ON allocation_plans(vault_id);

-- One row per period of the plan the user has decided on. The transfers of an
-- executed period are the transactions whose command_id is the run's.
CREATE TABLE allocation_runs (
    plan_id     BLOB NOT NULL REFERENCES allocation_plans(id) ON DELETE CASCADE,
    period_date TEXT NOT NULL,       -- ISO yyyy-mm-dd
    outcome     TEXT NOT NULL,       -- executed|skipped
    total       INTEGER NOT NULL,    -- what the moves were worked out on; 0 when skipped
    command_id  BLOB NOT NULL,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    PRIMARY KEY (plan_id, period_date)
);

-- Homes (and, later, other assets) the vault's people own. The value is the
-- deed price the user typed, never a market value.
CREATE TABLE assets (
    id          BLOB PRIMARY KEY,     -- the CreateAsset command id
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,        -- home
    name        TEXT NOT NULL,
    note        TEXT,
    value       INTEGER NOT NULL,     -- deed price, minor units, > 0
    acquired_on TEXT NOT NULL,        -- deed date, ISO yyyy-mm-dd
    owners      TEXT NOT NULL,        -- JSON array of OwnerShare, never empty
    archived_at INTEGER,
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL
);
CREATE INDEX ix_assets_vault ON assets(vault_id);

-- Loans and mortgages: what the commands said, the terms as columns. The
-- schedule is never stored: every read works it out again (`loan::math`).
-- Who records the installments is in `loan_payers`.
CREATE TABLE loans (
    id              BLOB PRIMARY KEY,     -- the CreateLoan command id
    vault_id        BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    note            TEXT,
    principal       INTEGER NOT NULL,     -- minor units, > 0
    annual_rate_ppm INTEGER NOT NULL,     -- TAN, millionths
    months          INTEGER NOT NULL,     -- monthly installments
    first_due       TEXT NOT NULL,        -- ISO yyyy-mm-dd
    installment     TEXT NOT NULL,        -- JSON of LoanInstallment
    upfront_fees    INTEGER NOT NULL DEFAULT 0,
    installment_fee INTEGER NOT NULL DEFAULT 0,
    archived_at     INTEGER,
    created_by      TEXT NOT NULL,
    created_at      INTEGER NOT NULL,
    -- Last because version 7 added them with ALTER TABLE.
    asset_id        BLOB REFERENCES assets(id) ON DELETE SET NULL,
    owners          TEXT                  -- JSON array of OwnerShare; NULL = the author at 100%
);
CREATE INDEX ix_loans_vault ON loans(vault_id);

-- The expense templates that record a loan's installments, each with its
-- part of every installment: a share in basis points, a fixed amount, or
-- the rest (both NULL). A template pays at most one loan.
CREATE TABLE loan_payers (
    loan_id      BLOB NOT NULL REFERENCES loans(id) ON DELETE CASCADE,
    ordinal      INTEGER NOT NULL,        -- order in the command: fixed parts are taken in it
    recurring_id BLOB NOT NULL,           -- an expense template of the vault
    share_bp     INTEGER,                 -- basis points; NULL unless a share
    fixed_amount INTEGER,                 -- minor units; NULL unless a fixed part
    PRIMARY KEY (loan_id, ordinal),
    CHECK (share_bp IS NULL OR fixed_amount IS NULL)
);
CREATE UNIQUE INDEX ux_loan_payers_recurring ON loan_payers(recurring_id);

-- A loan's rate changes and early repayments, one row per AddLoanEvent.
CREATE TABLE loan_events (
    id         BLOB PRIMARY KEY,          -- the AddLoanEvent command id
    loan_id    BLOB NOT NULL REFERENCES loans(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,             -- ISO yyyy-mm-dd
    kind       TEXT NOT NULL,             -- rate_change|prepayment
    payload    TEXT NOT NULL,             -- JSON of LoanEvent
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX ix_loan_events_loan ON loan_events(loan_id);

-- Investments: ETFs, crypto and other securities, apart from the ledger.
CREATE TABLE holdings (
    id          BLOB PRIMARY KEY,     -- the CreateHolding command id
    vault_id    BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
    details     TEXT NOT NULL,        -- JSON of HoldingDetails, with the quantity before the operations
    name        TEXT NOT NULL,        -- the details' name, to sort by
    owners      TEXT NOT NULL,        -- JSON of [{person, share_bp}], summing to 10.000
    archived_at INTEGER,
    deleted_at  INTEGER,              -- deleted: not shown, RestoreHolding brings it back
    created_by  TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    plan        TEXT                  -- JSON of HoldingPlan, the savings plan; NULL = none
);
CREATE INDEX ix_holdings_vault ON holdings(vault_id);

-- What one unit of a holding cost, at most one price a day; the latest day's
-- is the one that counts, the others are its history.
CREATE TABLE holding_prices (
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,         -- ISO yyyy-mm-dd
    price      TEXT NOT NULL,         -- exact decimal, euro
    value      INTEGER NOT NULL,      -- the quantity held then at that price, minor units
    source     TEXT NOT NULL,         -- manual|price_service
    PRIMARY KEY (holding_id, date)
);

-- The purchases and sales of a holding; what they make of it is worked out at
-- every read.
CREATE TABLE holding_operations (
    id         BLOB PRIMARY KEY,      -- the AddHoldingOperation command id
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    operation  TEXT NOT NULL,         -- JSON of HoldingOperation
    plan_date  TEXT,                  -- ISO yyyy-mm-dd: the due date of the installment it is
    deleted_at INTEGER,               -- removed: RestoreHoldingOperation brings it back
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX ix_holding_operations_holding ON holding_operations(holding_id);

-- The savings plan's installments nothing was bought for.
CREATE TABLE holding_skips (
    holding_id BLOB NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    date       TEXT NOT NULL,         -- ISO yyyy-mm-dd, the due date
    PRIMARY KEY (holding_id, date)
);
