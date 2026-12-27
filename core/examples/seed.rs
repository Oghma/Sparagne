//! Development fixture: a year of a two-person household, so the app has
//! something to show while it is being designed or tried out.
//!
//! ```text
//! cargo run -p sparagne_core --example seed -- <db path> [--replace]
//! ```
//!
//! The year is the twelve months that end with the current one, up to now,
//! so the app opens on a month with rows in it whenever the file is written.
//! The vault starts the way the app makes one, with the Italian categories
//! and aliases of `apple/Sparagne/Sparagne/Model/DefaultCategories.swift`,
//! then holds two wallets, five envelopes (two of them capped), salaries, a
//! household's expenses, transfers between wallets and between envelopes,
//! refunds, rows without a category, a voided row and seven recurring
//! templates: the mortgage's two parts have this month's payment still due,
//! a monthly refund and a monthly transfer between wallets are templates too,
//! and the gym was cancelled half way. Three loans sit in the Patrimonio tab:
//! the variable-rate mortgage on «Casa», a home owned half by matteo and half
//! by elisa, paid by two templates (matteo's a fixed 790,00 on the 16th,
//! elisa's the rest on the 5th); a car loan with an early repayment, owned
//! by elisa and paid by one template; and an archived kitchen loan.
//!
//! For the last five months the household shares its money out with an
//! allocation plan: the incomes land in Unallocated and, on the 2nd of every
//! month, the house gets a fixed share, savings, the holiday fund and the cash
//! envelope a percent each, and the fun envelope is topped up to its cap. The
//! periods were executed with what the preview gave, except one, skipped and
//! shared out by hand, and this month's is still due.
//!
//! Who a row is for is not always who recorded it: matteo records a few of
//! elisa's expenses for her, the gym is elisa's although matteo set it up,
//! and matteo's part of the mortgage stays his in the months elisa records it.
//!
//! It writes real commands through the real core, so the log and the
//! projection are exactly what the app would have produced. `--replace` is
//! required to overwrite an existing database, and it deletes it outright.
//!
//! The rows are signed by two people, matteo and elisa, which a server would
//! refuse from one account: open the file with the app's `-SparagneDatabase`
//! launch option, which never syncs.
//!
//! `core/tests/seed.rs` runs it too, so it keeps working.

// A fixture may panic on anything: there is no caller to report to.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use jiff::civil::Date;
use jiff::tz::TimeZone;
use jiff::{Timestamp, ToSpan};
use sparagne_core::{
    AllocationLine, AllocationMove, AllocationRule, AssetKind, Command, CommandEnvelope, Core,
    Currency, Entry, FlowMode, Frequency, OffsetDateTime, OwnerShare, RecurringPatch, Schedule,
    TransactionKind,
    loan::{LoanEvent, LoanInstallment, LoanPayer, LoanTerms, PayerPart, PrepaymentMode},
};
use uuid::Uuid;

#[path = "../tests/common/rng.rs"]
#[allow(dead_code)]
mod rng;

use rng::Gen;

/// The list a vault made by the app in Italian starts with. A copy: the core
/// knows nothing of the app's list, and this file only has to look like it.
const CATEGORIES: [(&str, &[&str]); 16] = [
    ("Spesa", &["supermercato", "alimentari"]),
    ("Casa", &["affitto", "mutuo"]),
    ("Bollette", &["luce", "gas", "internet"]),
    ("Trasporti", &["benzina", "treno", "auto"]),
    ("Ristoranti", &["bar", "caffè", "pizza"]),
    ("Salute", &["farmacia", "medico"]),
    ("Abbigliamento", &["vestiti", "scarpe"]),
    ("Svago", &["cinema", "hobby"]),
    ("Viaggi", &["vacanze", "hotel"]),
    ("Abbonamenti", &["streaming", "palestra"]),
    ("Istruzione", &["libri", "corsi"]),
    ("Tasse", &["imposte", "multe"]),
    ("Assicurazioni", &[]),
    ("Regali", &["donazioni"]),
    ("Stipendio", &[]),
    ("Interessi", &[]),
];

/// One entry to write: who, when, how much, where from and under what, and
/// for whom when that is not who writes it.
struct Row<'a> {
    who: &'a str,
    person: Option<&'a str>,
    day: Date,
    amount: i64,
    wallet: Uuid,
    flow: Uuid,
    category: Option<&'a str>,
    note: &'a str,
}

struct Seeder {
    core: Core,
    vault: Uuid,
    now: OffsetDateTime,
    /// Amounts that vary from row to row, the same on every run.
    rng: Gen,
}

/// `instant` with the offset the system timezone gives it.
fn in_system_zone(instant: Timestamp) -> OffsetDateTime {
    let offset = TimeZone::system().to_offset(instant);
    OffsetDateTime::from_timestamp(instant, offset.seconds()).unwrap()
}

/// `hour` o'clock on `day` in the system timezone, with the offset of that
/// day (summer time included).
fn at(day: Date, hour: i8) -> OffsetDateTime {
    let local = day.at(hour, 0, 0, 0);
    let instant = TimeZone::system().to_ambiguous_timestamp(local).earlier();
    in_system_zone(instant.unwrap())
}

impl Seeder {
    fn run(&mut self, who: &str, command: Command) -> Uuid {
        self.core
            .execute(CommandEnvelope::new(self.vault, who, command))
            .unwrap_or_else(|e| panic!("{e}"))
            .result_id
            .unwrap_or_default()
    }

    /// Writes `row` as `kind`, unless it lies in the future. Returns the
    /// transaction's id when written.
    fn entry(&mut self, kind: TransactionKind, row: &Row<'_>) -> Option<Uuid> {
        let occurred_at = at(row.day, 10);
        if occurred_at > self.now {
            return None;
        }
        let entry = Entry {
            amount: row.amount,
            wallet_id: Some(row.wallet),
            flow_id: Some(row.flow),
            category: row.category.map(str::to_string),
            note: Some(row.note.to_string()),
            occurred_at,
            person: row.person.map(str::to_string),
        };
        let command = match kind {
            TransactionKind::Income => Command::Income(entry),
            TransactionKind::Refund => Command::Refund(entry),
            _ => Command::Expense(entry),
        };
        Some(self.run(row.who, command))
    }

    fn expense(&mut self, row: &Row<'_>) -> Option<Uuid> {
        self.entry(TransactionKind::Expense, row)
    }

    fn transfer_flow(&mut self, day: Date, amount: i64, from: Uuid, to: Uuid, note: &str) {
        let occurred_at = at(day, 8);
        if occurred_at > self.now {
            return;
        }
        self.run(
            "matteo",
            Command::TransferFlow {
                amount,
                from_flow_id: from,
                to_flow_id: to,
                note: Some(note.to_string()),
                occurred_at,
            },
        );
    }

    /// A monthly expense template from `start`, `row.person`'s when it names
    /// one, else its creator's.
    fn monthly(&mut self, who: &str, row: &Row<'_>, start: Date) -> Uuid {
        self.template(who, TransactionKind::Expense, row, start, None)
    }

    /// A monthly template of `kind` from `start`. A transfer between wallets
    /// goes from `row.wallet` to `to_wallet`, and has no envelope, category or
    /// person.
    fn template(
        &mut self,
        who: &str,
        kind: TransactionKind,
        row: &Row<'_>,
        start: Date,
        to_wallet: Option<Uuid>,
    ) -> Uuid {
        let transfer = to_wallet.is_some();
        self.run(
            who,
            Command::CreateRecurring {
                transaction_kind: kind,
                amount: row.amount,
                wallet_id: Some(row.wallet),
                flow_id: (!transfer).then_some(row.flow),
                category: row.category.map(str::to_string),
                note: Some(row.note.to_string()),
                schedule: Schedule {
                    frequency: Frequency::Monthly {
                        day: u8::try_from(row.day.day()).unwrap(),
                    },
                    interval: 1,
                    start_date: start,
                    end_date: None,
                },
                owner: row.person.map(str::to_string),
                to_wallet_id: to_wallet,
            },
        )
    }

    /// Confirms the period of `template` that falls on `day`, when it has
    /// come, for `owner`: the app always sends the template's owner, whoever
    /// presses the button. `amount` is the part of a loan's installment the
    /// template pays, when it pays one.
    fn execute(&mut self, who: &str, template: Uuid, owner: &str, day: Date, amount: Option<i64>) {
        let occurred_at = at(day, 8);
        if occurred_at > self.now {
            return;
        }
        self.run(
            who,
            Command::ExecuteRecurring {
                recurring_id: template,
                period_date: day,
                occurred_at,
                person: Some(owner.to_string()),
                amount,
            },
        );
    }

    /// The same for a transfer template, which has no person.
    fn execute_transfer(&mut self, who: &str, template: Uuid, day: Date) {
        let occurred_at = at(day, 8);
        if occurred_at > self.now {
            return;
        }
        self.run(
            who,
            Command::ExecuteRecurring {
                recurring_id: template,
                period_date: day,
                occurred_at,
                person: None,
                amount: None,
            },
        );
    }

    /// Shares out the period of `plan` that falls on `day`, when it has come,
    /// the way the app does it: the plan worked out on the incomes since the
    /// last decision, without the lines that get nothing, and a skip when no
    /// line gets anything.
    fn allocate(&mut self, who: &str, plan: Uuid, day: Date) {
        let occurred_at = at(day, 9);
        if occurred_at > self.now {
            return;
        }
        let total = self.core.allocation_base(self.vault).unwrap().total;
        let lines = self
            .core
            .allocation_plan(self.vault)
            .unwrap()
            .unwrap()
            .lines;
        let moves: Vec<AllocationMove> = self
            .core
            .preview_allocation(self.vault, &lines, total)
            .unwrap()
            .lines
            .into_iter()
            .filter(|line| line.amount > 0)
            .map(|line| AllocationMove {
                flow_id: line.flow_id,
                amount: line.amount,
            })
            .collect();
        if moves.is_empty() {
            self.skip_allocation(who, plan, day);
            return;
        }
        self.run(
            who,
            Command::ExecuteAllocation {
                plan_id: plan,
                period_date: day,
                occurred_at,
                total,
                moves,
                note: None,
            },
        );
    }

    /// Skips the period of `plan` that falls on `day`, when it has come.
    fn skip_allocation(&mut self, who: &str, plan: Uuid, day: Date) {
        if at(day, 9) > self.now {
            return;
        }
        self.run(
            who,
            Command::SkipAllocation {
                plan_id: plan,
                period_date: day,
            },
        );
    }
}

/// How many months, the current one included, the allocation plan has run.
const PLAN_MONTHS: u32 = 5;
/// The index of its first month.
const PLAN_FROM: u32 = 12 - PLAN_MONTHS;

/// The wallets and the envelopes.
struct Accounts {
    conto: Uuid,
    contanti: Uuid,
    cash: Uuid,
    casa: Uuid,
    vacanze: Uuid,
    risparmi: Uuid,
    svago: Uuid,
    unallocated: Uuid,
}

impl Accounts {
    /// Where the incomes of `m` go: once the plan runs they wait in
    /// Unallocated for it.
    const fn incomes(&self, m: &Month) -> Uuid {
        if m.planned {
            self.unallocated
        } else {
            self.cash
        }
    }

    /// What pays for the evenings out: the fun envelope, once the plan fills
    /// it.
    const fn fun(&self, m: &Month) -> Uuid {
        if m.planned { self.svago } else { self.cash }
    }
}

/// The recurring templates but the car loan's, which [`seed_car_loan`] makes.
struct Templates {
    mutuo: Uuid,
    mutuo_elisa: Uuid,
    streaming: Uuid,
    palestra: Uuid,
    rimborso: Uuid,
    prelievo: Uuid,
}

/// One of the twelve months.
struct Month {
    /// From 0, the oldest, to 11, the current one.
    index: u32,
    start: Date,
    /// On the calendar, from 1.
    number: u8,
    /// The month the year ends with, still under way.
    current: bool,
    /// The allocation plan runs in it.
    planned: bool,
}

impl Month {
    fn new(first_month: Date, index: u32) -> Self {
        let start = first_month.checked_add(i64::from(index).months()).unwrap();
        Self {
            index,
            start,
            number: start.month().unsigned_abs(),
            current: index == 11,
            planned: index >= PLAN_FROM,
        }
    }

    fn day(&self, n: i8) -> Date {
        self.start.with().day(n).build().unwrap()
    }
}

const fn row<'a>(
    who: &'a str,
    day: Date,
    amount: i64,
    wallet: Uuid,
    flow: Uuid,
    category: Option<&'a str>,
    note: &'a str,
) -> Row<'a> {
    Row {
        who,
        person: None,
        day,
        amount,
        wallet,
        flow,
        category,
        note,
    }
}

fn seed_categories(seed: &mut Seeder) {
    for (name, aliases) in CATEGORIES {
        let category = seed.run("matteo", Command::CreateCategory { name: name.into() });
        for alias in aliases {
            seed.run(
                "matteo",
                Command::AddAlias {
                    category_id: category,
                    alias: (*alias).into(),
                },
            );
        }
    }
}

/// The wallets and the envelopes, opened the day before `first_month`.
fn seed_accounts(seed: &mut Seeder, first_month: Date) -> Accounts {
    let eve = at(first_month.yesterday().unwrap(), 9);
    let wallet = |seed: &mut Seeder, name: &str, opening_balance: i64| {
        seed.run(
            "matteo",
            Command::CreateWallet {
                name: name.into(),
                opening_balance,
                occurred_at: eve,
            },
        )
    };
    let conto = wallet(seed, "Conto", 400_000);
    let contanti = wallet(seed, "Contanti", 12_000);

    let envelope = |seed: &mut Seeder, name: &str, mode: FlowMode, opening_allocation: i64| {
        seed.run(
            "matteo",
            Command::CreateFlow {
                name: name.into(),
                mode,
                allow_negative: true,
                opening_allocation,
                occurred_at: eve,
            },
        )
    };
    let cash = envelope(seed, "Cash", FlowMode::Unlimited, 0);
    let casa = envelope(seed, "Casa", FlowMode::Unlimited, 0);
    // Started with 600.00, so the summer holiday fits whichever month the
    // year begins with.
    let vacanze = envelope(
        seed,
        "Vacanze",
        FlowMode::NetCapped { cap: 300_000 },
        60_000,
    );
    // Only the allocation plan feeds these two.
    let risparmi = envelope(seed, "Risparmi", FlowMode::Unlimited, 0);
    let svago = envelope(seed, "Svago", FlowMode::NetCapped { cap: 20_000 }, 0);
    let unallocated = seed.core.snapshot(seed.vault).unwrap().unallocated_flow_id;

    Accounts {
        conto,
        contanti,
        cash,
        casa,
        vacanze,
        risparmi,
        svago,
        unallocated,
    }
}

fn seed_templates(seed: &mut Seeder, accounts: &Accounts, first_month: Date) -> Templates {
    // The mortgage is paid by two templates, one of each of them: matteo's
    // fixed 790,00 on the 16th, elisa's what is left on the 5th.
    let mutuo = seed.monthly(
        "matteo",
        &row(
            "matteo",
            first_month.with().day(16).build().unwrap(),
            79_000,
            accounts.conto,
            accounts.casa,
            Some("Casa"),
            "mutuo",
        ),
        first_month,
    );
    let mutuo_elisa = seed.monthly(
        "elisa",
        &Row {
            person: Some("elisa"),
            ..row(
                "elisa",
                first_month.with().day(5).build().unwrap(),
                22_020,
                accounts.conto,
                accounts.casa,
                Some("Casa"),
                "mutuo",
            )
        },
        first_month,
    );
    let streaming = seed.monthly(
        "matteo",
        &row(
            "matteo",
            first_month.with().day(12).build().unwrap(),
            1_299,
            accounts.conto,
            accounts.cash,
            Some("Abbonamenti"),
            "Netflix",
        ),
        first_month,
    );
    // matteo set elisa's gym up for her: the template is hers.
    let palestra = seed.monthly(
        "matteo",
        &Row {
            person: Some("elisa"),
            ..row(
                "matteo",
                first_month.with().day(5).build().unwrap(),
                4_500,
                accounts.conto,
                accounts.cash,
                Some("Abbonamenti"),
                "palestra",
            )
        },
        first_month,
    );

    // elisa's employer pays back her train pass every month, and a standing
    // transfer tops the cash wallet up from the account.
    let rimborso = seed.template(
        "elisa",
        TransactionKind::Refund,
        &Row {
            person: Some("elisa"),
            ..row(
                "elisa",
                first_month.with().day(20).build().unwrap(),
                4_000,
                accounts.conto,
                accounts.cash,
                Some("Trasporti"),
                "rimborso abbonamento treno",
            )
        },
        first_month,
        None,
    );
    let prelievo = seed.template(
        "matteo",
        TransactionKind::TransferWallet,
        &row(
            "matteo",
            first_month.with().day(7).build().unwrap(),
            10_000,
            accounts.conto,
            accounts.cash,
            None,
            "prelievo",
        ),
        first_month,
        Some(accounts.contanti),
    );

    Templates {
        mutuo,
        mutuo_elisa,
        streaming,
        palestra,
        rimborso,
        prelievo,
    }
}

/// The allocation plan, from `start`.
fn seed_plan(seed: &mut Seeder, accounts: &Accounts, start: Date) -> Uuid {
    let line = |flow_id, rule| AllocationLine { flow_id, rule };
    let lines = vec![
        line(accounts.casa, AllocationRule::Fixed { amount: 100_000 }),
        line(
            accounts.risparmi,
            AllocationRule::Percent { basis_points: 1000 },
        ),
        line(
            accounts.vacanze,
            AllocationRule::Percent { basis_points: 500 },
        ),
        line(accounts.svago, AllocationRule::FillToCap),
        line(
            accounts.cash,
            AllocationRule::Percent { basis_points: 5000 },
        ),
    ];
    seed.run(
        "matteo",
        Command::CreateAllocationPlan {
            schedule: Schedule {
                frequency: Frequency::Monthly { day: 2 },
                interval: 1,
                start_date: start,
                end_date: None,
            },
            lines,
        },
    )
}

/// Salaries on the first.
fn seed_salaries(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    let salary = 235_000 + seed.rng.range(-2_000, 4_000);
    seed.entry(
        TransactionKind::Income,
        &row(
            "matteo",
            m.day(1),
            salary,
            accounts.conto,
            accounts.incomes(m),
            Some("Stipendio"),
            "stipendio",
        ),
    );
    seed.entry(
        TransactionKind::Income,
        &row(
            "elisa",
            m.day(1),
            172_000,
            accounts.conto,
            accounts.incomes(m),
            Some("Stipendio"),
            "stipendio",
        ),
    );
}

/// The plan's period on the 2nd, worked out on the salaries. One month it was
/// skipped and the envelopes filled by hand; this month's is left for the
/// card.
fn seed_plan_period(seed: &mut Seeder, accounts: &Accounts, plan: Uuid, m: &Month) {
    if !m.current {
        let who = if m.index.is_multiple_of(2) {
            "elisa"
        } else {
            "matteo"
        };
        if m.index == PLAN_FROM + 2 {
            seed.skip_allocation(who, plan, m.day(2));
            seed.transfer_flow(
                m.day(2),
                100_000,
                accounts.unallocated,
                accounts.casa,
                "quota casa",
            );
            seed.transfer_flow(
                m.day(2),
                250_000,
                accounts.unallocated,
                accounts.cash,
                "a mano",
            );
        } else {
            seed.allocate(who, plan, m.day(2));
        }
    }
}

/// The thirteenth salaries in December, and the interest every quarter.
fn seed_extra_incomes(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if m.number == 12 {
        seed.entry(
            TransactionKind::Income,
            &row(
                "matteo",
                m.day(15),
                210_000,
                accounts.conto,
                accounts.incomes(m),
                Some("Stipendio"),
                "tredicesima",
            ),
        );
        seed.entry(
            TransactionKind::Income,
            &row(
                "elisa",
                m.day(15),
                155_000,
                accounts.conto,
                accounts.incomes(m),
                Some("Stipendio"),
                "tredicesima",
            ),
        );
    }
    if m.number.is_multiple_of(3) {
        let interest = seed.rng.range(180, 420);
        seed.entry(
            TransactionKind::Income,
            &row(
                "matteo",
                m.day(28),
                interest,
                accounts.conto,
                accounts.incomes(m),
                Some("Interessi"),
                "interessi conto",
            ),
        );
    }
}

/// What the envelopes and the cash wallet get every month, by hand
/// until the plan does it.
fn seed_envelope_transfers(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if !m.planned {
        seed.transfer_flow(
            m.day(2),
            100_000,
            accounts.cash,
            accounts.casa,
            "quota casa",
        );
        seed.transfer_flow(
            m.day(2),
            15_000,
            accounts.cash,
            accounts.vacanze,
            "accantonamento",
        );
    }
}

/// The templates. This month's mortgage and withdrawal are left for
/// the banner; elisa records matteo's part every third month, and it
/// stays matteo's.
fn seed_template_runs(seed: &mut Seeder, templates: &Templates, m: &Month) {
    if !m.current {
        let who = if m.index % 3 == 2 { "elisa" } else { "matteo" };
        seed.execute(who, templates.mutuo, "matteo", m.day(16), None);
        seed.execute("elisa", templates.mutuo_elisa, "elisa", m.day(5), None);
        seed.execute_transfer("matteo", templates.prelievo, m.day(7));
    }
    seed.execute("elisa", templates.rimborso, "elisa", m.day(20), None);
    seed.execute("matteo", templates.streaming, "matteo", m.day(12), None);
    if m.index < 6 {
        seed.execute("elisa", templates.palestra, "elisa", m.day(5), None);
    }
}

/// Groceries every week, the market and the bakery in cash.
fn seed_groceries(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    for (n, who) in [(3, "elisa"), (10, "matteo"), (17, "elisa"), (24, "matteo")] {
        let note = seed.rng.pick(&["Esselunga", "Coop", "Lidl", "Conad"]);
        let amount = seed.rng.range(4_500, 11_000);
        seed.expense(&row(
            who,
            m.day(n),
            amount,
            accounts.conto,
            accounts.cash,
            Some("Spesa"),
            note,
        ));
    }
    let market = seed.rng.range(1_500, 3_000);
    seed.expense(&row(
        "elisa",
        m.day(8),
        market,
        accounts.contanti,
        accounts.cash,
        Some("Spesa"),
        "mercato",
    ));
    let bread = seed.rng.range(400, 900);
    seed.expense(&row(
        "matteo",
        m.day(20),
        bread,
        accounts.contanti,
        accounts.cash,
        Some("alimentari"),
        "panetteria",
    ));
}

/// Eating out; "bar" is an alias of Ristoranti.
fn seed_eating_out(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    for (n, who) in [(6, "matteo"), (14, "elisa"), (22, "matteo")] {
        let note = seed
            .rng
            .pick(&["pizzeria", "sushi", "trattoria", "aperitivo"]);
        let amount = seed.rng.range(2_500, 6_500);
        seed.expense(&row(
            who,
            m.day(n),
            amount,
            accounts.conto,
            accounts.cash,
            Some("Ristoranti"),
            note,
        ));
    }
    let coffee = seed.rng.range(350, 900);
    seed.expense(&row(
        "elisa",
        m.day(11),
        coffee,
        accounts.contanti,
        accounts.cash,
        Some("bar"),
        "colazione",
    ));
}

/// Fuel twice a month.
fn seed_fuel(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    for n in [9, 23] {
        let amount = seed.rng.range(5_500, 7_000);
        seed.expense(&row(
            "matteo",
            m.day(n),
            amount,
            accounts.conto,
            accounts.cash,
            Some("benzina"),
            "benzina",
        ));
    }
}

/// Bills, out of the house envelope: gas follows the season.
fn seed_bills(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    let winter = matches!(m.number, 11 | 12 | 1 | 2 | 3);
    let gas = if winter {
        seed.rng.range(9_000, 15_000)
    } else {
        seed.rng.range(2_500, 4_000)
    };
    seed.expense(&row(
        "elisa",
        m.day(18),
        gas,
        accounts.conto,
        accounts.casa,
        Some("gas"),
        "bolletta gas",
    ));
    if m.number.is_multiple_of(2) {
        let power = seed.rng.range(7_000, 11_000);
        seed.expense(&row(
            "elisa",
            m.day(18),
            power,
            accounts.conto,
            accounts.casa,
            Some("luce"),
            "bolletta luce",
        ));
    }
    seed.expense(&row(
        "matteo",
        m.day(20),
        2_790,
        accounts.conto,
        accounts.casa,
        Some("internet"),
        "fibra",
    ));
}

/// The rest of a month.
fn seed_rest_of_month(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if m.index % 2 == 1 {
        let amount = seed.rng.range(800, 3_500);
        seed.expense(&row(
            "elisa",
            m.day(13),
            amount,
            accounts.conto,
            accounts.cash,
            Some("farmacia"),
            "farmacia",
        ));
    }
    let cinema = 1_800;
    seed.expense(&row(
        "elisa",
        m.day(26),
        cinema,
        accounts.conto,
        accounts.fun(m),
        Some("cinema"),
        "cinema",
    ));
    if m.index % 3 == 2 {
        let amount = seed.rng.range(1_500, 3_500);
        seed.expense(&row(
            "matteo",
            m.day(16),
            amount,
            accounts.conto,
            accounts.cash,
            Some("libri"),
            "libri",
        ));
    }
}

/// What happens once a year, on its calendar month. Returns whether the
/// dentist was paid.
fn seed_yearly(seed: &mut Seeder, accounts: &Accounts, m: &Month) -> bool {
    match m.number {
        4 => {
            seed.expense(&row(
                "matteo",
                m.day(15),
                24_140,
                accounts.conto,
                accounts.cash,
                Some("Tasse"),
                "bollo auto",
            ));
        }
        5 => {
            seed.expense(&row(
                "matteo",
                m.day(10),
                73_993,
                accounts.conto,
                accounts.cash,
                Some("Assicurazioni"),
                "assicurazione auto",
            ));
            seed.expense(&row(
                "matteo",
                m.day(21),
                4_200,
                accounts.conto,
                accounts.cash,
                Some("multe"),
                "multa divieto di sosta",
            ));
        }
        3 | 7 | 10 => {
            let amount = seed.rng.range(4_000, 12_000);
            seed.expense(&row(
                "elisa",
                m.day(19),
                amount,
                accounts.conto,
                accounts.cash,
                Some("Abbigliamento"),
                "Zalando",
            ));
            if m.number == 7 {
                seed.entry(
                    TransactionKind::Refund,
                    &row(
                        "elisa",
                        m.day(27),
                        3_990,
                        accounts.conto,
                        accounts.cash,
                        Some("Abbigliamento"),
                        "reso Zalando",
                    ),
                );
            }
        }
        8 => {
            seed.expense(&row(
                "matteo",
                m.day(4),
                28_000,
                accounts.conto,
                accounts.vacanze,
                Some("Viaggi"),
                "volo",
            ));
            seed.expense(&row(
                "elisa",
                m.day(5),
                64_000,
                accounts.conto,
                accounts.vacanze,
                Some("hotel"),
                "hotel",
            ));
            seed.expense(&row(
                "matteo",
                m.day(9),
                5_500,
                accounts.conto,
                accounts.fun(m),
                Some("Svago"),
                "concerto",
            ));
        }
        9 => {
            return seed
                .expense(&row(
                    "matteo",
                    m.day(8),
                    12_000,
                    accounts.conto,
                    accounts.cash,
                    Some("medico"),
                    "dentista",
                ))
                .is_some();
        }
        12 => {
            for (n, who) in [(12, "elisa"), (18, "matteo"), (21, "elisa")] {
                let amount = seed.rng.range(3_000, 9_000);
                seed.expense(&row(
                    who,
                    m.day(n),
                    amount,
                    accounts.conto,
                    accounts.cash,
                    Some("Regali"),
                    "regali di Natale",
                ));
            }
            seed.expense(&row(
                "matteo",
                m.day(22),
                12_000,
                accounts.conto,
                accounts.vacanze,
                Some("Viaggi"),
                "treno per Natale",
            ));
        }
        _ => {}
    }
    false
}

/// The dentist's refund comes the month after the bill.
fn seed_dentist_refund(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if m.number == 10 {
        seed.entry(
            TransactionKind::Refund,
            &row(
                "matteo",
                m.day(2),
                6_000,
                accounts.conto,
                accounts.cash,
                Some("Salute"),
                "rimborso assicurazione dentista",
            ),
        );
    }
}

/// elisa's, recorded by matteo, who paid for them. Fixed amounts, so
/// the rest of the year keeps its numbers.
fn seed_for_elisa(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if m.index % 3 == 1 {
        seed.expense(&Row {
            person: Some("elisa"),
            ..row(
                "matteo",
                m.day(25),
                3_500,
                accounts.conto,
                accounts.cash,
                Some("Svago"),
                "parrucchiere",
            )
        });
    }
    if m.index % 4 == 2 {
        seed.expense(&Row {
            person: Some("elisa"),
            ..row(
                "matteo",
                m.day(27),
                9_000,
                accounts.conto,
                accounts.cash,
                Some("medico"),
                "visita oculistica",
            )
        });
    }
}

/// Rows nobody filed, and a charge that came twice.
fn seed_unfiled(seed: &mut Seeder, accounts: &Accounts, m: &Month) {
    if m.index % 4 == 1 {
        let amount = seed.rng.range(1_500, 4_500);
        seed.expense(&row(
            "matteo",
            m.day(15),
            amount,
            accounts.conto,
            accounts.cash,
            None,
            "Amazon",
        ));
    }
    if m.index == 9 {
        seed.expense(&row(
            "matteo",
            m.day(14),
            3_200,
            accounts.conto,
            accounts.cash,
            Some("Ristoranti"),
            "cena",
        ));
        if let Some(twice) = seed.expense(&row(
            "matteo",
            m.day(14),
            3_200,
            accounts.conto,
            accounts.cash,
            Some("Ristoranti"),
            "cena",
        )) {
            seed.run(
                "matteo",
                Command::VoidTransaction {
                    transaction_id: twice,
                },
            );
        }
    }
}

/// The twelve months from `first_month`, one after the other.
fn seed_year(seed: &mut Seeder, accounts: &Accounts, templates: &Templates, first_month: Date) {
    let mut plan = None;
    let mut dentist_paid = false;
    for index in 0..12 {
        let m = &Month::new(first_month, index);
        if index == PLAN_FROM {
            plan = Some(seed_plan(seed, accounts, m.start));
        }
        seed_salaries(seed, accounts, m);
        if let Some(plan) = plan {
            seed_plan_period(seed, accounts, plan, m);
        }
        seed_extra_incomes(seed, accounts, m);
        seed_envelope_transfers(seed, accounts, m);
        seed_template_runs(seed, templates, m);
        seed_groceries(seed, accounts, m);
        seed_eating_out(seed, accounts, m);
        seed_fuel(seed, accounts, m);
        seed_bills(seed, accounts, m);
        seed_rest_of_month(seed, accounts, m);
        dentist_paid |= seed_yearly(seed, accounts, m);
        if dentist_paid {
            seed_dentist_refund(seed, accounts, m);
        }
        seed_for_elisa(seed, accounts, m);
        seed_unfiled(seed, accounts, m);
    }
}

fn date(year: i16, month: i8, day: i8) -> Date {
    Date::new(year, month, day).unwrap()
}

/// `principal` with the installment worked out and no fees.
const fn loan_terms(
    principal: i64,
    annual_rate_ppm: u32,
    months: u32,
    first_due: Date,
) -> LoanTerms {
    LoanTerms {
        principal,
        annual_rate_ppm,
        months,
        first_due,
        installment: LoanInstallment::Computed,
        upfront_fees: 0,
        installment_fee: 0,
    }
}

/// A home matteo and elisa own half each, with the variable-rate mortgage on
/// it paid by two templates: matteo's a fixed 790,00, elisa's the rest,
/// brought to her part of the installment of the day as the app does after a
/// change.
fn seed_mortgage(seed: &mut Seeder, templates: &Templates, today: Date) {
    let halves = vec![
        OwnerShare {
            person: "matteo".to_string(),
            share_bp: 5_000,
        },
        OwnerShare {
            person: "elisa".to_string(),
            share_bp: 5_000,
        },
    ];

    let home = seed.run(
        "matteo",
        Command::CreateAsset {
            asset_kind: AssetKind::Home,
            name: "Casa".to_string(),
            note: Some("via Roma".to_string()),
            value: 28_000_000,
            acquired_on: date(2024, 3, 1),
            owners: halves,
        },
    );
    let mortgage = seed.run(
        "matteo",
        Command::CreateLoan {
            name: "Mutuo casa".to_string(),
            note: None,
            terms: loan_terms(20_750_000, 32_500, 300, date(2024, 3, 1)),
            recurring_id: None,
        },
    );
    seed.run(
        "matteo",
        Command::AddLoanEvent {
            loan_id: mortgage,
            event: LoanEvent::RateChange {
                date: date(2026, 1, 1),
                annual_rate_ppm: 28_500,
                installment: LoanInstallment::Computed,
            },
        },
    );
    seed.run(
        "matteo",
        Command::SetLoanAsset {
            loan_id: mortgage,
            asset_id: Some(home),
        },
    );
    let [matteos, elisas] = [templates.mutuo, templates.mutuo_elisa];
    seed.run(
        "matteo",
        Command::SetLoanPayers {
            loan_id: mortgage,
            payers: vec![
                LoanPayer {
                    recurring_id: matteos,
                    part: PayerPart::Fixed { amount: 79_000 },
                },
                LoanPayer {
                    recurring_id: elisas,
                    part: PayerPart::Rest,
                },
            ],
        },
    );
    // elisa's template follows the rest of the installment due now.
    let rest = seed
        .core
        .linked_installments(seed.vault)
        .unwrap()
        .into_iter()
        .filter(|row| row.recurring_id == elisas && row.due_date >= today.first_of_month())
        .min_by_key(|row| row.due_date)
        .map(|row| row.amount);
    if let Some(amount) = rest {
        seed.run(
            "matteo",
            Command::UpdateRecurring {
                recurring_id: elisas,
                patch: RecurringPatch {
                    amount: Some(amount),
                    ..Default::default()
                },
            },
        );
    }
}

/// A car loan of elisa's with an early repayment, paid by one template.
fn seed_car_loan(seed: &mut Seeder, accounts: &Accounts, today: Date) {
    let car = seed.run(
        "elisa",
        Command::CreateLoan {
            name: "Prestito auto".to_string(),
            note: None,
            terms: loan_terms(1_800_000, 59_000, 60, date(2025, 1, 15)),
            recurring_id: None,
        },
    );
    seed.run(
        "elisa",
        Command::SetLoanOwners {
            loan_id: car,
            owners: vec![OwnerShare {
                person: "elisa".to_string(),
                share_bp: 10_000,
            }],
        },
    );
    seed.run(
        "elisa",
        Command::AddLoanEvent {
            loan_id: car,
            event: LoanEvent::Prepayment {
                date: date(2026, 6, 15),
                amount: 300_000,
                mode: PrepaymentMode::Lower,
                fee: 0,
            },
        },
    );
    seed_car_payments(seed, accounts, car, today);
}

/// One template pays all of `car`, and has paid every installment of the year
/// but this month's, whose amount it is brought to.
fn seed_car_payments(seed: &mut Seeder, accounts: &Accounts, car: Uuid, today: Date) {
    let car_template = seed.run(
        "elisa",
        Command::CreateRecurring {
            transaction_kind: TransactionKind::Expense,
            amount: 1,
            wallet_id: Some(accounts.conto),
            flow_id: Some(accounts.cash),
            category: Some("Trasporti".to_string()),
            note: Some("rata auto".to_string()),
            schedule: Schedule {
                frequency: Frequency::Monthly { day: 15 },
                interval: 1,
                start_date: today.first_of_month().checked_sub(11.months()).unwrap(),
                end_date: None,
            },
            owner: Some("elisa".to_string()),
            to_wallet_id: None,
        },
    );
    seed.run(
        "elisa",
        Command::SetLoanPayers {
            loan_id: car,
            payers: vec![LoanPayer {
                recurring_id: car_template,
                part: PayerPart::Rest,
            }],
        },
    );
    let car_rows: Vec<_> = seed
        .core
        .linked_installments(seed.vault)
        .unwrap()
        .into_iter()
        .filter(|row| row.recurring_id == car_template)
        .collect();
    for row in &car_rows {
        let period = row.due_date;
        if period.first_of_month() < today.first_of_month().checked_sub(11.months()).unwrap() {
            continue;
        }
        if period.first_of_month() < today.first_of_month() {
            seed.execute("elisa", car_template, "elisa", period, Some(row.amount));
        }
    }
    if let Some(current) = car_rows
        .iter()
        .find(|row| row.due_date.first_of_month() == today.first_of_month())
    {
        seed.run(
            "elisa",
            Command::UpdateRecurring {
                recurring_id: car_template,
                patch: RecurringPatch {
                    amount: Some(current.amount),
                    ..Default::default()
                },
            },
        );
    }
}

/// A paid-off kitchen loan, archived.
fn seed_kitchen_loan(seed: &mut Seeder) {
    let kitchen = seed.run(
        "matteo",
        Command::CreateLoan {
            name: "Rata cucina".to_string(),
            note: None,
            terms: loan_terms(480_000, 0, 24, date(2024, 10, 5)),
            recurring_id: None,
        },
    );
    seed.run("matteo", Command::ArchiveLoan { loan_id: kitchen });
}

/// Writes the vault into a new database at `path`, its year ending at `now`.
pub fn seed_vault(path: &str, now: OffsetDateTime) {
    let mut core = Core::open(path).unwrap();
    let vault = core
        .execute(CommandEnvelope::create_vault(
            "matteo",
            "Casa",
            Currency::Eur,
        ))
        .unwrap()
        .result_id
        .unwrap();
    let mut seed = Seeder {
        core,
        vault,
        now,
        rng: Gen::new(0x2F76_E52D_1013_0000),
    };
    let today = now.local_date();
    let first_month = today.first_of_month().checked_sub(11.months()).unwrap();

    seed_categories(&mut seed);
    let accounts = seed_accounts(&mut seed, first_month);
    let templates = seed_templates(&mut seed, &accounts, first_month);
    seed_year(&mut seed, &accounts, &templates, first_month);
    // The gym was cancelled after six months.
    seed.run(
        "elisa",
        Command::ArchiveRecurring {
            recurring_id: templates.palestra,
        },
    );

    seed_mortgage(&mut seed, &templates, today);
    seed_car_loan(&mut seed, &accounts, today);
    seed_kitchen_loan(&mut seed);
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let replace = args.iter().any(|a| a == "--replace");
    let path = args
        .iter()
        .find(|a| !a.starts_with("--"))
        .expect("usage: seed <db path> [--replace]")
        .clone();

    if std::fs::exists(&path).unwrap_or(false) {
        assert!(
            replace,
            "{path} already exists; pass --replace to delete it and start over"
        );
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{path}{suffix}"));
        }
    }
    seed_vault(&path, in_system_zone(Timestamp::now()));

    println!("seeded {path}");
}
