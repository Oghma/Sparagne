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
//! by elisa and paid by one template; and an archived kitchen loan. Beside them
//! two investments, priced at the start of the month: an ETF held half and
//! half and some Bitcoin of matteo's.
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
    Currency, Entry, ExactDecimal, FlowMode, Frequency, HoldingDetails, HoldingKind,
    HoldingOperation, HoldingPlan, HoldingPrice, HoldingSource, OffsetDateTime, OperationKind,
    OperationMoney, OwnerShare, RecurringPatch, Schedule, TransactionKind,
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

fn date(year: i16, month: i8, day: i8) -> Date {
    Date::new(year, month, day).unwrap()
}

/// How many months, the current one included, the allocation plan has run.
const PLAN_MONTHS: u32 = 5;
/// The index of its first month.
const PLAN_FROM: u32 = 12 - PLAN_MONTHS;

/// What pays for a row: a wallet and an envelope.
#[derive(Clone, Copy)]
struct Purse {
    wallet: Uuid,
    flow: Uuid,
}

/// One row to write: who writes it, on which day of the month, how much, out
/// of what and under which category (none when blank), and for whom when that
/// is not who writes it.
#[derive(Clone, Copy)]
struct Row<'a> {
    kind: TransactionKind,
    who: &'a str,
    person: Option<&'a str>,
    day: i8,
    amount: i64,
    purse: Purse,
    category: &'a str,
    note: &'a str,
}

/// The recurring templates but the car loan's, which [`Seeder::car_loan`]
/// makes.
struct Templates {
    mutuo: Uuid,
    mutuo_elisa: Uuid,
    streaming: Uuid,
    palestra: Uuid,
    rimborso: Uuid,
    prelievo: Uuid,
}

/// One of the twelve months.
#[derive(Clone, Copy)]
struct Month {
    /// From 0, the oldest, to 11, the current one.
    index: u32,
    start: Date,
}

impl Month {
    fn day(&self, n: i8) -> Date {
        self.start.with().day(n).build().unwrap()
    }

    /// The month the year ends with, still under way.
    const fn current(&self) -> bool {
        self.index == 11
    }

    /// The allocation plan runs in it.
    const fn planned(&self) -> bool {
        self.index >= PLAN_FROM
    }
}

struct Seeder {
    core: Core,
    vault: Uuid,
    now: OffsetDateTime,
    /// Amounts that vary from row to row, the same on every run.
    rng: Gen,
    /// The month being written.
    month: Month,
    /// The two wallets.
    conto: Uuid,
    contanti: Uuid,
    /// The envelopes.
    cash: Uuid,
    casa: Uuid,
    vacanze: Uuid,
    risparmi: Uuid,
    svago: Uuid,
    unallocated: Uuid,
}

impl Seeder {
    /// A new vault with its categories, wallets and envelopes, opened the day
    /// before the year that ends at `now` begins.
    fn new(path: &str, now: OffsetDateTime) -> Self {
        let mut core = Core::open(path).unwrap();
        let founding = CommandEnvelope::create_vault("matteo", "Casa", Currency::Eur);
        let vault = core.execute(founding).unwrap().result_id.unwrap();
        let this_month = now.local_date().first_of_month();
        let mut seed = Self {
            unallocated: core.snapshot(vault).unwrap().unallocated_flow_id,
            core,
            vault,
            now,
            rng: Gen::new(0x2F76_E52D_1013_0000),
            month: Month {
                index: 0,
                start: this_month.checked_sub(11.months()).unwrap(),
            },
            conto: Uuid::nil(),
            contanti: Uuid::nil(),
            cash: Uuid::nil(),
            casa: Uuid::nil(),
            vacanze: Uuid::nil(),
            risparmi: Uuid::nil(),
            svago: Uuid::nil(),
        };
        for (name, aliases) in CATEGORIES {
            let category_id = seed.run("matteo", Command::CreateCategory { name: name.into() });
            for alias in aliases {
                let alias = (*alias).to_string();
                seed.run("matteo", Command::AddAlias { category_id, alias });
            }
        }
        seed.conto = seed.wallet("Conto", 400_000);
        seed.contanti = seed.wallet("Contanti", 12_000);
        seed.cash = seed.envelope("Cash", FlowMode::Unlimited, 0);
        seed.casa = seed.envelope("Casa", FlowMode::Unlimited, 0);
        // Started with 600.00, so the summer holiday fits whichever month the
        // year begins with.
        let cap = 300_000;
        seed.vacanze = seed.envelope("Vacanze", FlowMode::NetCapped { cap }, 60_000);
        // Only the allocation plan feeds these two.
        seed.risparmi = seed.envelope("Risparmi", FlowMode::Unlimited, 0);
        seed.svago = seed.envelope("Svago", FlowMode::NetCapped { cap: 20_000 }, 0);
        seed
    }

    fn run(&mut self, who: &str, command: Command) -> Uuid {
        self.core
            .execute(CommandEnvelope::new(self.vault, who, command))
            .unwrap_or_else(|e| panic!("{e}"))
            .result_id
            .unwrap_or_default()
    }

    /// 9 o'clock on the day before the first month.
    fn eve(&self) -> OffsetDateTime {
        at(self.month.start.yesterday().unwrap(), 9)
    }

    fn wallet(&mut self, name: &str, opening_balance: i64) -> Uuid {
        let command = Command::CreateWallet {
            name: name.into(),
            opening_balance,
            occurred_at: self.eve(),
        };
        self.run("matteo", command)
    }

    fn envelope(&mut self, name: &str, mode: FlowMode, opening_allocation: i64) -> Uuid {
        let command = Command::CreateFlow {
            name: name.into(),
            mode,
            allow_negative: true,
            opening_allocation,
            occurred_at: self.eve(),
        };
        self.run("matteo", command)
    }

    // ---- rows --------------------------------------------------------------

    /// The bank account's money in `flow`.
    const fn bank(&self, flow: Uuid) -> Purse {
        Purse {
            wallet: self.conto,
            flow,
        }
    }

    /// What pays for the evenings out: the fun envelope, once the plan fills
    /// it.
    const fn fun(&self) -> Purse {
        self.bank(if self.month.planned() {
            self.svago
        } else {
            self.cash
        })
    }

    /// An expense paid from the bank account and the «Cash» envelope.
    const fn row<'a>(
        &self,
        day: i8,
        who: &'a str,
        amount: i64,
        category: &'a str,
        note: &'a str,
    ) -> Row<'a> {
        Row {
            kind: TransactionKind::Expense,
            who,
            person: None,
            day,
            amount,
            purse: self.bank(self.cash),
            category,
            note,
        }
    }

    /// Writes `row`, unless it lies in the future. Returns the transaction's
    /// id when written.
    fn write(&mut self, row: Row<'_>) -> Option<Uuid> {
        let occurred_at = at(self.month.day(row.day), 10);
        if occurred_at > self.now {
            return None;
        }
        let entry = Entry {
            amount: row.amount,
            wallet_id: Some(row.purse.wallet),
            flow_id: Some(row.purse.flow),
            category: named(row.category),
            note: named(row.note),
            occurred_at,
            person: row.person.map(str::to_string),
        };
        let command = match row.kind {
            TransactionKind::Income => Command::Income(entry),
            TransactionKind::Refund => Command::Refund(entry),
            _ => Command::Expense(entry),
        };
        Some(self.run(row.who, command))
    }

    fn expense(&mut self, day: i8, who: &str, amount: i64, category: &str, note: &str) {
        self.write(self.row(day, who, amount, category, note));
    }

    fn expense_from(&mut self, purse: Purse, row: Row<'_>) {
        self.write(Row { purse, ..row });
    }

    fn refund(&mut self, day: i8, who: &str, amount: i64, category: &str, note: &str) {
        let kind = TransactionKind::Refund;
        self.write(Row {
            kind,
            ..self.row(day, who, amount, category, note)
        });
    }

    /// Once the plan runs the incomes wait in Unallocated for it.
    fn income(&mut self, day: i8, who: &str, amount: i64, category: &str, note: &str) {
        let planned = self.month.planned();
        self.write(Row {
            kind: TransactionKind::Income,
            purse: self.bank(if planned { self.unallocated } else { self.cash }),
            ..self.row(day, who, amount, category, note)
        });
    }

    /// elisa's, recorded by matteo, who paid for it.
    fn for_elisa(&mut self, day: i8, amount: i64, category: &str, note: &str) {
        self.write(Row {
            person: Some("elisa"),
            ..self.row(day, "matteo", amount, category, note)
        });
    }

    /// Between two envelopes, on the 2nd.
    fn transfer_flow(&mut self, amount: i64, from: Uuid, to: Uuid, note: &str) {
        let command = Command::TransferFlow {
            amount,
            from_flow_id: from,
            to_flow_id: to,
            note: named(note),
            occurred_at: at(self.month.day(2), 8),
        };
        self.run("matteo", command);
    }

    // ---- the templates -----------------------------------------------------

    /// The template of `row`, monthly from the first month on its day, owned
    /// by `row.person`, else by its creator. A transfer between wallets goes
    /// from the row's to `to_wallet`, and has no envelope, category or person.
    fn template(&mut self, row: Row<'_>, to_wallet: Option<Uuid>) -> Uuid {
        let command = Command::CreateRecurring {
            transaction_kind: row.kind,
            amount: row.amount,
            wallet_id: Some(row.purse.wallet),
            flow_id: to_wallet.is_none().then_some(row.purse.flow),
            category: named(row.category),
            note: named(row.note),
            schedule: monthly(row.day.unsigned_abs(), self.month.start),
            owner: row.person.map(str::to_string),
            to_wallet_id: to_wallet,
        };
        self.run(row.who, command)
    }

    fn templates(&mut self) -> Templates {
        // The mortgage is paid by two templates, one of each of them: matteo's
        // fixed 790,00 on the 16th, elisa's what is left on the 5th.
        let house = self.bank(self.casa);
        let elisa = Some("elisa");
        let mutuo = Row {
            purse: house,
            ..self.row(16, "matteo", 79_000, "Casa", "mutuo")
        };
        let mutuo_elisa = Row {
            purse: house,
            person: elisa,
            ..self.row(5, "elisa", 22_020, "Casa", "mutuo")
        };
        let streaming = self.row(12, "matteo", 1_299, "Abbonamenti", "Netflix");
        // matteo set elisa's gym up for her: the template is hers.
        let palestra = Row {
            person: elisa,
            ..self.row(5, "matteo", 4_500, "Abbonamenti", "palestra")
        };
        // elisa's employer pays back her train pass every month, and a
        // standing transfer tops the cash wallet up from the account.
        let rimborso = Row {
            kind: TransactionKind::Refund,
            person: elisa,
            ..self.row(
                20,
                "elisa",
                4_000,
                "Trasporti",
                "rimborso abbonamento treno",
            )
        };
        let prelievo = Row {
            kind: TransactionKind::TransferWallet,
            ..self.row(7, "matteo", 10_000, "", "prelievo")
        };
        Templates {
            mutuo: self.template(mutuo, None),
            mutuo_elisa: self.template(mutuo_elisa, None),
            streaming: self.template(streaming, None),
            palestra: self.template(palestra, None),
            rimborso: self.template(rimborso, None),
            prelievo: self.template(prelievo, Some(self.contanti)),
        }
    }

    /// Confirms the period of `template` that falls on `day`, when it has
    /// come, for `owner`: the app always sends the template's owner, whoever
    /// presses the button, and nobody for a transfer. `amount` is the part of
    /// a loan's installment the template pays, when it pays one.
    fn execute(
        &mut self,
        who: &str,
        template: Uuid,
        owner: Option<&str>,
        day: Date,
        amount: Option<i64>,
    ) {
        let occurred_at = at(day, 8);
        if occurred_at > self.now {
            return;
        }
        let command = Command::ExecuteRecurring {
            recurring_id: template,
            period_date: day,
            occurred_at,
            person: owner.map(str::to_string),
            amount,
        };
        self.run(who, command);
    }

    /// Brings the template to `amount`, its part of the installment due now.
    fn reprice(&mut self, who: &str, template: Uuid, amount: i64) {
        let patch = RecurringPatch {
            amount: Some(amount),
            ..Default::default()
        };
        let recurring_id = template;
        self.run(
            who,
            Command::UpdateRecurring {
                recurring_id,
                patch,
            },
        );
    }

    /// The month's periods. This month's mortgage and withdrawal are left for
    /// the banner; elisa records matteo's part every third month, and it
    /// stays matteo's.
    fn template_runs(&mut self, templates: &Templates) {
        let m = self.month;
        let (matteo, elisa) = (Some("matteo"), Some("elisa"));
        if !m.current() {
            let who = if m.index % 3 == 2 { "elisa" } else { "matteo" };
            self.execute(who, templates.mutuo, matteo, m.day(16), None);
            self.execute("elisa", templates.mutuo_elisa, elisa, m.day(5), None);
            self.execute("matteo", templates.prelievo, None, m.day(7), None);
        }
        self.execute("elisa", templates.rimborso, elisa, m.day(20), None);
        self.execute("matteo", templates.streaming, matteo, m.day(12), None);
        if m.index < 6 {
            self.execute("elisa", templates.palestra, elisa, m.day(5), None);
        }
    }

    // ---- the allocation plan -----------------------------------------------

    /// The plan, from this month.
    fn plan(&mut self) -> Uuid {
        let percent = |basis_points| AllocationRule::Percent { basis_points };
        let lines = [
            (self.casa, AllocationRule::Fixed { amount: 100_000 }),
            (self.risparmi, percent(1000)),
            (self.vacanze, percent(500)),
            (self.svago, AllocationRule::FillToCap),
            (self.cash, percent(5000)),
        ];
        let command = Command::CreateAllocationPlan {
            schedule: monthly(2, self.month.start),
            lines: lines
                .map(|(flow_id, rule)| AllocationLine { flow_id, rule })
                .to_vec(),
        };
        self.run("matteo", command)
    }

    /// Shares out the period of `plan` that falls on `day` the way the app
    /// does it: the plan worked out on the incomes since the last decision,
    /// without the lines that get nothing.
    fn allocate(&mut self, who: &str, plan: Uuid, day: Date) {
        let (core, vault) = (&self.core, self.vault);
        let total = core.allocation_base(vault).unwrap().total;
        let lines = core.allocation_plan(vault).unwrap().unwrap().lines;
        let preview = core.preview_allocation(vault, &lines, total).unwrap();
        let moves: Vec<AllocationMove> = preview
            .lines
            .into_iter()
            .filter(|line| line.amount > 0)
            .map(|line| AllocationMove {
                flow_id: line.flow_id,
                amount: line.amount,
            })
            .collect();
        let command = Command::ExecuteAllocation {
            plan_id: plan,
            period_date: day,
            occurred_at: at(day, 9),
            total,
            moves,
            note: None,
        };
        self.run(who, command);
    }

    /// The plan's period on the 2nd, worked out on the salaries. One month it
    /// was skipped and the envelopes filled by hand; this month's is left for
    /// the card.
    fn plan_period(&mut self, plan: Uuid) {
        let m = self.month;
        let who = if m.index % 2 == 1 { "matteo" } else { "elisa" };
        if m.current() {
            return;
        }
        if m.index == PLAN_FROM + 2 {
            let skip = Command::SkipAllocation {
                plan_id: plan,
                period_date: m.day(2),
            };
            self.run(who, skip);
            self.transfer_flow(100_000, self.unallocated, self.casa, "quota casa");
            self.transfer_flow(250_000, self.unallocated, self.cash, "a mano");
        } else {
            self.allocate(who, plan, m.day(2));
        }
    }

    // ---- a month -----------------------------------------------------------

    /// Salaries on the first.
    fn salaries(&mut self) {
        let salary = 235_000 + self.rng.range(-2_000, 4_000);
        self.income(1, "matteo", salary, "Stipendio", "stipendio");
        self.income(1, "elisa", 172_000, "Stipendio", "stipendio");
    }

    /// The thirteenth salaries in December, and the interest every quarter.
    fn extra_incomes(&mut self) {
        if self.month.start.month() == 12 {
            self.income(15, "matteo", 210_000, "Stipendio", "tredicesima");
            self.income(15, "elisa", 155_000, "Stipendio", "tredicesima");
        }
        if self.month.start.month() % 3 == 0 {
            let interest = self.rng.range(180, 420);
            self.income(28, "matteo", interest, "Interessi", "interessi conto");
        }
    }

    /// Groceries every week, the market and the bakery in cash; eating out;
    /// fuel twice a month. "bar" is an alias of Ristoranti.
    fn everyday(&mut self) {
        let coins = Purse {
            wallet: self.contanti,
            flow: self.cash,
        };
        for (day, who) in [(3, "elisa"), (10, "matteo"), (17, "elisa"), (24, "matteo")] {
            let shop = self.rng.pick(&["Esselunga", "Coop", "Lidl", "Conad"]);
            let amount = self.rng.range(4_500, 11_000);
            self.expense(day, who, amount, "Spesa", shop);
        }
        let market = self.rng.range(1_500, 3_000);
        self.expense_from(coins, self.row(8, "elisa", market, "Spesa", "mercato"));
        let bread = self.rng.range(400, 900);
        let bakery = self.row(20, "matteo", bread, "alimentari", "panetteria");
        self.expense_from(coins, bakery);

        for (day, who) in [(6, "matteo"), (14, "elisa"), (22, "matteo")] {
            let places = ["pizzeria", "sushi", "trattoria", "aperitivo"];
            let place = self.rng.pick(&places);
            let amount = self.rng.range(2_500, 6_500);
            self.expense(day, who, amount, "Ristoranti", place);
        }
        let coffee = self.rng.range(350, 900);
        self.expense_from(coins, self.row(11, "elisa", coffee, "bar", "colazione"));

        for day in [9, 23] {
            let amount = self.rng.range(5_500, 7_000);
            self.expense(day, "matteo", amount, "benzina", "benzina");
        }
    }

    /// Bills, out of the house envelope: gas follows the season.
    fn bills(&mut self) {
        let house = self.bank(self.casa);
        let number = self.month.start.month();
        let gas = if matches!(number, 11 | 12 | 1 | 2 | 3) {
            self.rng.range(9_000, 15_000)
        } else {
            self.rng.range(2_500, 4_000)
        };
        self.expense_from(house, self.row(18, "elisa", gas, "gas", "bolletta gas"));
        if number % 2 == 0 {
            let power = self.rng.range(7_000, 11_000);
            let bill = self.row(18, "elisa", power, "luce", "bolletta luce");
            self.expense_from(house, bill);
        }
        let fibre = self.row(20, "matteo", 2_790, "internet", "fibra");
        self.expense_from(house, fibre);
    }

    /// The rest of a month.
    fn rest_of_month(&mut self) {
        if self.month.index % 2 == 1 {
            let amount = self.rng.range(800, 3_500);
            self.expense(13, "elisa", amount, "farmacia", "farmacia");
        }
        let cinema = self.row(26, "elisa", 1_800, "cinema", "cinema");
        self.expense_from(self.fun(), cinema);
        if self.month.index % 3 == 2 {
            let amount = self.rng.range(1_500, 3_500);
            self.expense(16, "matteo", amount, "libri", "libri");
        }
    }

    /// What happens once a year, on its calendar month.
    fn yearly(&mut self) {
        let holiday = self.bank(self.vacanze);
        let number = self.month.start.month();
        match number {
            4 => self.expense(15, "matteo", 24_140, "Tasse", "bollo auto"),
            5 => {
                self.expense(10, "matteo", 73_993, "Assicurazioni", "assicurazione auto");
                self.expense(21, "matteo", 4_200, "multe", "multa divieto di sosta");
            }
            3 | 7 | 10 => {
                let amount = self.rng.range(4_000, 12_000);
                self.expense(19, "elisa", amount, "Abbigliamento", "Zalando");
                if number == 7 {
                    self.refund(27, "elisa", 3_990, "Abbigliamento", "reso Zalando");
                }
                // The dentist's refund comes the month after the bill.
                if number == 10 && self.month.index > 0 {
                    let note = "rimborso assicurazione dentista";
                    self.refund(2, "matteo", 6_000, "Salute", note);
                }
            }
            8 => {
                self.expense_from(holiday, self.row(4, "matteo", 28_000, "Viaggi", "volo"));
                self.expense_from(holiday, self.row(5, "elisa", 64_000, "hotel", "hotel"));
                let concert = self.row(9, "matteo", 5_500, "Svago", "concerto");
                self.expense_from(self.fun(), concert);
            }
            9 => self.expense(8, "matteo", 12_000, "medico", "dentista"),
            12 => {
                for (day, who) in [(12, "elisa"), (18, "matteo"), (21, "elisa")] {
                    let amount = self.rng.range(3_000, 9_000);
                    self.expense(day, who, amount, "Regali", "regali di Natale");
                }
                let train = self.row(22, "matteo", 12_000, "Viaggi", "treno per Natale");
                self.expense_from(holiday, train);
            }
            _ => {}
        }
    }

    /// What matteo records for elisa, in fixed amounts, so the rest of the
    /// year keeps its numbers; rows nobody filed, and a charge that came
    /// twice.
    fn odd_ones(&mut self) {
        let index = self.month.index;
        if index % 3 == 1 {
            self.for_elisa(25, 3_500, "Svago", "parrucchiere");
        }
        if index % 4 == 2 {
            self.for_elisa(27, 9_000, "medico", "visita oculistica");
        }
        if index % 4 == 1 {
            let amount = self.rng.range(1_500, 4_500);
            self.expense(15, "matteo", amount, "", "Amazon");
        }
        if index == 9 {
            let dinner = self.row(14, "matteo", 3_200, "Ristoranti", "cena");
            self.write(dinner);
            if let Some(transaction_id) = self.write(dinner) {
                self.run("matteo", Command::VoidTransaction { transaction_id });
            }
        }
    }

    /// The twelve months, one after the other.
    fn year(&mut self, templates: &Templates) {
        let first = self.month.start;
        let mut plan = None;
        for index in 0..12 {
            let start = first.checked_add(i64::from(index).months()).unwrap();
            self.month = Month { index, start };
            if index == PLAN_FROM {
                plan = Some(self.plan());
            }
            self.salaries();
            if let Some(plan) = plan {
                self.plan_period(plan);
            }
            self.extra_incomes();
            // By hand until the plan does it.
            if plan.is_none() {
                self.transfer_flow(100_000, self.cash, self.casa, "quota casa");
                self.transfer_flow(15_000, self.cash, self.vacanze, "accantonamento");
            }
            self.template_runs(templates);
            self.everyday();
            self.bills();
            self.rest_of_month();
            self.yearly();
            self.odd_ones();
        }
        self.month = Month {
            index: 0,
            start: first,
        };
    }

    // ---- the loans ---------------------------------------------------------

    /// A loan with the installment worked out and no fees.
    fn loan(&mut self, who: &str, name: &str, terms: (i64, u32, u32, Date)) -> Uuid {
        let (principal, annual_rate_ppm, months, first_due) = terms;
        let command = Command::CreateLoan {
            name: name.to_string(),
            note: None,
            terms: LoanTerms {
                principal,
                annual_rate_ppm,
                months,
                first_due,
                installment: LoanInstallment::Computed,
                upfront_fees: 0,
                installment_fee: 0,
            },
            recurring_id: None,
        };
        self.run(who, command)
    }

    fn payers(&mut self, who: &str, loan_id: Uuid, payers: &[(Uuid, PayerPart)]) {
        let payer = |&(recurring_id, part)| LoanPayer { recurring_id, part };
        let payers = payers.iter().map(payer).collect();
        self.run(who, Command::SetLoanPayers { loan_id, payers });
    }

    /// The installments `template` pays, by month, with its part of each.
    fn installments(&self, template: Uuid) -> Vec<(Date, i64)> {
        let linked = self.core.linked_installments(self.vault).unwrap();
        linked
            .into_iter()
            .filter(|row| row.recurring_id == template)
            .map(|row| (row.due_date, row.amount))
            .collect()
    }

    /// A home matteo and elisa own half each, with the variable-rate mortgage
    /// on it paid by two templates: matteo's a fixed 790,00, elisa's the rest,
    /// brought to her part of the installment of the day as the app does after
    /// a change.
    fn mortgage(&mut self, templates: &Templates, this_month: Date) {
        let home = Command::CreateAsset {
            asset_kind: AssetKind::Home,
            name: "Casa".to_string(),
            note: named("via Roma"),
            value: 28_000_000,
            acquired_on: date(2024, 3, 1),
            owners: owners(&[("matteo", 5_000), ("elisa", 5_000)]),
        };
        let asset_id = Some(self.run("matteo", home));
        let terms = (20_750_000, 32_500, 300, date(2024, 3, 1));
        let loan_id = self.loan("matteo", "Mutuo casa", terms);
        let event = LoanEvent::RateChange {
            date: date(2026, 1, 1),
            annual_rate_ppm: 28_500,
            installment: LoanInstallment::Computed,
        };
        self.run("matteo", Command::AddLoanEvent { loan_id, event });
        self.run("matteo", Command::SetLoanAsset { loan_id, asset_id });
        let parts = [
            (templates.mutuo, PayerPart::Fixed { amount: 79_000 }),
            (templates.mutuo_elisa, PayerPart::Rest),
        ];
        self.payers("matteo", loan_id, &parts);
        let rows = self.installments(templates.mutuo_elisa);
        if let Some((_, rest)) = rows.iter().filter(|(due, _)| *due >= this_month).min() {
            self.reprice("matteo", templates.mutuo_elisa, *rest);
        }
    }

    /// An ETF of both, bought a little every month with a savings plan whose
    /// installment of this month waits, and matteo's Bitcoin; both priced on
    /// the month's first day.
    fn investments(&mut self, this_month: Date) {
        let decimal = |text| ExactDecimal::parse(text).unwrap();
        let etf = HoldingDetails {
            holding_kind: HoldingKind::Etf,
            name: "Vanguard FTSE All-World".to_string(),
            isin: named("IE00BK5BQT80"),
            symbol: named("VWCE"),
            coin_id: None,
            quantity: decimal("85.5"),
            invested: Some(950_000),
            note: None,
        };
        let bitcoin = HoldingDetails {
            holding_kind: HoldingKind::Crypto,
            name: "Bitcoin".to_string(),
            isin: None,
            symbol: named("BTC"),
            coin_id: named("bitcoin"),
            quantity: decimal("0.04215"),
            invested: Some(210_000),
            ..etf.clone()
        };
        let both = owners(&[("matteo", 5_000), ("elisa", 5_000)]);
        for (details, owners, price) in [
            (etf, both, "136.42"),
            (bitcoin, owners(&[("matteo", 10_000)]), "74250"),
        ] {
            let kind = details.holding_kind;
            let holding_id = self.run("matteo", Command::CreateHolding { details, owners });
            let price = HoldingPrice {
                date: this_month,
                price: decimal(price),
                source: HoldingSource::Manual,
            };
            self.run("matteo", Command::SetHoldingPrice { holding_id, price });
            if kind == HoldingKind::Etf {
                self.savings_plan(holding_id, this_month);
            }
        }
    }

    /// 100,00 on every month's first day, recorded for the two months before.
    fn savings_plan(&mut self, holding_id: Uuid, this_month: Date) {
        let months_ago = |months: i8| this_month.checked_sub(months.months()).unwrap();
        let plan = HoldingPlan {
            amount: 10_000,
            day: 1,
            start_date: months_ago(2),
            end_date: None,
            paused_from: None,
        };
        self.run(
            "matteo",
            Command::SetHoldingPlan {
                holding_id,
                plan: Some(plan),
            },
        );
        for (months, quantity) in [(2, "0.741234"), (1, "0.735618")] {
            let due = months_ago(months);
            let operation = HoldingOperation {
                operation_kind: OperationKind::Buy,
                date: due,
                quantity: ExactDecimal::parse(quantity).unwrap(),
                money: OperationMoney::Total { amount: 10_000 },
                fee: 0,
                note: None,
                external_ref: None,
            };
            self.run(
                "matteo",
                Command::AddHoldingOperation {
                    holding_id,
                    operation,
                    plan_date: Some(due),
                },
            );
        }
    }

    /// A car loan of elisa's with an early repayment. One template pays all of
    /// it, and has paid every installment of the year but this month's, whose
    /// amount it is brought to.
    fn car_loan(&mut self, this_month: Date) {
        let terms = (1_800_000, 59_000, 60, date(2025, 1, 15));
        let loan_id = self.loan("elisa", "Prestito auto", terms);
        let owners = owners(&[("elisa", 10_000)]);
        self.run("elisa", Command::SetLoanOwners { loan_id, owners });
        let event = LoanEvent::Prepayment {
            date: date(2026, 6, 15),
            amount: 300_000,
            mode: PrepaymentMode::Lower,
            fee: 0,
        };
        self.run("elisa", Command::AddLoanEvent { loan_id, event });
        let elisa = Some("elisa");
        let row = Row {
            person: elisa,
            ..self.row(15, "elisa", 1, "Trasporti", "rata auto")
        };
        let template = self.template(row, None);
        self.payers("elisa", loan_id, &[(template, PayerPart::Rest)]);
        for (due, amount) in self.installments(template) {
            if (self.month.start..this_month).contains(&due) {
                self.execute("elisa", template, elisa, due, Some(amount));
            } else if due.first_of_month() == this_month {
                self.reprice("elisa", template, amount);
            }
        }
    }
}

/// Free text of a command; blank is none.
fn named(text: &str) -> Option<String> {
    (!text.is_empty()).then(|| text.to_string())
}

fn owners(shares: &[(&str, u32)]) -> Vec<OwnerShare> {
    let owner = |&(person, share_bp): &(&str, u32)| OwnerShare {
        person: person.to_string(),
        share_bp,
    };
    shares.iter().map(owner).collect()
}

fn monthly(day: u8, start_date: Date) -> Schedule {
    Schedule {
        frequency: Frequency::Monthly { day },
        interval: 1,
        start_date,
        end_date: None,
    }
}

/// Writes the vault into a new database at `path`, its year ending at `now`.
pub fn seed_vault(path: &str, now: OffsetDateTime) {
    let mut seed = Seeder::new(path, now);
    let templates = seed.templates();
    seed.year(&templates);
    // The gym was cancelled after six months.
    let recurring_id = templates.palestra;
    seed.run("elisa", Command::ArchiveRecurring { recurring_id });

    let this_month = now.local_date().first_of_month();
    seed.mortgage(&templates, this_month);
    seed.car_loan(this_month);
    seed.investments(this_month);
    // A paid-off kitchen loan, archived.
    let terms = (480_000, 0, 24, date(2024, 10, 5));
    let loan_id = seed.loan("matteo", "Rata cucina", terms);
    seed.run("matteo", Command::ArchiveLoan { loan_id });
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
