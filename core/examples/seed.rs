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
//! refunds, rows without a category, a voided row and three recurring
//! templates: the mortgage has this month's payment still due, and the gym
//! was cancelled half way. Three loans sit in the Patrimonio tab: the
//! variable-rate mortgage, linked to the mortgage template, a car loan with
//! an early repayment and an archived kitchen loan.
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
//! and the mortgage stays matteo's in the months elisa records it.
//!
//! It writes real commands through the real core, so the log and the
//! projection are exactly what the app would have produced. `--replace` is
//! required to overwrite an existing database, and it deletes it outright.
//!
//! The rows are signed by two people, matteo and elisa, which a server would
//! refuse from one account: open the file with the app's `-SparagneDatabase`
//! launch option, which never syncs.

// A fixture may panic on anything: there is no caller to report to.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use chrono::{DateTime, Datelike, FixedOffset, Local, NaiveDate, TimeZone};
use jiff::ToSpan;
use jiff::civil::Date;
use sparagne_core::{
    AllocationLine, AllocationMove, AllocationRule, Command, CommandEnvelope, Core, Currency,
    Entry, FlowMode, Frequency, RecurringPatch, Schedule, TransactionKind,
    loan::{LoanEvent, LoanInstallment, LoanTerms, PrepaymentMode},
};
use uuid::Uuid;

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

/// xorshift64*: amounts that vary from row to row, the same on every run.
struct Rng(u64);

impl Rng {
    fn step(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    /// `low..=high`.
    fn between(&mut self, low: i64, high: i64) -> i64 {
        let span = u64::try_from(high - low + 1).unwrap();
        low + i64::try_from(self.step() % span).unwrap()
    }

    fn pick<'a>(&mut self, items: &[&'a str]) -> &'a str {
        let index = usize::try_from(self.step() % items.len() as u64).unwrap();
        items[index]
    }
}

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
    now: DateTime<FixedOffset>,
    rng: Rng,
}

/// `hour` o'clock on `day` in the system timezone, with the offset of that
/// day (summer time included).
fn at(day: Date, hour: u32) -> DateTime<FixedOffset> {
    let day = NaiveDate::from_ymd_opt(
        i32::from(day.year()),
        u32::from(day.month().unsigned_abs()),
        u32::from(day.day().unsigned_abs()),
    )
    .unwrap();
    Local
        .from_local_datetime(&day.and_hms_opt(hour, 0, 0).unwrap())
        .earliest()
        .unwrap()
        .fixed_offset()
}

/// The day `at` shows on its own clock.
fn local_day(at: DateTime<FixedOffset>) -> Date {
    let day = at.date_naive();
    Date::new(
        i16::try_from(day.year()).unwrap(),
        i8::try_from(day.month()).unwrap(),
        i8::try_from(day.day()).unwrap(),
    )
    .unwrap()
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

    fn transfer_wallet(
        &mut self,
        who: &str,
        day: Date,
        amount: i64,
        from: Uuid,
        to: Uuid,
        note: &str,
    ) {
        let occurred_at = at(day, 8);
        if occurred_at > self.now {
            return;
        }
        self.run(
            who,
            Command::TransferWallet {
                amount,
                from_wallet_id: from,
                to_wallet_id: to,
                note: Some(note.to_string()),
                occurred_at,
            },
        );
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
        self.run(
            who,
            Command::CreateRecurring {
                transaction_kind: TransactionKind::Expense,
                amount: row.amount,
                wallet_id: Some(row.wallet),
                flow_id: Some(row.flow),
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
            },
        )
    }

    /// Confirms the period of `template` that falls on `day`, when it has
    /// come, for `owner`: the app always sends the template's owner, whoever
    /// presses the button.
    fn execute(&mut self, who: &str, template: Uuid, owner: &str, day: Date) {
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

/// The variable-rate mortgage, linked to the mortgage template, a car loan
/// with an early repayment and a paid-off kitchen loan, archived. The template
/// is brought to the installment of the day, as the app does after a change.
fn seed_loans(seed: &mut Seeder, mortgage_template: Uuid, today: Date) {
    let date = |y, m, d| Date::new(y, m, d).unwrap();
    let terms = |principal, annual_rate_ppm, months, first_due| LoanTerms {
        principal,
        annual_rate_ppm,
        months,
        first_due,
        installment: LoanInstallment::Computed,
        upfront_fees: 0,
        installment_fee: 0,
    };

    let mortgage = seed.run(
        "matteo",
        Command::CreateLoan {
            name: "Mutuo casa".to_string(),
            note: None,
            terms: terms(16_500_000, 32_500, 300, date(2024, 3, 1)),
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
        Command::SetLoanRecurring {
            loan_id: mortgage,
            recurring_id: Some(mortgage_template),
        },
    );
    let schedule = seed.core.loan_schedule(seed.vault, mortgage).unwrap();
    let current = schedule
        .rows
        .iter()
        .find(|row| row.due_date >= today)
        .or(schedule.rows.last())
        .unwrap();
    seed.run(
        "matteo",
        Command::UpdateRecurring {
            recurring_id: mortgage_template,
            patch: RecurringPatch {
                amount: Some(current.payment + current.fee),
                ..Default::default()
            },
        },
    );

    let car = seed.run(
        "elisa",
        Command::CreateLoan {
            name: "Prestito auto".to_string(),
            note: None,
            terms: terms(1_800_000, 59_000, 60, date(2025, 1, 15)),
            recurring_id: None,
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

    let kitchen = seed.run(
        "matteo",
        Command::CreateLoan {
            name: "Rata cucina".to_string(),
            note: None,
            terms: terms(480_000, 0, 24, date(2024, 10, 5)),
            recurring_id: None,
        },
    );
    seed.run("matteo", Command::ArchiveLoan { loan_id: kitchen });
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
    let mut core = Core::open(&path).unwrap();

    let vault = core
        .execute(CommandEnvelope::create_vault(
            "matteo",
            "Casa",
            Currency::Eur,
        ))
        .unwrap()
        .result_id
        .unwrap();

    let now = Local::now().fixed_offset();
    let today = local_day(now);
    let this_month = today.first_of_month();
    let first_month = this_month.checked_sub(11.months()).unwrap();
    let mut seed = Seeder {
        core,
        vault,
        now,
        rng: Rng(0x5EED_CA5A_2026_0001),
    };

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
    let conto = wallet(&mut seed, "Conto", 400_000);
    let contanti = wallet(&mut seed, "Contanti", 12_000);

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
    let cash = envelope(&mut seed, "Cash", FlowMode::Unlimited, 0);
    let casa = envelope(&mut seed, "Casa", FlowMode::Unlimited, 0);
    // Started with 600.00, so the summer holiday fits whichever month the
    // year begins with.
    let vacanze = envelope(
        &mut seed,
        "Vacanze",
        FlowMode::NetCapped { cap: 300_000 },
        60_000,
    );
    // Only the allocation plan feeds these two.
    let risparmi = envelope(&mut seed, "Risparmi", FlowMode::Unlimited, 0);
    let svago = envelope(&mut seed, "Svago", FlowMode::NetCapped { cap: 20_000 }, 0);
    let unallocated = seed.core.snapshot(vault).unwrap().unallocated_flow_id;

    let line = |flow_id, rule| AllocationLine { flow_id, rule };
    let plan_lines = vec![
        line(casa, AllocationRule::Fixed { amount: 100_000 }),
        line(risparmi, AllocationRule::Percent { basis_points: 1000 }),
        line(vacanze, AllocationRule::Percent { basis_points: 500 }),
        line(svago, AllocationRule::FillToCap),
        line(cash, AllocationRule::Percent { basis_points: 5000 }),
    ];
    let plan_from = 12 - PLAN_MONTHS;
    let mut plan = None;

    let row = |who, day, amount, wallet, flow, category, note| Row {
        who,
        person: None,
        day,
        amount,
        wallet,
        flow,
        category,
        note,
    };

    let mutuo = seed.monthly(
        "matteo",
        &row(
            "matteo",
            first_month,
            78_000,
            conto,
            casa,
            Some("Casa"),
            "mutuo",
        ),
        first_month,
    );
    let streaming = seed.monthly(
        "matteo",
        &row(
            "matteo",
            first_month.with().day(12).build().unwrap(),
            1_299,
            conto,
            cash,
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
                conto,
                cash,
                Some("Abbonamenti"),
                "palestra",
            )
        },
        first_month,
    );

    // The dentist's refund comes the month after the bill, when there was one.
    let mut dentist_paid = false;
    for index in 0..12 {
        let start = first_month.checked_add(i64::from(index).months()).unwrap();
        let day = |n: i8| start.with().day(n).build().unwrap();
        let month = start.month().unsigned_abs();
        let current = start == this_month;
        // Once the plan runs, the incomes wait in Unallocated for it, and the
        // fun envelope pays for the evenings out.
        let planned = index >= plan_from;
        let income_flow = if planned { unallocated } else { cash };
        let fun = if planned { svago } else { cash };
        if index == plan_from {
            plan = Some(seed.run(
                "matteo",
                Command::CreateAllocationPlan {
                    schedule: Schedule {
                        frequency: Frequency::Monthly { day: 2 },
                        interval: 1,
                        start_date: start,
                        end_date: None,
                    },
                    lines: plan_lines.clone(),
                },
            ));
        }

        // Salaries on the first, the thirteenth in December.
        let salary = 235_000 + seed.rng.between(-2_000, 4_000);
        seed.entry(
            TransactionKind::Income,
            &row(
                "matteo",
                day(1),
                salary,
                conto,
                income_flow,
                Some("Stipendio"),
                "stipendio",
            ),
        );
        seed.entry(
            TransactionKind::Income,
            &row(
                "elisa",
                day(1),
                172_000,
                conto,
                income_flow,
                Some("Stipendio"),
                "stipendio",
            ),
        );

        // The plan's period on the 2nd, worked out on the salaries. One month
        // it was skipped and the envelopes filled by hand; this month's is
        // left for the card.
        if let Some(plan) = plan
            && !current
        {
            let who = if index % 2 == 0 { "elisa" } else { "matteo" };
            if index == plan_from + 2 {
                seed.skip_allocation(who, plan, day(2));
                seed.transfer_flow(day(2), 100_000, unallocated, casa, "quota casa");
                seed.transfer_flow(day(2), 250_000, unallocated, cash, "a mano");
            } else {
                seed.allocate(who, plan, day(2));
            }
        }

        if month == 12 {
            seed.entry(
                TransactionKind::Income,
                &row(
                    "matteo",
                    day(15),
                    210_000,
                    conto,
                    income_flow,
                    Some("Stipendio"),
                    "tredicesima",
                ),
            );
            seed.entry(
                TransactionKind::Income,
                &row(
                    "elisa",
                    day(15),
                    155_000,
                    conto,
                    income_flow,
                    Some("Stipendio"),
                    "tredicesima",
                ),
            );
        }
        if month.is_multiple_of(3) {
            let interest = seed.rng.between(180, 420);
            seed.entry(
                TransactionKind::Income,
                &row(
                    "matteo",
                    day(28),
                    interest,
                    conto,
                    income_flow,
                    Some("Interessi"),
                    "interessi conto",
                ),
            );
        }

        // What the envelopes and the cash wallet get every month, by hand
        // until the plan does it.
        if !planned {
            seed.transfer_flow(day(2), 100_000, cash, casa, "quota casa");
            seed.transfer_flow(day(2), 15_000, cash, vacanze, "accantonamento");
        }
        seed.transfer_wallet("matteo", day(7), 10_000, conto, contanti, "prelievo");

        // The templates. This month's mortgage is left for the banner; elisa
        // records it every third month, and it stays matteo's.
        if !current {
            let who = if index % 3 == 2 { "elisa" } else { "matteo" };
            seed.execute(who, mutuo, "matteo", day(1));
        }
        seed.execute("matteo", streaming, "matteo", day(12));
        if index < 6 {
            seed.execute("elisa", palestra, "elisa", day(5));
        }

        // Groceries every week, the market and the bakery in cash.
        for (n, who) in [(3, "elisa"), (10, "matteo"), (17, "elisa"), (24, "matteo")] {
            let note = seed.rng.pick(&["Esselunga", "Coop", "Lidl", "Conad"]);
            let amount = seed.rng.between(4_500, 11_000);
            seed.expense(&row(who, day(n), amount, conto, cash, Some("Spesa"), note));
        }
        let market = seed.rng.between(1_500, 3_000);
        seed.expense(&row(
            "elisa",
            day(8),
            market,
            contanti,
            cash,
            Some("Spesa"),
            "mercato",
        ));
        let bread = seed.rng.between(400, 900);
        seed.expense(&row(
            "matteo",
            day(20),
            bread,
            contanti,
            cash,
            Some("alimentari"),
            "panetteria",
        ));

        // Eating out; "bar" is an alias of Ristoranti.
        for (n, who) in [(6, "matteo"), (14, "elisa"), (22, "matteo")] {
            let note = seed
                .rng
                .pick(&["pizzeria", "sushi", "trattoria", "aperitivo"]);
            let amount = seed.rng.between(2_500, 6_500);
            seed.expense(&row(
                who,
                day(n),
                amount,
                conto,
                cash,
                Some("Ristoranti"),
                note,
            ));
        }
        let coffee = seed.rng.between(350, 900);
        seed.expense(&row(
            "elisa",
            day(11),
            coffee,
            contanti,
            cash,
            Some("bar"),
            "colazione",
        ));

        // Fuel twice a month.
        for n in [9, 23] {
            let amount = seed.rng.between(5_500, 7_000);
            seed.expense(&row(
                "matteo",
                day(n),
                amount,
                conto,
                cash,
                Some("benzina"),
                "benzina",
            ));
        }

        // Bills, out of the house envelope: gas follows the season.
        let winter = matches!(month, 11 | 12 | 1 | 2 | 3);
        let gas = if winter {
            seed.rng.between(9_000, 15_000)
        } else {
            seed.rng.between(2_500, 4_000)
        };
        seed.expense(&row(
            "elisa",
            day(18),
            gas,
            conto,
            casa,
            Some("gas"),
            "bolletta gas",
        ));
        if month.is_multiple_of(2) {
            let power = seed.rng.between(7_000, 11_000);
            seed.expense(&row(
                "elisa",
                day(18),
                power,
                conto,
                casa,
                Some("luce"),
                "bolletta luce",
            ));
        }
        seed.expense(&row(
            "matteo",
            day(20),
            2_790,
            conto,
            casa,
            Some("internet"),
            "fibra",
        ));

        // The rest of a month.
        if index % 2 == 1 {
            let amount = seed.rng.between(800, 3_500);
            seed.expense(&row(
                "elisa",
                day(13),
                amount,
                conto,
                cash,
                Some("farmacia"),
                "farmacia",
            ));
        }
        let cinema = 1_800;
        seed.expense(&row(
            "elisa",
            day(26),
            cinema,
            conto,
            fun,
            Some("cinema"),
            "cinema",
        ));
        if index % 3 == 2 {
            let amount = seed.rng.between(1_500, 3_500);
            seed.expense(&row(
                "matteo",
                day(16),
                amount,
                conto,
                cash,
                Some("libri"),
                "libri",
            ));
        }

        // What happens once a year, on its calendar month.
        match month {
            4 => {
                seed.expense(&row(
                    "matteo",
                    day(15),
                    24_140,
                    conto,
                    cash,
                    Some("Tasse"),
                    "bollo auto",
                ));
            }
            5 => {
                seed.expense(&row(
                    "matteo",
                    day(10),
                    73_993,
                    conto,
                    cash,
                    Some("Assicurazioni"),
                    "assicurazione auto",
                ));
                seed.expense(&row(
                    "matteo",
                    day(21),
                    4_200,
                    conto,
                    cash,
                    Some("multe"),
                    "multa divieto di sosta",
                ));
            }
            3 | 7 | 10 => {
                let amount = seed.rng.between(4_000, 12_000);
                seed.expense(&row(
                    "elisa",
                    day(19),
                    amount,
                    conto,
                    cash,
                    Some("Abbigliamento"),
                    "Zalando",
                ));
                if month == 7 {
                    seed.entry(
                        TransactionKind::Refund,
                        &row(
                            "elisa",
                            day(27),
                            3_990,
                            conto,
                            cash,
                            Some("Abbigliamento"),
                            "reso Zalando",
                        ),
                    );
                }
            }
            8 => {
                seed.expense(&row(
                    "matteo",
                    day(4),
                    28_000,
                    conto,
                    vacanze,
                    Some("Viaggi"),
                    "volo",
                ));
                seed.expense(&row(
                    "elisa",
                    day(5),
                    64_000,
                    conto,
                    vacanze,
                    Some("hotel"),
                    "hotel",
                ));
                seed.expense(&row(
                    "matteo",
                    day(9),
                    5_500,
                    conto,
                    fun,
                    Some("Svago"),
                    "concerto",
                ));
            }
            9 => {
                dentist_paid = seed
                    .expense(&row(
                        "matteo",
                        day(8),
                        12_000,
                        conto,
                        cash,
                        Some("medico"),
                        "dentista",
                    ))
                    .is_some();
            }
            12 => {
                for (n, who) in [(12, "elisa"), (18, "matteo"), (21, "elisa")] {
                    let amount = seed.rng.between(3_000, 9_000);
                    seed.expense(&row(
                        who,
                        day(n),
                        amount,
                        conto,
                        cash,
                        Some("Regali"),
                        "regali di Natale",
                    ));
                }
                seed.expense(&row(
                    "matteo",
                    day(22),
                    12_000,
                    conto,
                    vacanze,
                    Some("Viaggi"),
                    "treno per Natale",
                ));
            }
            _ => {}
        }
        if month == 10 && dentist_paid {
            seed.entry(
                TransactionKind::Refund,
                &row(
                    "matteo",
                    day(2),
                    6_000,
                    conto,
                    cash,
                    Some("Salute"),
                    "rimborso assicurazione dentista",
                ),
            );
        }

        // elisa's, recorded by matteo, who paid for them. Fixed amounts, so
        // the rest of the year keeps its numbers.
        if index % 3 == 1 {
            seed.expense(&Row {
                person: Some("elisa"),
                ..row(
                    "matteo",
                    day(25),
                    3_500,
                    conto,
                    cash,
                    Some("Svago"),
                    "parrucchiere",
                )
            });
        }
        if index % 4 == 2 {
            seed.expense(&Row {
                person: Some("elisa"),
                ..row(
                    "matteo",
                    day(27),
                    9_000,
                    conto,
                    cash,
                    Some("medico"),
                    "visita oculistica",
                )
            });
        }

        // Rows nobody filed, and a charge that came twice.
        if index % 4 == 1 {
            let amount = seed.rng.between(1_500, 4_500);
            seed.expense(&row("matteo", day(15), amount, conto, cash, None, "Amazon"));
        }
        if index == 9 {
            seed.expense(&row(
                "matteo",
                day(14),
                3_200,
                conto,
                cash,
                Some("Ristoranti"),
                "cena",
            ));
            if let Some(twice) = seed.expense(&row(
                "matteo",
                day(14),
                3_200,
                conto,
                cash,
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

    // The gym was cancelled after six months.
    seed.run(
        "elisa",
        Command::ArchiveRecurring {
            recurring_id: palestra,
        },
    );

    seed_loans(&mut seed, mutuo, today);

    println!("seeded {path}");
}
