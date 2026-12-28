//! Golden tests on every date the core writes, sends or reads back, written
//! from the behaviour of the date library the crate was built on, so that
//! swapping it changes nothing stored, sent over the wire or seen by Swift.
//!
//! - the JSON of every command, schedule, allocation line and loan type, as
//!   exact strings (`commands.txt`);
//! - what deserialization accepts besides the canonical form
//!   (`deserialize.txt`);
//! - schedule occurrences, `is_occurrence` and `due_until`
//!   (`schedules.txt`);
//! - quick-add dates across year boundaries (`quick_add.txt`);
//! - a fixed log replayed into a fresh database, every table dumped
//!   (`log.jsonl` in, `log_dump.txt` out), and the log serialized again
//!   byte for byte.
//!
//! The FFI strings, the statement dates and the loan due dates are pinned by
//! in-crate tests (`src/date_golden.rs`, `src/statement/date_golden.rs`).
//! `SPARAGNE_UPDATE_GOLDEN=1` rewrites the output files instead of comparing,
//! for a deliberate change only; `log.jsonl` is an input and never rewritten.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::{fmt::Write as _, path::PathBuf};

use jiff::ToSpan;
use jiff::civil::Date;
use serde::{Serialize, de::DeserializeOwned};
use sparagne_core::{
    AllocationLine, AllocationMove, AllocationPlanPatch, AllocationRule, AssetKind, AssetPatch,
    Command, CommandEnvelope, Core, Currency, Entry, ExactDecimal, FlowMode, Frequency,
    HoldingDetails, HoldingKind, HoldingOperation, HoldingPatch, HoldingPlan, HoldingPrice,
    HoldingSource, OffsetDateTime, OperationKind, OperationMoney, OwnerShare, RecurringPatch,
    Schedule, TransactionFilter, TransactionKind, TransactionPatch,
    loan::{
        LoanEvent, LoanEventView, LoanInstallment, LoanPatch, LoanPayer, LoanTerms, PayerPart,
        PrepaymentMode,
    },
    quick_add::{DateSpec, QuickAdd, QuickAddDefaults},
};
use uuid::Uuid;

fn golden_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/golden")
        .join(name)
}

/// Compares `actual` with `tests/golden/<name>`, or writes it there when
/// `SPARAGNE_UPDATE_GOLDEN` is set.
fn check(name: &str, actual: &str) {
    let path = golden_path(name);
    if std::env::var_os("SPARAGNE_UPDATE_GOLDEN").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, actual).unwrap();
        return;
    }
    let expected =
        std::fs::read_to_string(&path).unwrap_or_else(|err| panic!("{}: {err}", path.display()));
    if expected != actual {
        let first = expected
            .lines()
            .zip(actual.lines())
            .position(|(e, a)| e != a)
            .unwrap_or_else(|| expected.lines().count().min(actual.lines().count()));
        panic!(
            "{name} differs from the golden file, first at line {}:\n  expected: {:?}\n  actual:   {:?}",
            first + 1,
            expected.lines().nth(first),
            actual.lines().nth(first),
        );
    }
}

fn at(text: &str) -> OffsetDateTime {
    OffsetDateTime::parse_rfc3339_strict(text).unwrap()
}

/// `local` wall-clock time at an offset of `offset_secs`, seconds and all.
fn at_offset(local: &str, offset_secs: i32) -> OffsetDateTime {
    OffsetDateTime::from_local(local.parse().unwrap(), offset_secs).unwrap()
}

fn date(text: &str) -> Date {
    text.parse().unwrap()
}

fn id(n: u128) -> Uuid {
    Uuid::from_u128(0x0192_f0c8_0000_7000_8000_0000_0000_0000 + n)
}

fn json<T: Serialize>(value: &T) -> String {
    serde_json::to_string(value).unwrap()
}

/// `value` as JSON, after checking that the JSON reads back as `value` and
/// serializes again to the same text.
fn round_tripped<T: Serialize + DeserializeOwned + PartialEq + std::fmt::Debug>(
    value: &T,
) -> String {
    let text = json(value);
    let back: T = serde_json::from_str(&text).unwrap();
    assert_eq!(&back, value, "{text}");
    assert_eq!(json(&back), text);
    text
}

// ---------------------------------------------------------------------------
// (a) serialization
// ---------------------------------------------------------------------------

/// Instants with every offset shape and fraction length, before 1970 and at
/// the ends of the calendar the app can reach. Leap seconds and instants
/// after 9999-12-30T22:00Z are left out on purpose: nothing writes them.
fn instants() -> Vec<(&'static str, OffsetDateTime)> {
    vec![
        ("+02:00", at("2026-09-16T10:54:40+02:00")),
        ("-04:00", at("2026-09-16T10:54:40-04:00")),
        ("+05:30", at("2026-09-16T10:54:40+05:30")),
        ("+05:45", at("2026-09-16T10:54:40+05:45")),
        ("-09:30", at("2026-09-16T10:54:40-09:30")),
        ("Z", at("2026-09-16T10:54:40Z")),
        ("+00:00", at("2026-09-16T10:54:40+00:00")),
        ("-00:00", at("2026-09-16T10:54:40-00:00")),
        (".5", at("2026-09-16T10:54:40.5+02:00")),
        (".250", at("2026-09-16T10:54:40.250+02:00")),
        (".25", at("2026-09-16T10:54:40.25+02:00")),
        (".001", at("2026-09-16T10:54:40.001Z")),
        (".1234", at("2026-09-16T10:54:40.1234+02:00")),
        (".123456", at("2026-09-16T10:54:40.123456+02:00")),
        (".1234567", at("2026-09-16T10:54:40.1234567-04:00")),
        (".123456789", at("2026-09-16T10:54:40.123456789+05:30")),
        (".000000001", at("2026-09-16T10:54:40.000000001Z")),
        ("midnight", at("2026-01-01T00:00:00+01:00")),
        ("pre-1970 .5", at("1969-12-31T23:59:59.5Z")),
        ("pre-1970 -04:00", at("1969-07-20T20:17:40-04:00")),
        ("1900", at("1900-01-01T00:00:00+01:00")),
        ("lmt +00:49:56", at_offset("1880-05-01T10:00:00", 2996)),
        ("lmt +05:53:28", at_offset("1880-05-01T10:00:00", 21208)),
        ("lmt -04:56:02", at_offset("1880-05-01T10:00:00.5", -17762)),
        ("offset -00:00:30", at_offset("1950-06-15T12:00:00", -30)),
        ("year 0001", at("0001-01-01T00:00:00Z")),
        ("year 0001 +05:30", at("0001-01-01T00:00:00+05:30")),
        ("year 9999", at("9999-12-30T12:00:00.999999999-04:00")),
    ]
}

fn entry(occurred_at: OffsetDateTime) -> Entry {
    Entry {
        amount: 1234,
        wallet_id: Some(id(1)),
        flow_id: None,
        category: Some("Spesa".to_string()),
        note: Some("Pane".to_string()),
        occurred_at,
        person: None,
    }
}

fn schedules() -> Vec<(&'static str, Schedule)> {
    let schedule = |frequency, interval, start: &str, end: Option<&str>| Schedule {
        frequency,
        interval,
        start_date: date(start),
        end_date: end.map(date),
    };
    vec![
        ("daily", schedule(Frequency::Daily, 1, "2026-01-01", None)),
        (
            "weekly",
            schedule(
                Frequency::Weekly { weekday: 7 },
                2,
                "1969-12-31",
                Some("1970-03-01"),
            ),
        ),
        (
            "monthly",
            schedule(
                Frequency::Monthly { day: 31 },
                1,
                "2024-01-31",
                Some("9999-12-31"),
            ),
        ),
        (
            "yearly",
            schedule(
                Frequency::Yearly { month: 2, day: 29 },
                4,
                "0001-01-01",
                None,
            ),
        ),
    ]
}

fn allocation_lines() -> Vec<AllocationLine> {
    vec![
        AllocationLine {
            flow_id: id(2),
            rule: AllocationRule::Fixed { amount: 15_000 },
        },
        AllocationLine {
            flow_id: id(3),
            rule: AllocationRule::Percent { basis_points: 1250 },
        },
        AllocationLine {
            flow_id: id(4),
            rule: AllocationRule::FillToCap,
        },
    ]
}

fn loan_terms() -> Vec<(&'static str, LoanTerms)> {
    vec![
        (
            "computed",
            LoanTerms {
                principal: 15_000_000,
                annual_rate_ppm: 31_250,
                months: 300,
                first_due: date("2026-01-31"),
                installment: LoanInstallment::Computed,
                upfront_fees: 0,
                installment_fee: 0,
            },
        ),
        (
            "contract",
            LoanTerms {
                principal: 2_000_000,
                annual_rate_ppm: 0,
                months: 1,
                first_due: date("1969-12-31"),
                installment: LoanInstallment::Contract { amount: 2_000_000 },
                upfront_fees: 50_000,
                installment_fee: 150,
            },
        ),
        (
            "year 9999",
            LoanTerms {
                principal: 100,
                annual_rate_ppm: 500_000,
                months: 600,
                first_due: date("9999-12-31"),
                installment: LoanInstallment::Computed,
                upfront_fees: 0,
                installment_fee: 0,
            },
        ),
    ]
}

fn loan_events() -> Vec<(&'static str, LoanEvent)> {
    vec![
        (
            "rate change computed",
            LoanEvent::RateChange {
                date: date("2027-03-31"),
                annual_rate_ppm: 28_000,
                installment: LoanInstallment::Computed,
            },
        ),
        (
            "rate change contract",
            LoanEvent::RateChange {
                date: date("0001-01-01"),
                annual_rate_ppm: 0,
                installment: LoanInstallment::Contract { amount: 70_000 },
            },
        ),
        (
            "prepayment shorten",
            LoanEvent::Prepayment {
                date: date("2028-02-29"),
                amount: 1_000_000,
                mode: PrepaymentMode::Shorten,
                fee: 0,
            },
        ),
        (
            "prepayment lower",
            LoanEvent::Prepayment {
                date: date("9999-12-31"),
                amount: 1,
                mode: PrepaymentMode::Lower,
                fee: 2_500,
            },
        ),
    ]
}

/// One instance of every command variant, the dated fields set to the first
/// instant and date of the lists above.
fn every_command() -> Vec<Command> {
    let when = at("2026-09-16T10:54:40.250+02:00");
    let (_, schedule) = schedules().remove(2);
    let (_, terms) = loan_terms().remove(0);
    let (_, event) = loan_events().remove(0);
    vec![
        Command::CreateVault {
            name: "Casa".to_string(),
            currency: Currency::Eur,
        },
        Command::RenameVault {
            name: "Famiglia".to_string(),
        },
        Command::DeleteVault,
        Command::CreateWallet {
            name: "Conto".to_string(),
            opening_balance: 150_000,
            occurred_at: when,
        },
        Command::RenameWallet {
            wallet_id: id(1),
            name: "Banca".to_string(),
        },
        Command::ArchiveWallet { wallet_id: id(1) },
        Command::RestoreWallet { wallet_id: id(1) },
        Command::CreateFlow {
            name: "Vacanze".to_string(),
            mode: FlowMode::NetCapped { cap: 500_000 },
            allow_negative: false,
            opening_allocation: 20_000,
            occurred_at: when,
        },
        Command::UpdateFlow {
            flow_id: id(2),
            name: Some("Viaggi".to_string()),
            mode: Some(FlowMode::IncomeCapped { cap: 1 }),
            allow_negative: None,
        },
        Command::ArchiveFlow { flow_id: id(2) },
        Command::RestoreFlow { flow_id: id(2) },
        Command::CreateCategory {
            name: "Bollette".to_string(),
        },
        Command::RenameCategory {
            category_id: id(5),
            name: "Utenze".to_string(),
        },
        Command::ArchiveCategory { category_id: id(5) },
        Command::RestoreCategory { category_id: id(5) },
        Command::AddAlias {
            category_id: id(5),
            alias: "luce".to_string(),
        },
        Command::RemoveAlias {
            category_id: id(5),
            alias: "luce".to_string(),
        },
        Command::MergeCategory {
            source_id: id(6),
            target_id: id(5),
        },
        Command::Income(entry(when)),
        Command::Expense(Entry {
            person: Some("bob".to_string()),
            ..entry(when)
        }),
        Command::Refund(entry(when)),
        Command::TransferWallet {
            amount: 500,
            from_wallet_id: id(1),
            to_wallet_id: id(7),
            note: None,
            occurred_at: when,
        },
        Command::TransferFlow {
            amount: 500,
            from_flow_id: id(3),
            to_flow_id: id(2),
            note: Some("Giro".to_string()),
            occurred_at: when,
        },
        Command::UpdateTransaction {
            transaction_id: id(8),
            patch: TransactionPatch {
                occurred_at: Some(when),
                note: Some(String::new()),
                ..TransactionPatch::default()
            },
        },
        Command::VoidTransaction {
            transaction_id: id(8),
        },
        Command::RestoreTransaction {
            transaction_id: id(8),
        },
        Command::CreateRecurring {
            transaction_kind: TransactionKind::Expense,
            amount: 64_900,
            wallet_id: None,
            flow_id: Some(id(2)),
            category: Some("Mutuo".to_string()),
            note: None,
            schedule,
            owner: Some("bob".to_string()),
            to_wallet_id: None,
        },
        Command::UpdateRecurring {
            recurring_id: id(9),
            patch: RecurringPatch {
                schedule: Some(schedule),
                enabled: Some(false),
                ..RecurringPatch::default()
            },
        },
        Command::ArchiveRecurring {
            recurring_id: id(9),
        },
        Command::RestoreRecurring {
            recurring_id: id(9),
        },
        Command::ExecuteRecurring {
            recurring_id: id(9),
            period_date: date("2024-02-29"),
            occurred_at: when,
            person: Some("bob".to_string()),
            amount: Some(65_012),
        },
        Command::SkipRecurring {
            recurring_id: id(9),
            period_date: date("2024-03-31"),
        },
        Command::CreateAllocationPlan {
            schedule,
            lines: allocation_lines(),
        },
        Command::UpdateAllocationPlan {
            plan_id: id(10),
            patch: AllocationPlanPatch {
                schedule: Some(schedule),
                lines: Some(allocation_lines()),
                enabled: Some(true),
            },
        },
        Command::ExecuteAllocation {
            plan_id: id(10),
            period_date: date("2026-09-01"),
            occurred_at: when,
            total: 100_000,
            moves: vec![
                AllocationMove {
                    flow_id: id(2),
                    amount: 15_000,
                },
                AllocationMove {
                    flow_id: id(3),
                    amount: 12_500,
                },
            ],
            note: Some("Settembre".to_string()),
        },
        Command::SkipAllocation {
            plan_id: id(10),
            period_date: date("2026-10-01"),
        },
        Command::ReopenAllocation {
            plan_id: id(10),
            period_date: date("2026-10-01"),
        },
        Command::CreateLoan {
            name: "Mutuo".to_string(),
            note: Some("Casa".to_string()),
            terms,
            recurring_id: Some(id(9)),
        },
        Command::UpdateLoan {
            loan_id: id(11),
            patch: LoanPatch {
                first_due: Some(date("2026-02-28")),
                installment: Some(LoanInstallment::Contract { amount: 70_000 }),
                ..LoanPatch::default()
            },
        },
        Command::SetLoanRecurring {
            loan_id: id(11),
            recurring_id: None,
        },
        Command::ArchiveLoan { loan_id: id(11) },
        Command::RestoreLoan { loan_id: id(11) },
        Command::AddLoanEvent {
            loan_id: id(11),
            event,
        },
        Command::RemoveLoanEvent {
            loan_id: id(11),
            event_id: id(12),
        },
        Command::CreateRecurring {
            transaction_kind: TransactionKind::Refund,
            amount: 22_020,
            wallet_id: Some(id(1)),
            flow_id: Some(id(2)),
            category: Some("Mutuo".to_string()),
            note: Some("Quota".to_string()),
            schedule,
            owner: Some("bob".to_string()),
            to_wallet_id: None,
        },
        Command::CreateRecurring {
            transaction_kind: TransactionKind::TransferWallet,
            amount: 50_000,
            wallet_id: Some(id(1)),
            flow_id: None,
            category: None,
            note: Some("Risparmi".to_string()),
            schedule,
            owner: None,
            to_wallet_id: Some(id(7)),
        },
        Command::UpdateRecurring {
            recurring_id: id(9),
            patch: RecurringPatch {
                wallet_id: Some(id(7)),
                to_wallet_id: Some(id(1)),
                ..RecurringPatch::default()
            },
        },
        Command::SetLoanPayers {
            loan_id: id(11),
            payers: payers(),
        },
        Command::SetLoanPayers {
            loan_id: id(11),
            payers: Vec::new(),
        },
        Command::SetLoanOwners {
            loan_id: id(11),
            owners: owner_shares(),
        },
        Command::SetLoanAsset {
            loan_id: id(11),
            asset_id: Some(id(15)),
        },
        Command::SetLoanAsset {
            loan_id: id(11),
            asset_id: None,
        },
        Command::CreateAsset {
            asset_kind: AssetKind::Home,
            name: "Casa".to_string(),
            note: Some("Via Roma".to_string()),
            value: 30_000_000,
            acquired_on: date("2024-02-29"),
            owners: owner_shares(),
        },
        Command::CreateAsset {
            asset_kind: AssetKind::Home,
            name: "Box".to_string(),
            note: None,
            value: 2_000_000,
            acquired_on: date("2026-09-01"),
            owners: vec![OwnerShare {
                person: "bob".to_string(),
                share_bp: 10_000,
            }],
        },
        Command::UpdateAsset {
            asset_id: id(15),
            patch: AssetPatch {
                name: Some("Casa al mare".to_string()),
                note: Some(String::new()),
                value: Some(29_500_000),
                acquired_on: Some(date("2026-12-31")),
                owners: Some(owner_shares()),
            },
        },
        Command::UpdateAsset {
            asset_id: id(15),
            patch: AssetPatch {
                value: Some(1),
                ..AssetPatch::default()
            },
        },
        Command::ArchiveAsset { asset_id: id(15) },
        Command::RestoreAsset { asset_id: id(15) },
        Command::CreateHolding {
            details: HoldingDetails {
                holding_kind: HoldingKind::Crypto,
                name: "Bitcoin".to_string(),
                isin: None,
                symbol: Some("BTC".to_string()),
                coin_id: Some("bitcoin".to_string()),
                quantity: decimal("0.12345678"),
                invested: Some(500_000),
                note: Some("Ledger".to_string()),
            },
            owners: owner_shares(),
        },
        Command::UpdateHolding {
            holding_id: id(16),
            patch: HoldingPatch {
                holding_kind: Some(HoldingKind::Etf),
                name: Some("All World".to_string()),
                isin: Some("IE00BK5BQT80".to_string()),
                symbol: Some(String::new()),
                coin_id: Some(String::new()),
                quantity: Some(decimal("10")),
                invested: Some(None),
                note: Some(String::new()),
                owners: Some(owner_shares()),
            },
        },
        Command::UpdateHolding {
            holding_id: id(16),
            patch: HoldingPatch {
                invested: Some(Some(1)),
                ..HoldingPatch::default()
            },
        },
        Command::ArchiveHolding { holding_id: id(16) },
        Command::RestoreHolding { holding_id: id(16) },
        Command::DeleteHolding { holding_id: id(16) },
        Command::SetHoldingPrice {
            holding_id: id(16),
            price: HoldingPrice {
                date: date("2026-12-27"),
                price: decimal("81234.56"),
                source: HoldingSource::PriceService,
            },
        },
        Command::RemoveHoldingPrice {
            holding_id: id(16),
            date: date("2026-12-27"),
        },
        Command::DeleteLoan { loan_id: id(11) },
        Command::ClearLoanOwners { loan_id: id(11) },
        Command::DeleteAsset { asset_id: id(15) },
        Command::AddHoldingOperation {
            holding_id: id(16),
            operation: HoldingOperation {
                operation_kind: OperationKind::Buy,
                date: date("2026-12-07"),
                quantity: decimal("0.734213"),
                money: OperationMoney::Total { amount: 10_000 },
                fee: 99,
                note: Some("PAC".to_string()),
                external_ref: Some("SCAL-1".to_string()),
            },
            plan_date: Some(date("2026-12-05")),
        },
        Command::AddHoldingOperation {
            holding_id: id(16),
            operation: plain_sale(),
            plan_date: None,
        },
        Command::UpdateHoldingOperation {
            holding_id: id(16),
            operation_id: id(17),
            operation: plain_sale(),
        },
        Command::RemoveHoldingOperation {
            holding_id: id(16),
            operation_id: id(17),
        },
        Command::RestoreHoldingOperation {
            holding_id: id(16),
            operation_id: id(17),
        },
        Command::SetHoldingPlan {
            holding_id: id(16),
            plan: Some(HoldingPlan {
                amount: 10_000,
                day: 5,
                start_date: date("2026-01-01"),
                end_date: Some(date("2030-12-31")),
                paused_from: Some(date("2026-12-28")),
            }),
        },
        Command::SetHoldingPlan {
            holding_id: id(16),
            plan: None,
        },
        Command::SkipHoldingInstallment {
            holding_id: id(16),
            date: date("2026-12-05"),
        },
        Command::ReopenHoldingInstallment {
            holding_id: id(16),
            date: date("2026-12-05"),
        },
    ]
}

/// With nothing optional.
fn plain_sale() -> HoldingOperation {
    HoldingOperation {
        operation_kind: OperationKind::Sell,
        date: date("2026-12-28"),
        quantity: decimal("2"),
        money: OperationMoney::Unit {
            price: decimal("136.42"),
        },
        fee: 0,
        note: None,
        external_ref: None,
    }
}

fn decimal(text: &str) -> ExactDecimal {
    ExactDecimal::parse(text).unwrap()
}

/// A loan's payers with every part: a fixed amount, a share, the rest.
fn payers() -> Vec<LoanPayer> {
    vec![
        LoanPayer {
            recurring_id: id(9),
            part: PayerPart::Fixed { amount: 79_000 },
        },
        LoanPayer {
            recurring_id: id(13),
            part: PayerPart::Share { bp: 2_500 },
        },
        LoanPayer {
            recurring_id: id(14),
            part: PayerPart::Rest,
        },
    ]
}

/// Three owners, 33,33% / 33,33% / 33,34%.
fn owner_shares() -> Vec<OwnerShare> {
    [("alice", 3_333), ("bob", 3_333), ("carol", 3_334)]
        .into_iter()
        .map(|(person, share_bp)| OwnerShare {
            person: person.to_string(),
            share_bp,
        })
        .collect()
}

/// `kind_name` writes by hand the tags serde derives: the same one for every
/// variant, serde's own list (the one it gives for a tag it does not know)
/// telling that none is missing here.
#[test]
fn every_kind_name_is_the_serde_tag() {
    let commands = every_command();
    for command in &commands {
        let tagged = serde_json::to_value(command).unwrap();
        assert_eq!(tagged["kind"], command.kind_name());
    }

    let unknown = serde_json::from_str::<Command>(r#"{"kind":"?"}"#)
        .unwrap_err()
        .to_string();
    let (_, listed) = unknown.split_once("expected one of ").unwrap();
    let mut tags: Vec<&str> = listed.split('`').skip(1).step_by(2).collect();
    let mut kinds: Vec<&str> = commands.iter().map(Command::kind_name).collect();
    tags.sort_unstable();
    kinds.sort_unstable();
    kinds.dedup();
    assert_eq!(kinds, tags);
}

#[test]
fn serialization_matches_the_golden_file() {
    let mut out = String::new();

    out.push_str("# every command\n");
    let commands = every_command();
    for command in &commands {
        writeln!(out, "{} => {}", command.kind_name(), round_tripped(command)).unwrap();
    }
    let envelope = CommandEnvelope::with_id(id(20), id(21), "alice", commands[3].clone());
    writeln!(out, "envelope => {}", round_tripped(&envelope)).unwrap();

    out.push_str("\n# occurred_at\n");
    for (label, instant) in instants() {
        // Offsets with seconds are written rounded to the minute, so they do
        // not read back as the same value: no round trip for them.
        let expense = Command::Expense(entry(instant));
        let text = if instant.offset_seconds() % 60 == 0 {
            round_tripped(&expense)
        } else {
            json(&expense)
        };
        writeln!(out, "{label} => {text}").unwrap();
        let patch = TransactionPatch {
            occurred_at: Some(instant),
            ..TransactionPatch::default()
        };
        writeln!(out, "{label} patch => {}", json(&patch)).unwrap();
    }

    out.push_str("\n# schedules\n");
    for (label, schedule) in schedules() {
        writeln!(out, "{label} => {}", round_tripped(&schedule)).unwrap();
    }

    out.push_str("\n# allocation lines\n");
    writeln!(out, "lines => {}", round_tripped(&allocation_lines())).unwrap();

    out.push_str("\n# loans\n");
    for (label, terms) in loan_terms() {
        writeln!(out, "terms {label} => {}", round_tripped(&terms)).unwrap();
    }
    for (label, event) in loan_events() {
        writeln!(out, "event {label} => {}", round_tripped(&event)).unwrap();
        let view = LoanEventView { id: id(12), event };
        writeln!(out, "event view {label} => {}", round_tripped(&view)).unwrap();
    }
    for installment in [
        LoanInstallment::Computed,
        LoanInstallment::Contract { amount: 70_000 },
    ] {
        writeln!(out, "installment => {}", round_tripped(&installment)).unwrap();
    }
    for payer in payers() {
        writeln!(out, "payer => {}", round_tripped(&payer)).unwrap();
    }
    writeln!(out, "owners => {}", round_tripped(&owner_shares())).unwrap();
    writeln!(
        out,
        "empty asset patch => {}",
        round_tripped(&AssetPatch::default())
    )
    .unwrap();
    writeln!(
        out,
        "empty holding patch => {}",
        round_tripped(&HoldingPatch::default())
    )
    .unwrap();

    check("commands.txt", &out);
}

// ---------------------------------------------------------------------------
// (b) deserialization
// ---------------------------------------------------------------------------

/// `occurred_at` texts a log could hold, canonical or not.
const DATE_TIME_TEXTS: [&str; 32] = [
    "2026-09-16T10:54:40+02:00",
    "2026-09-16T10:54:40Z",
    "2026-09-16T10:54:40z",
    "2026-09-16T10:54:40+00:00",
    "2026-09-16T10:54:40-00:00",
    "2026-09-16t10:54:40+02:00",
    "2026-09-16 10:54:40+02:00",
    "2026-09-16 10:54:40 +02:00",
    "2026-09-16T10:54:40+0200",
    "2026-09-16T10:54:40-0400",
    "2026-09-16T10:54:40+02",
    "2026-09-16T10:54:40UTC",
    "2026-09-16T10:54:40 UTC",
    "2026-09-16T10:54:40utc",
    "2026-09-16T10:54:40.5+02:00",
    "2026-09-16T10:54:40.25+02:00",
    "2026-09-16T10:54:40.123456789+02:00",
    "2026-09-16T10:54:40.1234567891+02:00",
    "2026-09-16T10:54:40,5+02:00",
    "2026-09-16T10:54+02:00",
    "2026-09-16T10:54:40",
    "2026-09-16",
    " 2026-09-16T10:54:40+02:00",
    "2026-09-16T10:54:40+02:00 ",
    "",
    "2026-02-29T10:54:40+02:00",
    "2026-09-16T24:00:00+02:00",
    "2026-09-16T10:54:40+24:00",
    "1880-05-01T10:00:00+00:50",
    "1969-12-31T23:59:59.5Z",
    "0001-01-01T00:00:00Z",
    "9999-12-30T12:00:00-04:00",
];

/// Date texts a log could hold.
const DATE_TEXTS: [&str; 14] = [
    "2026-09-01",
    "2026-9-1",
    "+2026-09-01",
    " 2026-09-01",
    "2026-09-01 ",
    "20260901",
    "2026-02-29",
    "2024-02-29",
    "2026-09-01T00:00:00",
    "2026/09/01",
    "0001-01-01",
    "1969-12-31",
    "9999-12-31",
    "",
];

fn read_back<T: Serialize + DeserializeOwned>(text: &str) -> String {
    match serde_json::from_str::<T>(text) {
        Ok(value) => format!("ok {}", json(&value)),
        Err(_) => "refused".to_string(),
    }
}

#[test]
fn deserialization_matches_the_golden_file() {
    let mut out = String::new();

    out.push_str("# occurred_at of an expense\n");
    for text in DATE_TIME_TEXTS {
        let command = format!(
            r#"{{"kind":"expense","amount":1,"wallet_id":null,"flow_id":null,"category":null,"note":null,"occurred_at":{}}}"#,
            json(&text)
        );
        writeln!(out, "{text:?} => {}", read_back::<Command>(&command)).unwrap();
    }

    out.push_str("\n# occurred_at of a patch\n");
    for text in DATE_TIME_TEXTS {
        let patch = format!(r#"{{"occurred_at":{}}}"#, json(&text));
        writeln!(out, "{text:?} => {}", read_back::<TransactionPatch>(&patch)).unwrap();
    }

    out.push_str("\n# period_date of a skip\n");
    for text in DATE_TEXTS {
        let command = format!(
            r#"{{"kind":"skip_recurring","recurring_id":"{}","period_date":{}}}"#,
            id(9),
            json(&text)
        );
        writeln!(out, "{text:?} => {}", read_back::<Command>(&command)).unwrap();
    }

    out.push_str("\n# start_date and end_date of a schedule\n");
    for text in DATE_TEXTS {
        let schedule = format!(
            r#"{{"frequency":{{"unit":"daily"}},"interval":1,"start_date":{0},"end_date":{0}}}"#,
            json(&text)
        );
        writeln!(out, "{text:?} => {}", read_back::<Schedule>(&schedule)).unwrap();
    }

    out.push_str("\n# date of a loan event\n");
    for text in DATE_TEXTS {
        let event = format!(
            r#"{{"event":"prepayment","date":{},"amount":1,"mode":"lower","fee":0}}"#,
            json(&text)
        );
        writeln!(out, "{text:?} => {}", read_back::<LoanEvent>(&event)).unwrap();
    }

    out.push_str("\n# fields left out\n");
    for text in [
        r#"{"kind":"expense","amount":1,"wallet_id":null,"flow_id":null,"category":null,"note":null}"#,
        r#"{"kind":"skip_recurring","recurring_id":"0192f0c8-0000-7000-8000-000000000009"}"#,
        r#"{"frequency":{"unit":"daily"},"interval":1,"start_date":"2026-01-01"}"#,
        r#"{"frequency":{"unit":"daily"},"interval":1,"start_date":"2026-01-01","end_date":null}"#,
        r#"{"frequency":{"unit":"daily"},"interval":1,"start_date":null,"end_date":null}"#,
    ] {
        let shown = if text.contains("\"kind\"") {
            read_back::<Command>(text)
        } else {
            read_back::<Schedule>(text)
        };
        writeln!(out, "{text} => {shown}").unwrap();
    }

    check("deserialize.txt", &out);
}

#[test]
fn equality_and_order_look_at_the_instant_only() {
    let rome = at("2026-09-16T10:54:40+02:00");
    let utc = at("2026-09-16T08:54:40Z");
    let new_york = at("2026-09-16T04:54:40-04:00");
    assert_eq!(rome, utc);
    assert_eq!(rome, new_york);
    assert_eq!(
        Command::Expense(entry(rome)),
        Command::Expense(entry(new_york))
    );
    assert_ne!(json(&rome), json(&utc));
    assert!(at("2026-09-16T10:54:40+02:00") < at("2026-09-16T09:54:40-00:00"));
    assert!(at("2026-09-16T10:54:41+02:00") > at("2026-09-16T04:54:40-04:00"));
    let mut sorted = [
        at("2026-09-16T12:00:00+05:30"),
        at("2026-09-16T06:00:00Z"),
        at("2026-09-16T05:00:00-04:00"),
        at("2026-09-16T07:00:00+02:00"),
    ];
    sorted.sort();
    let shown: Vec<String> = sorted.iter().map(json).collect();
    assert_eq!(
        shown,
        [
            "\"2026-09-16T07:00:00+02:00\"",
            "\"2026-09-16T06:00:00Z\"",
            "\"2026-09-16T12:00:00+05:30\"",
            "\"2026-09-16T05:00:00-04:00\"",
        ]
    );
    assert_eq!(rome.unix_seconds(), 1_789_548_880);
    assert_eq!(at("1969-12-31T23:59:59.5Z").unix_seconds(), -1);
    assert_eq!(
        at("1969-12-31T23:59:59.5Z")
            .local_time()
            .subsec_nanosecond(),
        500_000_000
    );
}

// ---------------------------------------------------------------------------
// (e) schedules
// ---------------------------------------------------------------------------

fn dates(list: &[Date]) -> String {
    let shown: Vec<String> = list.iter().map(ToString::to_string).collect();
    format!("[{}]", shown.join(", "))
}

#[test]
fn schedules_match_the_golden_file() {
    let schedule = |frequency, interval, start: &str, end: Option<&str>| Schedule {
        frequency,
        interval,
        start_date: date(start),
        end_date: end.map(date),
    };
    let mut cases = vec![
        ("daily", schedule(Frequency::Daily, 1, "2024-02-27", None)),
        (
            "daily x3",
            schedule(Frequency::Daily, 3, "2025-12-30", None),
        ),
        (
            "daily end",
            schedule(Frequency::Daily, 1, "2026-12-30", Some("2027-01-02")),
        ),
        (
            "monthly 29 leap",
            schedule(Frequency::Monthly { day: 29 }, 1, "2024-01-01", None),
        ),
        (
            "monthly 29 common",
            schedule(Frequency::Monthly { day: 29 }, 1, "2025-01-30", None),
        ),
        (
            "monthly 30",
            schedule(Frequency::Monthly { day: 30 }, 1, "2024-01-30", None),
        ),
        (
            "monthly 31",
            schedule(Frequency::Monthly { day: 31 }, 1, "2024-01-31", None),
        ),
        (
            "monthly 31 x2",
            schedule(Frequency::Monthly { day: 31 }, 2, "2023-12-01", None),
        ),
        (
            "monthly 31 x5",
            schedule(Frequency::Monthly { day: 31 }, 5, "2024-08-31", None),
        ),
        (
            "monthly 1 start after",
            schedule(Frequency::Monthly { day: 1 }, 1, "2025-12-02", None),
        ),
        (
            "monthly 31 end",
            schedule(
                Frequency::Monthly { day: 31 },
                1,
                "2026-01-01",
                Some("2026-04-29"),
            ),
        ),
        (
            "yearly feb 29",
            schedule(
                Frequency::Yearly { month: 2, day: 29 },
                1,
                "2023-03-01",
                None,
            ),
        ),
        (
            "yearly feb 29 x4",
            schedule(
                Frequency::Yearly { month: 2, day: 29 },
                4,
                "2024-02-29",
                None,
            ),
        ),
        (
            "yearly dec 31",
            schedule(
                Frequency::Yearly { month: 12, day: 31 },
                1,
                "2026-12-31",
                None,
            ),
        ),
        (
            "yearly start after",
            schedule(
                Frequency::Yearly { month: 1, day: 15 },
                1,
                "2026-01-16",
                None,
            ),
        ),
        (
            "yearly end",
            schedule(
                Frequency::Yearly { month: 6, day: 30 },
                2,
                "2020-01-01",
                Some("2026-06-30"),
            ),
        ),
        (
            "end on start",
            schedule(
                Frequency::Monthly { day: 15 },
                1,
                "2026-03-15",
                Some("2026-03-15"),
            ),
        ),
        (
            "end before first",
            schedule(
                Frequency::Monthly { day: 15 },
                1,
                "2026-03-16",
                Some("2026-04-14"),
            ),
        ),
        (
            "pre-1970",
            schedule(Frequency::Monthly { day: 31 }, 1, "1969-10-31", None),
        ),
        (
            "year 0001",
            schedule(
                Frequency::Yearly { month: 2, day: 29 },
                1,
                "0001-01-01",
                None,
            ),
        ),
        (
            "year 9999",
            schedule(
                Frequency::Monthly { day: 31 },
                1,
                "9999-10-01",
                Some("9999-12-31"),
            ),
        ),
        (
            "year 9999 weekly",
            schedule(
                Frequency::Weekly { weekday: 5 },
                1,
                "9999-12-01",
                Some("9999-12-31"),
            ),
        ),
        (
            "invalid weekday",
            schedule(Frequency::Weekly { weekday: 8 }, 1, "2026-01-01", None),
        ),
        (
            "invalid interval",
            schedule(Frequency::Daily, 0, "2026-01-01", None),
        ),
    ];
    for weekday in 1..=7 {
        cases.push((
            "weekly",
            schedule(Frequency::Weekly { weekday }, 1, "2025-12-29", None),
        ));
    }
    cases.push((
        "weekly x2 end",
        schedule(
            Frequency::Weekly { weekday: 3 },
            2,
            "2025-12-25",
            Some("2026-02-25"),
        ),
    ));

    let todays = [
        date("2024-02-29"),
        date("2025-12-31"),
        date("2026-01-01"),
        date("2026-03-01"),
    ];

    let mut out = String::new();
    for (label, schedule) in cases {
        writeln!(out, "## {label} {}", json(&schedule)).unwrap();
        let first = schedule.first_occurrence();
        writeln!(
            out,
            "first => {}",
            first.map_or("none".to_string(), |d| d.to_string())
        )
        .unwrap();
        let listed: Vec<Date> = schedule.occurrences().take(14).collect();
        writeln!(out, "occurrences => {}", dates(&listed)).unwrap();
        let from = match schedule.occurrences_from(date("2026-01-01"), 4) {
            Ok(list) => dates(&list),
            Err(err) => format!("err {err}"),
        };
        writeln!(out, "from 2026-01-01 => {from}").unwrap();
        for today in todays {
            writeln!(
                out,
                "due_until {today} => {}",
                dates(&schedule.due_until(today))
            )
            .unwrap();
        }
        // Every day around the listed occurrences: `is_occurrence` must name
        // exactly those.
        let start = schedule
            .start_date
            .yesterday()
            .unwrap_or(schedule.start_date);
        let last = listed.last().copied().unwrap_or(schedule.start_date);
        let window: Vec<Date> = start
            .series(1.day())
            .take_while(|d| *d <= last)
            .filter(|d| schedule.is_occurrence(*d))
            .collect();
        assert_eq!(window, listed, "{label}");
        let probes = [
            date("2024-02-28"),
            date("2024-02-29"),
            date("2025-02-28"),
            date("2026-02-28"),
            date("2026-03-31"),
            date("2028-02-29"),
            date("9999-12-31"),
        ];
        let hits: Vec<Date> = probes
            .into_iter()
            .filter(|d| schedule.is_occurrence(*d))
            .collect();
        writeln!(out, "is_occurrence probes => {}", dates(&hits)).unwrap();
        out.push('\n');
    }
    check("schedules.txt", &out);
}

// ---------------------------------------------------------------------------
// (f) quick add
// ---------------------------------------------------------------------------

#[test]
fn quick_add_dates_match_the_golden_file() {
    let specs = [
        ("today", DateSpec::Today),
        ("yesterday", DateSpec::Yesterday),
        ("-1d", DateSpec::DaysAgo(1)),
        ("-31d", DateSpec::DaysAgo(31)),
        ("-365d", DateSpec::DaysAgo(365)),
        ("-366d", DateSpec::DaysAgo(366)),
        ("31/12", DateSpec::DayMonth { day: 31, month: 12 }),
        ("01/01", DateSpec::DayMonth { day: 1, month: 1 }),
        ("02/01", DateSpec::DayMonth { day: 2, month: 1 }),
        ("30/01", DateSpec::DayMonth { day: 30, month: 1 }),
        ("31/01", DateSpec::DayMonth { day: 31, month: 1 }),
        ("01/02", DateSpec::DayMonth { day: 1, month: 2 }),
        ("29/02", DateSpec::DayMonth { day: 29, month: 2 }),
        ("12/03", DateSpec::DayMonth { day: 12, month: 3 }),
        ("30/11", DateSpec::DayMonth { day: 30, month: 11 }),
        ("01/12", DateSpec::DayMonth { day: 1, month: 12 }),
        ("31/04", DateSpec::DayMonth { day: 31, month: 4 }),
        ("2024-02-29", DateSpec::Date(date("2024-02-29"))),
    ];
    let todays = [
        "2025-12-01",
        "2025-12-31",
        "2026-01-01",
        "2026-01-02",
        "2026-01-31",
        "2026-03-01",
        "2028-02-29",
        "2029-03-10",
        "1970-01-01",
        "0001-01-01",
    ];
    let mut out = String::from("# DateSpec::resolve\n");
    for today in todays {
        let today = date(today);
        for (label, spec) in specs {
            let shown = match spec.resolve(today) {
                Ok(day) => day.to_string(),
                Err(err) => format!("err {err}"),
            };
            writeln!(out, "{today} {label} => {shown}").unwrap();
        }
    }

    // The resolved command keeps the wall-clock time, fraction and offset of
    // `now` on the resolved day.
    out.push_str("\n# resolve_quick_add occurred_at\n");
    let mut core = Core::open_in_memory().unwrap();
    let vault = core
        .execute(CommandEnvelope::with_id(
            id(30),
            id(30),
            "alice",
            Command::CreateVault {
                name: "Casa".to_string(),
                currency: Currency::Eur,
            },
        ))
        .unwrap()
        .result_id
        .unwrap();
    for (n, name) in [(31, "Conto"), (32, "Contanti")] {
        core.execute(CommandEnvelope::with_id(
            id(n),
            vault,
            "alice",
            Command::CreateWallet {
                name: name.to_string(),
                opening_balance: 0,
                occurred_at: at("2025-01-01T00:00:00Z"),
            },
        ))
        .unwrap();
    }
    let nows = [
        at("2026-01-01T00:30:00.123+05:30"),
        at("2026-01-01T23:59:59.999999999-04:00"),
        at("2025-12-31T23:00:00Z"),
        at("2028-02-29T12:00:00+01:00"),
        at("2026-03-29T02:30:00+01:00"),
        at("1970-01-01T00:00:00.5+01:00"),
        at_offset("2026-01-01T08:00:00", 2996),
    ];
    let lines = [
        ("no date", None),
        ("yesterday", Some(DateSpec::Yesterday)),
        ("-2d", Some(DateSpec::DaysAgo(2))),
        ("31/12", Some(DateSpec::DayMonth { day: 31, month: 12 })),
        ("02/01", Some(DateSpec::DayMonth { day: 2, month: 1 })),
        ("29/02", Some(DateSpec::DayMonth { day: 29, month: 2 })),
    ];
    for now in nows {
        for (label, spec) in lines {
            let parsed = QuickAdd::Entry {
                kind: TransactionKind::Expense,
                amount: 100,
                note: None,
                category: None,
                wallet: Some("Conto".to_string()),
                flow: None,
                date: spec,
                person: None,
            };
            let entry =
                core.resolve_quick_add(vault, &parsed, now, &QuickAddDefaults::default(), &[]);
            let transfer = QuickAdd::TransferWallet {
                amount: 100,
                from: "Conto".to_string(),
                to: "Contanti".to_string(),
                note: None,
                date: spec,
            };
            let transfer =
                core.resolve_quick_add(vault, &transfer, now, &QuickAddDefaults::default(), &[]);
            let shown =
                |resolved: Result<sparagne_core::quick_add::ResolvedQuickAdd, _>| match resolved {
                    Ok(resolved) => json(&resolved.command.occurred_at().unwrap()),
                    Err(err) => format!("err {err}"),
                };
            writeln!(
                out,
                "{} {label} => entry {} transfer {}",
                json(&now),
                shown(entry),
                shown(transfer)
            )
            .unwrap();
        }
    }
    check("quick_add.txt", &out);
}

// ---------------------------------------------------------------------------
// (g) a log replayed end to end
// ---------------------------------------------------------------------------

/// A database file that is removed when dropped.
struct TempDb(PathBuf);

impl TempDb {
    fn new(tag: &str) -> Self {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        Self(std::env::temp_dir().join(format!(
            "sparagne-golden-{tag}-{}-{nanos}.sqlite",
            std::process::id()
        )))
    }
}

impl Drop for TempDb {
    fn drop(&mut self) {
        for suffix in ["", "-wal", "-shm"] {
            let mut path = self.0.clone().into_os_string();
            path.push(suffix);
            let _ = std::fs::remove_file(path);
        }
    }
}

/// Columns the engine fills with the wall clock of the device: masked.
const CLOCK_COLUMNS: [&str; 3] = ["created_at", "voided_at", "archived_at"];

/// Every table of the database at `path`, by name, its rows sorted.
fn dump_tables(path: &PathBuf) -> String {
    let conn = rusqlite::Connection::open(path).unwrap();
    let mut tables: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    tables.retain(|name| !name.starts_with("sqlite_"));
    let mut out = String::new();
    for table in tables {
        let mut stmt = conn.prepare(&format!("SELECT * FROM {table}")).unwrap();
        let columns: Vec<String> = stmt.column_names().map(str::to_string).collect();
        let mut rows: Vec<String> = stmt
            .query_map([], |row| {
                let mut cells = Vec::new();
                for (i, column) in columns.iter().enumerate() {
                    let value = row.get_ref(i)?;
                    let cell = match value {
                        rusqlite::types::ValueRef::Null => "NULL".to_string(),
                        _ if CLOCK_COLUMNS.contains(&column.as_str()) => "<clock>".to_string(),
                        rusqlite::types::ValueRef::Integer(n) => n.to_string(),
                        rusqlite::types::ValueRef::Real(x) => format!("{x:?}"),
                        rusqlite::types::ValueRef::Text(text) => {
                            format!("{:?}", String::from_utf8_lossy(text))
                        }
                        rusqlite::types::ValueRef::Blob(bytes) => match Uuid::from_slice(bytes) {
                            Ok(uuid) => uuid.to_string(),
                            Err(_) => format!("blob:{bytes:02x?}"),
                        },
                    };
                    cells.push(format!("{column}={cell}"));
                }
                Ok(cells.join(" "))
            })
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        rows.sort();
        writeln!(out, "## {table} ({} rows)", rows.len()).unwrap();
        for row in rows {
            writeln!(out, "{row}").unwrap();
        }
        out.push('\n');
    }
    out
}

/// What the app reads back of the dated fields, on fixed days.
fn dump_views(core: &Core, vaults: &[Uuid]) -> String {
    let mut out = String::new();
    let filter = TransactionFilter {
        include_voided: true,
        include_transfers: true,
        ..TransactionFilter::default()
    };
    for vault in vaults {
        let Ok(page) = core.list_transactions(*vault, &filter, 1000, None) else {
            writeln!(out, "## vault {vault}: gone").unwrap();
            continue;
        };
        writeln!(out, "## vault {vault}").unwrap();
        for tx in page.items {
            writeln!(
                out,
                "transaction {} {:?} occurred_at={} unix={} amount={} voided={}",
                tx.id,
                tx.kind,
                json(&tx.occurred_at),
                tx.occurred_at.unix_seconds(),
                tx.amount,
                tx.voided
            )
            .unwrap();
        }
        for today in [date("2025-03-15"), date("2025-12-31"), date("2026-02-28")] {
            for pending in core.pending_recurring(*vault, today).unwrap() {
                writeln!(
                    out,
                    "pending recurring on {today} {} => {}",
                    pending.template.id,
                    dates(&pending.due)
                )
                .unwrap();
            }
            if let Some(pending) = core.pending_allocation(*vault, today).unwrap() {
                writeln!(
                    out,
                    "pending allocation on {today} => {} missed={}",
                    pending.period_date, pending.missed
                )
                .unwrap();
            }
            for loan in core.loan_overview(*vault, today).unwrap() {
                writeln!(
                    out,
                    "loan on {today} {} => residual={} paid={}/{} next_due={:?} end={:?} registered={:?}",
                    loan.loan_id,
                    loan.residual,
                    loan.paid_count,
                    loan.total_count,
                    loan.next_due.map(|d| d.to_string()),
                    loan.end_date.map(|d| d.to_string()),
                    loan.registered_months
                )
                .unwrap();
            }
        }
        for loan in core.loans(*vault).unwrap() {
            let schedule = core.loan_schedule(*vault, loan.id).unwrap();
            let rows: Vec<String> = schedule
                .rows
                .iter()
                .take(14)
                .map(|row| format!("{}:{}:{}", row.number, row.due_date, row.payment))
                .collect();
            writeln!(
                out,
                "schedule {} => rows={} first=[{}] last={}",
                loan.id,
                schedule.rows.len(),
                rows.join(", "),
                schedule
                    .rows
                    .last()
                    .map_or("none".to_string(), |row| row.due_date.to_string())
            )
            .unwrap();
        }
        out.push('\n');
    }
    out
}

#[test]
fn a_replayed_log_matches_the_golden_dump_and_serializes_byte_for_byte() {
    let fixture = std::fs::read_to_string(golden_path("log.jsonl")).unwrap();
    let envelopes: Vec<CommandEnvelope> = fixture
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    let mut vaults: Vec<Uuid> = Vec::new();
    for envelope in &envelopes {
        if !vaults.contains(&envelope.vault_id) {
            vaults.push(envelope.vault_id);
        }
    }

    let db = TempDb::new("replay");
    {
        let mut core = Core::open(&db.0).unwrap();
        for envelope in &envelopes {
            core.execute(envelope.clone())
                .unwrap_or_else(|err| panic!("{}: {err}", envelope.id));
        }

        // The log, serialized again, is the fixture byte for byte.
        let mut again = String::new();
        for vault in &vaults {
            for record in core.commands_since(*vault, 0).unwrap() {
                again.push_str(&json(&record.envelope));
                again.push('\n');
            }
        }
        assert!(
            again == fixture,
            "the log does not serialize back to the fixture"
        );

        check("log_views.txt", &dump_views(&core, &vaults));
    }

    let dump = dump_tables(&db.0);
    // The payload column is the command's JSON exactly as the fixture has it.
    for envelope in &envelopes {
        let payload = format!("payload={:?}", json(&envelope.command));
        assert!(dump.contains(&payload), "{payload}");
    }
    check("log_dump.txt", &dump);
}
