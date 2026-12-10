//! Invariants of a loan paid by several templates, written against the
//! contract (the docs of `PayerPart`, `LoanPayer`, `PayerOverview`,
//! `LoanOverview` and `LinkedInstallment`, the commands, the schema) before
//! the rules existed: which lists `SetLoanPayers` takes, how one installment
//! splits among the payers, what each payer is said to have recorded, and
//! that a version 6 file migrates to what its log replays to. Everything
//! goes through the public API; the split is read from
//! `Core::linked_installments` and compared with a model written here from
//! the rules alone.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{sync::other_vault, *};
use jiff::civil::Date;
use rusqlite::Connection;
use sparagne_core::{
    Command, Core, DomainError, RecurringPatch, TransactionKind, TransactionPatch,
    loan::{
        LinkedInstallment, LoanOverview, LoanPayer, LoanSchedule, LoanTerms, LoanWarning,
        MAX_LOAN_AMOUNT, MAX_PAYERS, PayerOverview, PayerPart, PrepaymentMode,
    },
};
use uuid::Uuid;

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

/// xorshift64*, seeded once per test: the cases are the same on every run.
struct Gen(u64);

impl Gen {
    const fn new(seed: u64) -> Self {
        Self((seed << 1) | 1)
    }

    fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    /// Uniform in `lo..=hi`.
    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        let span = u64::try_from(hi - lo).unwrap() + 1;
        lo + i64::try_from(self.next_u64() % span).unwrap()
    }

    fn chance(&mut self, percent: i64) -> bool {
        self.range(0, 99) < percent
    }

    fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = usize::try_from(self.range(0, i64::try_from(i).unwrap())).unwrap();
            items.swap(i, j);
        }
    }
}

fn u32_of(value: i64) -> u32 {
    u32::try_from(value).unwrap()
}

const SHARE: fn(u32) -> PayerPart = |bp| PayerPart::Share { bp };
const FIXED: fn(i64) -> PayerPart = |amount| PayerPart::Fixed { amount };
const REST: PayerPart = PayerPart::Rest;

fn pays(recurring_id: Uuid, part: PayerPart) -> LoanPayer {
    LoanPayer { recurring_id, part }
}

fn set_payers(loan_id: Uuid, payers: &[LoanPayer]) -> Command {
    Command::SetLoanPayers {
        loan_id,
        payers: payers.to_vec(),
    }
}

fn link(loan_id: Uuid, recurring_id: Option<Uuid>) -> Command {
    Command::SetLoanRecurring {
        loan_id,
        recurring_id,
    }
}

/// A monthly expense template of `amount` on `day_of_month` from `start`.
fn template(amount: i64, day_of_month: u8, start: Date) -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::Expense,
        amount,
        wallet_id: None,
        flow_id: None,
        category: Some("Mutuo".to_string()),
        note: None,
        schedule: monthly_from(day_of_month, start),
        owner: None,
        to_wallet_id: None,
    }
}

/// `count` expense templates on the 5th from 2026-01-01.
fn templates(fx: &mut Fx, count: usize) -> Vec<Uuid> {
    (0..count)
        .map(|_| fx.id(template(10_000, 5, day(2026, 1, 1))))
        .collect()
}

/// A loan of one installment of exactly `due`, on 2026-01-31, no fee.
fn one_installment(due: i64) -> LoanTerms {
    loan_terms(due, 0, 1, day(2026, 1, 31))
}

/// 12 installments of 1.010,20 (1.007,70 + 2,50 of fee) from `first_due`:
/// the real mortgage's installment on a loan short enough to read.
fn twelve_of_1010_20(first_due: Date) -> LoanTerms {
    LoanTerms {
        installment_fee: 250,
        ..loan_terms(12 * 100_770, 0, 12, first_due)
    }
}

fn schedule_of(fx: &Fx, loan_id: Uuid) -> LoanSchedule {
    fx.core.loan_schedule(fx.vault, loan_id).unwrap()
}

fn linked(fx: &Fx) -> Vec<LinkedInstallment> {
    fx.core.linked_installments(fx.vault).unwrap()
}

fn payers_of(fx: &Fx, loan_id: Uuid) -> Vec<LoanPayer> {
    loans_of(fx)
        .into_iter()
        .find(|loan| loan.id == loan_id)
        .unwrap()
        .payers
}

fn overview_of(fx: &Fx, loan_id: Uuid, today: Date) -> LoanOverview {
    fx.core
        .loan_overview(fx.vault, today)
        .unwrap()
        .into_iter()
        .find(|overview| overview.loan_id == loan_id)
        .unwrap()
}

/// The stub every command not written yet answers with.
fn is_stub(err: &DomainError) -> bool {
    *err == DomainError::InvalidCommand("not implemented".to_string())
}

/// Runs `cmd` expecting a refusal on its merits: not the stub's, never a
/// storage error (the unique index on the payers must not surface), and
/// leaving the loans and the log as they were.
#[track_caller]
fn refused(fx: &mut Fx, cmd: Command) -> DomainError {
    let loans = loans_of(fx);
    let seq = fx.core.last_seq(fx.vault).unwrap();
    let err = fx
        .try_run(cmd.clone())
        .expect_err(&format!("accepted: {cmd:?}"));
    assert!(!is_stub(&err), "not implemented: {cmd:?}");
    assert!(
        !matches!(err, DomainError::Storage(_)),
        "storage error {err:?} for {cmd:?}"
    );
    assert_eq!(loans_of(fx), loans);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
    err
}

/// The rules of `PayerPart`, as a model: the fixed parts in order, each at
/// most what is left; the shares of what the fixed parts left, rounded
/// down; the rest to the `Rest`, or without one a cent each to the largest
/// remainders, ties to the earlier payer.
fn model_parts(due: i64, parts: &[PayerPart]) -> Vec<i64> {
    let mut out = vec![0_i64; parts.len()];
    let mut left = due;
    for (index, part) in parts.iter().enumerate() {
        if let PayerPart::Fixed { amount } = part {
            out[index] = (*amount).min(left);
            left -= out[index];
        }
    }
    let base = i128::from(left);
    let mut remainders: Vec<(i128, usize)> = Vec::new();
    for (index, part) in parts.iter().enumerate() {
        if let PayerPart::Share { bp } = part {
            let exact = base * i128::from(*bp);
            out[index] = i64::try_from(exact / 10_000).unwrap();
            left -= out[index];
            remainders.push((exact % 10_000, index));
        }
    }
    if let Some(rest) = parts.iter().position(|part| *part == REST) {
        out[rest] = left;
    } else {
        remainders.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
        for (_, index) in remainders.iter().take(usize::try_from(left).unwrap()) {
            out[*index] += 1;
        }
    }
    out
}

fn fixed_total(parts: &[PayerPart]) -> i64 {
    parts
        .iter()
        .map(|part| match part {
            PayerPart::Fixed { amount } => *amount,
            PayerPart::Share { .. } | PayerPart::Rest => 0,
        })
        .sum()
}

fn fixed_warnings(warnings: &[LoanWarning]) -> Vec<LoanWarning> {
    warnings
        .iter()
        .copied()
        .filter(|warning| matches!(warning, LoanWarning::FixedPartsAboveInstallment { .. }))
        .collect()
}

/// The parts the core gives a loan of one installment of `due` paid as
/// `parts` say, with the overview's warnings about the fixed parts.
fn split(due: i64, parts: &[PayerPart]) -> (Vec<i64>, Vec<LoanWarning>) {
    let mut fx = setup();
    let ids = templates(&mut fx, parts.len());
    let loan = fx.id(loan_cmd("Mutuo", one_installment(due)));
    let rows = schedule_of(&fx, loan).rows;
    assert_eq!(
        rows.iter().map(|row| row.payment).collect::<Vec<_>>(),
        vec![due]
    );
    let payers: Vec<LoanPayer> = ids
        .iter()
        .zip(parts)
        .map(|(id, part)| pays(*id, *part))
        .collect();
    fx.run(set_payers(loan, &payers));
    let rows = linked(&fx);
    assert_eq!(
        rows.iter()
            .map(|row| (row.recurring_id, row.due_date))
            .collect::<Vec<_>>(),
        ids.iter()
            .map(|id| (*id, day(2026, 1, 31)))
            .collect::<Vec<_>>()
    );
    let warnings = fixed_warnings(&overview_of(&fx, loan, day(2026, 1, 1)).warnings);
    (rows.iter().map(|row| row.amount).collect(), warnings)
}

// ---------------------------------------------------------------------------
// The wire
// ---------------------------------------------------------------------------

/// The part is tagged by `type`, snake case, and a `Rest` carries nothing
/// else: what a log line of `set_loan_payers` looks like.
#[test]
fn a_payers_command_is_tagged_by_kind_and_each_part_by_type() {
    let (loan, a, b, c) = (
        Uuid::from_u128(1),
        Uuid::from_u128(2),
        Uuid::from_u128(3),
        Uuid::from_u128(4),
    );
    let command = set_payers(
        loan,
        &[pays(a, FIXED(79_000)), pays(b, SHARE(2_500)), pays(c, REST)],
    );
    let json = serde_json::json!({
        "kind": "set_loan_payers",
        "loan_id": loan,
        "payers": [
            { "recurring_id": a, "part": { "type": "fixed", "amount": 79_000 } },
            { "recurring_id": b, "part": { "type": "share", "bp": 2_500 } },
            { "recurring_id": c, "part": { "type": "rest" } },
        ],
    });
    assert_eq!(serde_json::to_value(&command).unwrap(), json);
    assert_eq!(serde_json::from_value::<Command>(json).unwrap(), command);
    assert_eq!(command.kind_name(), "set_loan_payers");
    assert_eq!(command.occurred_at(), None);
    assert!(command.named_people().is_empty());
}

// ---------------------------------------------------------------------------
// Which lists are taken
// ---------------------------------------------------------------------------

#[test]
fn a_list_is_kept_in_its_order_and_replaces_the_one_before() {
    let mut fx = setup();
    let t = templates(&mut fx, 4);
    let mutuo = fx.id(loan_cmd("Mutuo", twelve_of_1010_20(day(2026, 1, 31))));
    let cucina = fx.id(loan_cmd("Cucina", one_installment(50_000)));

    let first = [pays(t[0], FIXED(79_000)), pays(t[1], REST)];
    assert_eq!(fx.run(set_payers(mutuo, &first)).result_id, None);
    assert_eq!(payers_of(&fx, mutuo), first);
    assert!(payers_of(&fx, cucina).is_empty());

    // A template of the list may stay in the next one; the one left out is
    // free for another loan.
    let second = [pays(t[1], SHARE(2_500)), pays(t[2], SHARE(7_500))];
    fx.run(set_payers(mutuo, &second));
    assert_eq!(payers_of(&fx, mutuo), second);
    fx.run(set_payers(cucina, &[pays(t[0], REST)]));
    assert_eq!(payers_of(&fx, cucina), [pays(t[0], REST)]);

    // The same list again changes nothing and is accepted.
    fx.run(set_payers(mutuo, &second));
    assert_eq!(payers_of(&fx, mutuo), second);

    // An empty list leaves nobody, twice over.
    fx.run(set_payers(mutuo, &[]));
    fx.run(set_payers(mutuo, &[]));
    assert!(payers_of(&fx, mutuo).is_empty());
    assert!(overview_of(&fx, mutuo, day(2026, 6, 30)).payers.is_empty());
    assert!(linked(&fx).iter().all(|row| row.recurring_id == t[0]));

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(copy.loans(fx.vault).unwrap(), loans_of(&fx));
    assert_eq!(copy.linked_installments(fx.vault).unwrap(), linked(&fx));
}

#[test]
fn the_parts_of_a_list_must_be_one_of_the_two_valid_shapes() {
    let mut fx = setup();
    let t = templates(&mut fx, 9);
    let loan = fx.id(loan_cmd("Mutuo", one_installment(101_020)));
    let list = |parts: &[PayerPart]| -> Vec<LoanPayer> {
        t.iter()
            .zip(parts)
            .map(|(id, part)| pays(*id, *part))
            .collect()
    };

    let refused_shapes: Vec<Vec<PayerPart>> = vec![
        // More than one rest.
        vec![REST, REST],
        vec![FIXED(100), REST, REST],
        // Without a rest: shares only, summing to exactly 100%.
        vec![FIXED(100)],
        vec![FIXED(100), SHARE(10_000)],
        vec![FIXED(50_000), FIXED(51_020)],
        vec![SHARE(9_999)],
        vec![SHARE(10_001)],
        vec![SHARE(5_000), SHARE(4_999)],
        vec![SHARE(5_000), SHARE(5_001)],
        vec![SHARE(3_333), SHARE(3_333), SHARE(3_333)],
        // With a rest: the shares stay below 100%.
        vec![SHARE(10_000), REST],
        vec![SHARE(6_000), SHARE(4_000), REST],
        vec![SHARE(6_000), SHARE(4_001), REST],
        vec![FIXED(100), SHARE(10_000), REST],
        // Each part on its own.
        vec![SHARE(0), REST],
        vec![SHARE(0), SHARE(10_000)],
        vec![FIXED(0), REST],
        vec![FIXED(-1), REST],
        vec![FIXED(MAX_LOAN_AMOUNT + 1), REST],
        vec![FIXED(i64::MAX), REST],
        vec![SHARE(u32::MAX), REST],
        // Nine payers.
        [vec![SHARE(1_000); 8], vec![REST]].concat(),
        [vec![FIXED(100); 8], vec![REST]].concat(),
        [vec![SHARE(1_000); 8], vec![SHARE(2_000)]].concat(),
    ];
    for parts in refused_shapes {
        refused(&mut fx, set_payers(loan, &list(&parts)));
    }
    assert!(payers_of(&fx, loan).is_empty());

    let accepted_shapes: Vec<Vec<PayerPart>> = vec![
        vec![REST],
        vec![SHARE(10_000)],
        vec![SHARE(5_000), SHARE(5_000)],
        vec![SHARE(3_333), SHARE(3_333), SHARE(3_334)],
        vec![SHARE(1), SHARE(9_999)],
        vec![FIXED(79_000), REST],
        vec![REST, FIXED(79_000)],
        vec![FIXED(1), REST],
        vec![FIXED(MAX_LOAN_AMOUNT), REST],
        vec![SHARE(9_999), REST],
        vec![SHARE(1), REST],
        vec![FIXED(100), SHARE(2_500), REST, SHARE(2_500), FIXED(200)],
        // Eight payers, with and without a rest.
        [vec![SHARE(1_000); 7], vec![REST]].concat(),
        [vec![FIXED(100); 7], vec![REST]].concat(),
        vec![SHARE(1_250); 8],
    ];
    assert_eq!(MAX_PAYERS, 8);
    for parts in accepted_shapes {
        let payers = list(&parts);
        fx.run(set_payers(loan, &payers));
        assert_eq!(payers_of(&fx, loan), payers, "{parts:?}");
    }
}

#[test]
fn a_payer_is_an_active_expense_template_of_the_vault_paying_no_other_loan() {
    let mut fx = setup();
    let t = templates(&mut fx, 4);
    let mutuo = fx.id(loan_cmd("Mutuo", one_installment(101_020)));
    let cucina = fx.id(loan_cmd("Cucina", one_installment(50_000)));
    let vecchio = fx.id(loan_cmd("Vecchio", one_installment(10_000)));
    fx.run(set_payers(cucina, &[pays(t[2], REST)]));
    fx.run(set_payers(vecchio, &[pays(t[3], REST)]));
    fx.run(Command::ArchiveLoan { loan_id: vecchio });

    let salary = fx.id(Command::CreateRecurring {
        transaction_kind: TransactionKind::Income,
        amount: 200_000,
        wallet_id: None,
        flow_id: None,
        category: None,
        note: None,
        schedule: monthly_from(27, day(2026, 1, 1)),
        owner: None,
        to_wallet_id: None,
    });
    let archived = fx.id(template(10_000, 5, day(2026, 1, 1)));
    fx.run(Command::ArchiveRecurring {
        recurring_id: archived,
    });
    let (elsewhere, _) = other_vault(&mut fx.core);
    let foreign_template = run(
        &mut fx.core,
        elsewhere,
        template(10_000, 5, day(2026, 1, 1)),
    )
    .result_id
    .unwrap();
    let foreign_loan = run(
        &mut fx.core,
        elsewhere,
        loan_cmd("Altro", one_installment(10_000)),
    )
    .result_id
    .unwrap();

    for bad in [
        Uuid::now_v7(),
        foreign_template,
        salary,
        archived,
        // Paying another loan, an archived one included.
        t[2],
        t[3],
    ] {
        refused(&mut fx, set_payers(mutuo, &[pays(bad, REST)]));
        // One bad payer refuses the whole list.
        refused(
            &mut fx,
            set_payers(mutuo, &[pays(t[0], FIXED(100)), pays(bad, REST)]),
        );
    }
    // The same template twice.
    for twice in [
        [pays(t[0], FIXED(100)), pays(t[0], REST)],
        [pays(t[0], SHARE(5_000)), pays(t[0], SHARE(5_000))],
    ] {
        refused(&mut fx, set_payers(mutuo, &twice));
    }

    // The loan: of the vault, and active.
    let good = [pays(t[0], REST)];
    assert_eq!(
        refused(&mut fx, set_payers(Uuid::now_v7(), &good)),
        DomainError::NotFound("loan".to_string())
    );
    assert_eq!(
        refused(&mut fx, set_payers(foreign_loan, &good)),
        DomainError::NotFound("loan".to_string())
    );
    refused(&mut fx, set_payers(vecchio, &good));
    refused(&mut fx, set_payers(vecchio, &[]));

    // The archived loan kept its payer all along.
    assert_eq!(payers_of(&fx, vecchio), [pays(t[3], REST)]);
    fx.run(set_payers(mutuo, &good));
    assert_eq!(payers_of(&fx, mutuo), good);
}

/// `CreateLoan.recurring_id` and `SetLoanRecurring` stay what they were on
/// the wire and mean one payer taking every installment whole, or nobody.
#[test]
fn the_old_link_is_one_payer_taking_the_rest() {
    let mut fx = setup();
    let t = templates(&mut fx, 2);
    let loan = fx.id(Command::CreateLoan {
        name: "Mutuo".to_string(),
        note: None,
        terms: twelve_of_1010_20(day(2026, 1, 31)),
        recurring_id: Some(t[0]),
    });
    assert_eq!(payers_of(&fx, loan), [pays(t[0], REST)]);
    let rows = linked(&fx);
    assert_eq!(rows.len(), 12);
    assert!(
        rows.iter()
            .all(|row| row.recurring_id == t[0] && row.amount == 101_020)
    );

    fx.run(link(loan, Some(t[1])));
    assert_eq!(payers_of(&fx, loan), [pays(t[1], REST)]);
    fx.run(link(loan, None));
    assert!(payers_of(&fx, loan).is_empty());
    assert!(linked(&fx).is_empty());
}

#[test]
fn the_old_link_replaces_a_longer_list_and_frees_its_templates() {
    let mut fx = setup();
    let t = templates(&mut fx, 3);
    let mutuo = fx.id(loan_cmd("Mutuo", one_installment(101_020)));
    let cucina = fx.id(loan_cmd("Cucina", one_installment(50_000)));
    let both = [pays(t[0], FIXED(79_000)), pays(t[1], REST)];

    fx.run(set_payers(mutuo, &both));
    // One of its own payers: it alone is left, taking the rest.
    fx.run(link(mutuo, Some(t[0])));
    assert_eq!(payers_of(&fx, mutuo), [pays(t[0], REST)]);
    fx.run(set_payers(cucina, &[pays(t[1], REST)]));

    fx.run(set_payers(cucina, &[]));
    fx.run(set_payers(mutuo, &both));
    fx.run(link(mutuo, Some(t[2])));
    assert_eq!(payers_of(&fx, mutuo), [pays(t[2], REST)]);

    fx.run(set_payers(mutuo, &both));
    fx.run(link(mutuo, None));
    assert!(payers_of(&fx, mutuo).is_empty());
    fx.run(set_payers(cucina, &both));

    // And the old link sees a payer of a longer list as taken.
    refused(&mut fx, link(mutuo, Some(t[1])));
    refused(
        &mut fx,
        Command::CreateLoan {
            name: "Auto".to_string(),
            note: None,
            terms: one_installment(10_000),
            recurring_id: Some(t[0]),
        },
    );
}

/// Archiving a template that pays a loan is allowed, and the loan keeps it
/// as a payer.
#[test]
fn a_template_that_pays_a_loan_may_be_archived_and_stays_its_payer() {
    let mut fx = setup();
    let t = templates(&mut fx, 1);
    let loan = fx.id(loan_cmd("Mutuo", one_installment(101_020)));
    fx.run(link(loan, Some(t[0])));
    fx.run(Command::ArchiveRecurring { recurring_id: t[0] });
    assert_eq!(payers_of(&fx, loan), [pays(t[0], REST)]);
    assert_eq!(
        overview_of(&fx, loan, day(2026, 6, 30))
            .payers
            .iter()
            .map(|payer| payer.recurring_id)
            .collect::<Vec<_>>(),
        t
    );
}

/// A list that keeps an archived payer while the others change is taken;
/// an archived template that does not pay the loan yet is still refused.
#[test]
fn a_list_may_keep_an_archived_payer_of_the_loan() {
    let mut fx = setup();
    let t = templates(&mut fx, 3);
    let loan = fx.id(loan_cmd("Mutuo", one_installment(101_020)));
    fx.run(set_payers(
        loan,
        &[pays(t[0], FIXED(79_000)), pays(t[1], REST)],
    ));
    fx.run(Command::ArchiveRecurring { recurring_id: t[1] });
    fx.run(Command::ArchiveRecurring { recurring_id: t[2] });

    let kept = [pays(t[0], FIXED(80_000)), pays(t[1], REST)];
    fx.run(set_payers(loan, &kept));
    assert_eq!(payers_of(&fx, loan), kept);
    refused(
        &mut fx,
        set_payers(loan, &[pays(t[0], FIXED(80_000)), pays(t[2], REST)]),
    );
    // Taken off, it is a template like any other archived one.
    fx.run(set_payers(loan, &[pays(t[0], REST)]));
    refused(
        &mut fx,
        set_payers(loan, &[pays(t[0], FIXED(80_000)), pays(t[1], REST)]),
    );
    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.loans(fx.vault).unwrap(),
        fx.core.loans(fx.vault).unwrap()
    );
}

// ---------------------------------------------------------------------------
// How one installment splits
// ---------------------------------------------------------------------------

/// Matteo's standing order of 790,00 and Elisa paying what is left of
/// 1.010,20: 220,20, on every due date, each on its own template.
#[test]
fn a_fixed_790_and_the_rest_of_1010_20_are_790_00_and_220_20() {
    let mut fx = setup();
    let matteo = fx.id(template(79_000, 16, day(2026, 1, 1)));
    let elisa = fx.id(template(101_020, 5, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo casa", twelve_of_1010_20(day(2026, 1, 31))));
    fx.run(set_payers(
        loan,
        &[pays(matteo, FIXED(79_000)), pays(elisa, REST)],
    ));

    let rows = schedule_of(&fx, loan).rows;
    assert_eq!(rows.len(), 12);
    let expected: Vec<LinkedInstallment> = rows
        .iter()
        .flat_map(|row| {
            assert_eq!(row.payment + row.fee, 101_020);
            [(matteo, 79_000), (elisa, 22_020)].map(|(recurring_id, amount)| LinkedInstallment {
                recurring_id,
                // The loan's due date, whatever day the template is on.
                due_date: row.due_date,
                amount,
            })
        })
        .collect();
    assert_eq!(linked(&fx), expected);
    assert!(fixed_warnings(&overview_of(&fx, loan, day(2026, 6, 30)).warnings).is_empty());

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(copy.linked_installments(fx.vault).unwrap(), expected);
}

#[test]
fn the_parts_follow_the_rules_to_the_cent() {
    let cases: Vec<(i64, Vec<PayerPart>, Vec<i64>)> = vec![
        (101_020, vec![FIXED(79_000), REST], vec![79_000, 22_020]),
        // The order of the list never changes what a fixed part or the rest
        // takes.
        (101_020, vec![REST, FIXED(79_000)], vec![22_020, 79_000]),
        (777, vec![REST], vec![777]),
        (10_000, vec![SHARE(10_000)], vec![10_000]),
        // Shares alone: the cents left go to the largest remainders.
        (
            100,
            vec![SHARE(3_333), SHARE(3_333), SHARE(3_334)],
            vec![33, 33, 34],
        ),
        (
            100,
            vec![SHARE(3_334), SHARE(3_333), SHARE(3_333)],
            vec![34, 33, 33],
        ),
        // A tie goes to the earlier payer.
        (101, vec![SHARE(5_000), SHARE(5_000)], vec![51, 50]),
        (1, vec![SHARE(2_500); 4], vec![1, 0, 0, 0]),
        (3, vec![SHARE(2_500); 4], vec![1, 1, 1, 0]),
        (
            2,
            vec![SHARE(3_333), SHARE(3_333), SHARE(3_334)],
            vec![1, 0, 1],
        ),
        // With a rest the shares round down and the rest takes the cents.
        (101, vec![SHARE(5_000), REST], vec![50, 51]),
        (101, vec![REST, SHARE(5_000)], vec![51, 50]),
        (
            100,
            vec![SHARE(3_333), SHARE(3_333), REST],
            vec![33, 33, 34],
        ),
        (1, vec![SHARE(9_999), REST], vec![0, 1]),
        (999, vec![SHARE(1), REST], vec![0, 999]),
        // A share is of what the fixed parts leave.
        (
            100_000,
            vec![FIXED(30_000), SHARE(5_000), REST],
            vec![30_000, 35_000, 35_000],
        ),
        (
            101,
            vec![FIXED(1), SHARE(5_000), SHARE(2_500), REST],
            vec![1, 50, 25, 25],
        ),
        (
            101,
            vec![SHARE(5_000), REST, FIXED(1), SHARE(2_500)],
            vec![50, 25, 1, 25],
        ),
        // Fixed parts that take exactly the installment.
        (100, vec![FIXED(100), REST], vec![100, 0]),
        (
            100,
            vec![FIXED(40), FIXED(60), SHARE(5_000), REST],
            vec![40, 60, 0, 0],
        ),
    ];
    for (due, parts, expected) in cases {
        assert_eq!(model_parts(due, &parts), expected, "the model, {parts:?}");
        let (amounts, warnings) = split(due, &parts);
        assert_eq!(amounts, expected, "{due} as {parts:?}");
        assert!(warnings.is_empty(), "{due} as {parts:?}: {warnings:?}");
    }
}

/// Fixed parts above the installment are cut to it in the payers' order,
/// whoever comes after gets nothing, and the overview says so: a warning,
/// never a refusal.
#[test]
fn fixed_parts_above_the_installment_are_cut_and_warned_about() {
    let cases: Vec<(i64, Vec<PayerPart>, Vec<i64>)> = vec![
        (100, vec![FIXED(150), REST], vec![100, 0]),
        (100, vec![FIXED(101), REST], vec![100, 0]),
        (100, vec![FIXED(150), SHARE(5_000), REST], vec![100, 0, 0]),
        (100, vec![FIXED(60), FIXED(60), REST], vec![60, 40, 0]),
        (100, vec![REST, FIXED(60), FIXED(60)], vec![0, 60, 40]),
        (
            100,
            vec![FIXED(60), SHARE(5_000), FIXED(60), FIXED(60), REST],
            vec![60, 0, 40, 0, 0],
        ),
    ];
    for (due, parts, expected) in cases {
        assert_eq!(model_parts(due, &parts), expected, "the model, {parts:?}");
        let (amounts, warnings) = split(due, &parts);
        assert_eq!(amounts, expected, "{due} as {parts:?}");
        assert_eq!(
            warnings,
            vec![LoanWarning::FixedPartsAboveInstallment { number: 1 }],
            "{due} as {parts:?}"
        );
    }
}

/// The warning names the first installment the fixed parts exceed: here the
/// last one, smaller than the others.
#[test]
fn the_warning_names_the_first_installment_the_fixed_parts_exceed() {
    let mut fx = setup();
    let t = templates(&mut fx, 2);
    // 1.000,00 in three contract installments of 400,00: 400, 400, 200.
    let loan = fx.id(loan_cmd(
        "Auto",
        LoanTerms {
            installment: sparagne_core::loan::LoanInstallment::Contract { amount: 40_000 },
            ..loan_terms(100_000, 0, 3, day(2026, 1, 31))
        },
    ));
    let rows = schedule_of(&fx, loan).rows;
    assert_eq!(
        rows.iter().map(|row| row.payment).collect::<Vec<_>>(),
        vec![40_000, 40_000, 20_000]
    );
    fx.run(set_payers(
        loan,
        &[pays(t[0], FIXED(30_000)), pays(t[1], REST)],
    ));
    assert_eq!(
        linked(&fx).iter().map(|row| row.amount).collect::<Vec<_>>(),
        vec![30_000, 10_000, 30_000, 10_000, 20_000, 0]
    );
    for today in [day(2026, 1, 1), day(2026, 12, 31)] {
        assert_eq!(
            fixed_warnings(&overview_of(&fx, loan, today).warnings),
            vec![LoanWarning::FixedPartsAboveInstallment { number: 3 }]
        );
    }
    // The schedule itself knows nothing of the payers.
    assert!(fixed_warnings(&schedule_of(&fx, loan).warnings).is_empty());
}

/// After a rate change the fixed payer still pays its amount; only the
/// share and the rest move, and only on the installments after the change.
#[test]
fn a_rate_change_moves_only_the_shares_and_the_rest() {
    let mut fx = setup();
    let t = templates(&mut fx, 3);
    let loan = fx.id(loan_cmd(
        "Mutuo",
        LoanTerms {
            installment_fee: 250,
            ..loan_terms(20_000_000, 30_000, 300, day(2026, 1, 15))
        },
    ));
    let parts = [FIXED(50_000), SHARE(2_500), REST];
    fx.run(set_payers(
        loan,
        &[
            pays(t[0], parts[0]),
            pays(t[1], parts[1]),
            pays(t[2], parts[2]),
        ],
    ));
    let before = linked(&fx);
    let change = day(2027, 1, 15);
    fx.run(event_cmd(loan, rate_change(change, 45_000)));
    let after = linked(&fx);
    let rows = schedule_of(&fx, loan).rows;
    assert_eq!(after.len(), rows.len() * 3);

    let mut moved = 0;
    for (row, three) in rows.iter().zip(after.chunks(3)) {
        let due = row.payment + row.fee;
        assert_eq!(
            three.iter().map(|part| part.amount).collect::<Vec<_>>(),
            model_parts(due, &parts)
        );
        assert_eq!(three.iter().map(|part| part.amount).sum::<i64>(), due);
        if due >= 50_000 {
            assert_eq!(three[0].amount, 50_000, "installment {}", row.number);
        }
        let old: Vec<&LinkedInstallment> = before
            .iter()
            .filter(|part| part.due_date == row.due_date)
            .collect();
        if row.due_date <= change {
            assert_eq!(old, three.iter().collect::<Vec<_>>());
        } else if old.len() == 3 && old[2].amount != three[2].amount {
            assert_eq!(old[0].amount, three[0].amount);
            moved += 1;
        }
    }
    assert!(moved > 200, "the rest moved on {moved} installments only");
}

/// Any valid list on any loan: one row per payer and due date, in the
/// schedule's order then the payers', never negative, a fixed part never
/// above its amount, and the parts of a due date summing to payment + fee.
#[test]
fn generated_lists_split_every_installment_of_generated_loans() {
    let mut rng = Gen::new(0x5EED_0A1E);
    for case in 0..80 {
        let mut fx = setup();
        let months = rng.range(1, 48);
        let terms = LoanTerms {
            installment_fee: if rng.chance(50) { rng.range(1, 500) } else { 0 },
            ..loan_terms(
                rng.range(100_000, 30_000_000),
                u32_of(rng.range(0, 120_000)),
                u32_of(months),
                day(2026, 1, i8::try_from(rng.range(1, 28)).unwrap()),
            )
        };
        let loan = fx.id(loan_cmd("Mutuo", terms));
        let nominal = schedule_of(&fx, loan).rows;
        if nominal.len() > 3 && rng.chance(60) {
            let at =
                usize::try_from(rng.range(0, i64::try_from(nominal.len()).unwrap() - 2)).unwrap();
            fx.run(event_cmd(
                loan,
                rate_change(nominal[at].due_date, u32_of(rng.range(0, 150_000))),
            ));
        }
        if nominal.len() > 3 && rng.chance(30) {
            let at =
                usize::try_from(rng.range(0, i64::try_from(nominal.len()).unwrap() - 2)).unwrap();
            let mode = if rng.chance(50) {
                PrepaymentMode::Lower
            } else {
                PrepaymentMode::Shorten
            };
            fx.run(event_cmd(
                loan,
                prepayment(
                    nominal[at].due_date,
                    rng.range(1, terms.principal / 2),
                    mode,
                ),
            ));
        }
        let rows = schedule_of(&fx, loan).rows;
        let typical = nominal[0].payment + nominal[0].fee;
        let parts = generated_parts(&mut rng, typical);
        let ids = templates(&mut fx, parts.len());
        let payers: Vec<LoanPayer> = ids
            .iter()
            .zip(&parts)
            .map(|(id, part)| pays(*id, *part))
            .collect();
        fx.run(set_payers(loan, &payers));

        let listed = linked(&fx);
        assert_eq!(listed.len(), rows.len() * parts.len(), "case {case}");
        let mut first_above = None;
        for (row, group) in rows.iter().zip(listed.chunks(parts.len())) {
            let due = row.payment + row.fee;
            let context = format!("case {case}, installment {}, {parts:?}", row.number);
            assert_eq!(
                group
                    .iter()
                    .map(|part| (part.recurring_id, part.due_date))
                    .collect::<Vec<_>>(),
                ids.iter().map(|id| (*id, row.due_date)).collect::<Vec<_>>(),
                "{context}"
            );
            let amounts: Vec<i64> = group.iter().map(|part| part.amount).collect();
            assert_eq!(amounts.iter().sum::<i64>(), due, "{context}");
            assert!(amounts.iter().all(|amount| *amount >= 0), "{context}");
            for (amount, part) in amounts.iter().zip(&parts) {
                if let PayerPart::Fixed { amount: fixed } = part {
                    assert!(amount <= fixed, "{context}");
                }
            }
            assert_eq!(amounts, model_parts(due, &parts), "{context}");
            if first_above.is_none() && fixed_total(&parts) > due {
                first_above = Some(row.number);
            }
        }
        let expected: Vec<LoanWarning> = first_above
            .map(|number| LoanWarning::FixedPartsAboveInstallment { number })
            .into_iter()
            .collect();
        assert_eq!(
            fixed_warnings(&overview_of(&fx, loan, day(2026, 6, 30)).warnings),
            expected,
            "case {case}, {parts:?}"
        );
    }
}

/// A valid list of 1..=8 parts for an installment around `typical`: with a
/// rest (any fixed parts, shares below 100%) or shares alone summing to
/// 100%, shuffled.
fn generated_parts(rng: &mut Gen, typical: i64) -> Vec<PayerPart> {
    let count = rng.range(1, 8);
    let mut parts = Vec::new();
    if rng.chance(60) {
        let fixed = rng.range(0, count - 1);
        let shares = rng.range(0, count - 1 - fixed);
        for _ in 0..fixed {
            // Sometimes above the installment on purpose.
            let top = if rng.chance(15) {
                typical * 2
            } else {
                typical / 2
            };
            parts.push(FIXED(rng.range(1, top.max(1))));
        }
        let mut room = 9_999_i64;
        for left in (0..shares).rev() {
            let bp = rng.range(1, room - left);
            room -= bp;
            parts.push(SHARE(u32_of(bp)));
        }
        parts.push(REST);
    } else {
        let mut room = 10_000_i64;
        for left in (0..count).rev() {
            let bp = if left == 0 {
                room
            } else {
                rng.range(1, room - left)
            };
            room -= bp;
            parts.push(SHARE(u32_of(bp)));
        }
    }
    rng.shuffle(&mut parts);
    parts
}

/// The generator gives only lists the contract calls valid, of every shape.
#[test]
fn the_generator_gives_valid_lists_of_both_shapes() {
    let mut rng = Gen::new(7);
    let (mut with_rest, mut shares_only, mut eight) = (0, 0, 0);
    for _ in 0..2_000 {
        let parts = generated_parts(&mut rng, 100_000);
        assert!((1..=MAX_PAYERS).contains(&parts.len()));
        let rests = parts.iter().filter(|part| **part == REST).count();
        let shares: u32 = parts
            .iter()
            .map(|part| match part {
                PayerPart::Share { bp } => {
                    assert!(*bp >= 1);
                    *bp
                }
                PayerPart::Fixed { amount } => {
                    assert!((1..=MAX_LOAN_AMOUNT).contains(amount));
                    0
                }
                PayerPart::Rest => 0,
            })
            .sum();
        if rests == 1 {
            assert!(shares < 10_000);
            with_rest += 1;
        } else {
            assert_eq!((rests, shares, fixed_total(&parts)), (0, 10_000, 0));
            shares_only += 1;
        }
        eight += usize::from(parts.len() == MAX_PAYERS);
        // The model never loses or makes a cent, and never goes below zero.
        for due in [0, 1, 99, 101_020] {
            let amounts = model_parts(due, &parts);
            assert_eq!(amounts.iter().sum::<i64>(), due);
            assert!(amounts.iter().all(|amount| *amount >= 0));
        }
    }
    assert!(with_rest > 500 && shares_only > 500 && eight > 50);
}

// ---------------------------------------------------------------------------
// What each payer recorded
// ---------------------------------------------------------------------------

fn execute(fx: &mut Fx, recurring_id: Uuid, period: Date, amount: Option<i64>) -> Uuid {
    fx.id(execute_recurring_cmd(recurring_id, period, amount))
}

fn skip(fx: &mut Fx, recurring_id: Uuid, period: Date) {
    fx.run(Command::SkipRecurring {
        recurring_id,
        period_date: period,
    });
}

fn move_to_day(fx: &mut Fx, recurring_id: Uuid, day_of_month: u8, start: Date) {
    fx.run(Command::UpdateRecurring {
        recurring_id,
        patch: RecurringPatch {
            schedule: Some(monthly_from(day_of_month, start)),
            ..RecurringPatch::default()
        },
    });
}

fn recorded(recurring_id: Uuid, registered_count: u32, registered_amount: i64) -> PayerOverview {
    PayerOverview {
        recurring_id,
        registered_count,
        registered_amount,
    }
}

#[test]
fn a_loan_without_payers_has_nothing_registered() {
    let mut fx = setup();
    let loan = fx.id(loan_cmd("Mutuo", twelve_of_1010_20(day(2026, 1, 31))));
    let overview = overview_of(&fx, loan, day(2026, 3, 31));
    assert!(overview.payers.is_empty());
    assert_eq!(overview.registered_months, None);
    assert_eq!(overview.registered_amount, 0);
    assert_eq!(overview.due_amount, 3 * 101_020);
    assert_eq!(overview_of(&fx, loan, day(2026, 1, 30)).due_amount, 0);
    assert_eq!(
        overview_of(&fx, loan, day(2027, 6, 30)).due_amount,
        12 * 101_020
    );
}

/// Two payers on different days of the month, as in the real vault: each is
/// counted on its own runs, by the month of the period, with the amount its
/// rows carry today.
#[test]
fn each_payer_counts_its_live_runs_by_month_with_the_rows_own_amounts() {
    let mut fx = setup();
    let matteo = fx.id(template(79_000, 16, day(2025, 12, 1)));
    let elisa = fx.id(template(101_020, 5, day(2025, 12, 1)));
    let loan = fx.id(loan_cmd("Mutuo casa", twelve_of_1010_20(day(2026, 1, 31))));
    fx.run(set_payers(
        loan,
        &[pays(matteo, FIXED(79_000)), pays(elisa, REST)],
    ));

    // Elisa: December is before the loan's first month; January carries its
    // part; February is recorded at the template's amount and edited down;
    // March is recorded and voided; April is skipped.
    execute(&mut fx, elisa, day(2025, 12, 5), Some(22_020));
    execute(&mut fx, elisa, day(2026, 1, 5), Some(22_020));
    let february = execute(&mut fx, elisa, day(2026, 2, 5), None);
    fx.run(Command::UpdateTransaction {
        transaction_id: february,
        patch: TransactionPatch {
            amount: Some(22_020),
            ..TransactionPatch::default()
        },
    });
    let march = execute(&mut fx, elisa, day(2026, 3, 5), Some(22_020));
    fx.run(Command::VoidTransaction {
        transaction_id: march,
    });
    skip(&mut fx, elisa, day(2026, 4, 5));
    // Matteo: January to March on the 16th.
    for month in 1..=3 {
        execute(&mut fx, matteo, day(2026, month, 16), None);
    }

    let on = |fx: &Fx, today| overview_of(fx, loan, today);
    let april = on(&fx, day(2026, 4, 30));
    assert_eq!(
        april.payers,
        vec![recorded(matteo, 3, 237_000), recorded(elisa, 2, 44_040)]
    );
    assert_eq!(april.registered_amount, 281_040);
    assert_eq!(april.due_amount, 4 * 101_020);
    // January and February: in March Elisa's row is voided.
    assert_eq!(april.registered_months, Some(2));
    assert_eq!(april.paid_count, 4);

    let february_end = on(&fx, day(2026, 2, 28));
    assert_eq!(
        february_end.payers,
        vec![recorded(matteo, 2, 158_000), recorded(elisa, 2, 44_040)]
    );
    assert_eq!(february_end.registered_months, Some(2));
    assert_eq!(february_end.due_amount, 2 * 101_020);

    // By month: on January 10th the run of the 5th counts although the
    // loan's first due date is the 31st, and so does the one of the 16th.
    let january = on(&fx, day(2026, 1, 10));
    assert_eq!(
        january.payers,
        vec![recorded(matteo, 1, 79_000), recorded(elisa, 1, 22_020)]
    );
    // The amount recorded is over the months of the installments due, like
    // the amount due: nothing of nothing before the first one.
    assert_eq!((january.registered_amount, january.due_amount), (0, 0));
    // Before the loan's first month nothing counts.
    let december = on(&fx, day(2025, 12, 31));
    assert_eq!(
        december.payers,
        vec![recorded(matteo, 0, 0), recorded(elisa, 0, 0)]
    );
    assert_eq!(december.registered_months, Some(0));
    assert_eq!((december.registered_amount, december.due_amount), (0, 0));

    let copy = replayed(&fx.core, fx.vault);
    assert_eq!(
        copy.loan_overview(fx.vault, day(2026, 4, 30)).unwrap(),
        fx.core.loan_overview(fx.vault, day(2026, 4, 30)).unwrap()
    );
}

/// The real vault's history: runs recorded on the 5th, then the template
/// moved to the 16th. The old periods are no longer dates of its schedule
/// and are counted all the same, by their month.
#[test]
fn runs_recorded_before_the_template_changed_day_still_count() {
    let mut fx = setup();
    let matteo = fx.id(template(79_000, 5, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo casa", twelve_of_1010_20(day(2026, 1, 31))));
    fx.run(link(loan, Some(matteo)));
    for month in 1..=3 {
        execute(&mut fx, matteo, day(2026, month, 5), None);
    }
    move_to_day(&mut fx, matteo, 16, day(2026, 1, 1));
    for month in 1..=3 {
        skip(&mut fx, matteo, day(2026, month, 16));
    }
    execute(&mut fx, matteo, day(2026, 4, 16), None);

    let overview = overview_of(&fx, loan, day(2026, 4, 30));
    assert_eq!(overview.payers, vec![recorded(matteo, 4, 316_000)]);
    assert_eq!(overview.registered_months, Some(4));
    assert_eq!(overview.registered_amount, 316_000);
}

/// A month recorded twice by one payer is two runs and one month.
#[test]
fn two_runs_in_one_month_are_one_registered_month() {
    let mut fx = setup();
    let payer = fx.id(template(50_000, 5, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo", twelve_of_1010_20(day(2026, 1, 20))));
    fx.run(link(loan, Some(payer)));
    execute(&mut fx, payer, day(2026, 1, 5), None);
    move_to_day(&mut fx, payer, 16, day(2026, 1, 1));
    execute(&mut fx, payer, day(2026, 1, 16), Some(51_020));

    let overview = overview_of(&fx, loan, day(2026, 1, 31));
    assert_eq!(overview.payers, vec![recorded(payer, 2, 101_020)]);
    assert_eq!(overview.registered_months, Some(1));
}

/// A month is registered when every payer recorded it, so with payers
/// missing different months it is fewer than any payer's own count.
#[test]
fn a_month_is_registered_only_when_every_payer_recorded_it() {
    let mut fx = setup();
    let a = fx.id(template(50_000, 5, day(2026, 1, 1)));
    let b = fx.id(template(50_000, 20, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo", twelve_of_1010_20(day(2026, 1, 31))));
    fx.run(set_payers(
        loan,
        &[pays(a, SHARE(5_000)), pays(b, SHARE(5_000))],
    ));
    for month in [1, 2, 3] {
        execute(&mut fx, a, day(2026, month, 5), Some(50_510));
    }
    for month in [2, 3, 4] {
        execute(&mut fx, b, day(2026, month, 20), Some(50_510));
    }
    let overview = overview_of(&fx, loan, day(2026, 4, 30));
    assert_eq!(
        overview.payers,
        vec![recorded(a, 3, 151_530), recorded(b, 3, 151_530)]
    );
    assert_eq!(overview.registered_months, Some(2));
    assert_eq!(overview.registered_amount, 303_060);

    // A payer that recorded nothing leaves no month registered.
    let c = fx.id(template(1_000, 1, day(2026, 1, 1)));
    fx.run(set_payers(
        loan,
        &[
            pays(a, SHARE(5_000)),
            pays(b, SHARE(2_500)),
            pays(c, SHARE(2_500)),
        ],
    ));
    let overview = overview_of(&fx, loan, day(2026, 4, 30));
    assert_eq!(
        overview.payers,
        vec![
            recorded(a, 3, 151_530),
            recorded(b, 3, 151_530),
            recorded(c, 0, 0)
        ]
    );
    assert_eq!(overview.registered_months, Some(0));
}

/// Whatever the payers recorded, skipped, voided or edited: the overview's
/// amount is the payers' sum, each payer's is the sum of its live rows in
/// the months counted, and no more months are registered than the payer
/// that recorded the fewest runs has.
#[test]
fn generated_histories_add_up() {
    let mut rng = Gen::new(0xC0FFEE);
    for case in 0..40 {
        let mut fx = setup();
        let first_due = day(2026, 3, i8::try_from(rng.range(1, 28)).unwrap());
        let loan = fx.id(loan_cmd("Mutuo", twelve_of_1010_20(first_due)));
        let count = usize::try_from(rng.range(1, 4)).unwrap();
        let days: Vec<i8> = (0..count)
            .map(|_| i8::try_from(rng.range(1, 28)).unwrap())
            .collect();
        let ids: Vec<Uuid> = days
            .iter()
            .map(|d| fx.id(template(10_000, u8::try_from(*d).unwrap(), day(2026, 1, 1))))
            .collect();
        let mut payers: Vec<LoanPayer> = ids.iter().map(|id| pays(*id, FIXED(10_000))).collect();
        payers[0].part = REST;
        fx.run(set_payers(loan, &payers));

        // (payer, month, live amount) of every run from January to October.
        let mut runs: Vec<(usize, i8, i64)> = Vec::new();
        for (index, id) in ids.iter().enumerate() {
            for month in 1..=10_i8 {
                let period = day(2026, month, days[index]);
                match rng.range(0, 9) {
                    0 | 1 => skip(&mut fx, *id, period),
                    2 => {}
                    3 => {
                        let row = execute(&mut fx, *id, period, None);
                        fx.run(Command::VoidTransaction {
                            transaction_id: row,
                        });
                    }
                    4 => {
                        let row = execute(&mut fx, *id, period, None);
                        let amount = rng.range(1, 90_000);
                        fx.run(Command::UpdateTransaction {
                            transaction_id: row,
                            patch: TransactionPatch {
                                amount: Some(amount),
                                ..TransactionPatch::default()
                            },
                        });
                        runs.push((index, month, amount));
                    }
                    _ => {
                        let amount = rng.range(1, 90_000);
                        execute(&mut fx, *id, period, Some(amount));
                        runs.push((index, month, amount));
                    }
                }
            }
        }

        // The last day of a month: by then its installment is due, whatever
        // day the loan is on.
        let last_month = i8::try_from(rng.range(1, 11)).unwrap();
        let today = day(2026, last_month, 1).last_of_month();
        let overview = overview_of(&fx, loan, today);
        let counted = |index: usize| {
            runs.iter().filter(move |(payer, month, _)| {
                *payer == index && (3..=last_month).contains(month)
            })
        };
        let expected: Vec<PayerOverview> = ids
            .iter()
            .enumerate()
            .map(|(index, id)| {
                recorded(
                    *id,
                    u32::try_from(counted(index).count()).unwrap(),
                    counted(index).map(|(_, _, amount)| amount).sum(),
                )
            })
            .collect();
        assert_eq!(overview.payers, expected, "case {case}");
        assert_eq!(
            overview.registered_amount,
            expected
                .iter()
                .map(|payer| payer.registered_amount)
                .sum::<i64>(),
            "case {case}"
        );
        let months = (3..=last_month)
            .filter(|month| (0..count).all(|index| counted(index).any(|(_, m, _)| m == month)))
            .count();
        assert_eq!(
            overview.registered_months,
            Some(u32::try_from(months).unwrap()),
            "case {case}"
        );
        let fewest = expected.iter().map(|payer| payer.registered_count).min();
        assert!(overview.registered_months <= fewest, "case {case}");
        assert!(
            overview.registered_months <= Some(overview.paid_count),
            "case {case}"
        );
        assert_eq!(
            overview.due_amount,
            i64::from(overview.paid_count) * 101_020,
            "case {case}"
        );
    }
}

// ---------------------------------------------------------------------------
// Version 6 files
// ---------------------------------------------------------------------------

/// The loan tables as version 6 had them.
const VERSION_6_LOANS: &str = "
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

/// A version 6 file, with loans linked at creation, linked later, moved,
/// unlinked and archived, migrates to exactly what its log replays to: each
/// link one payer taking the rest.
#[test]
fn a_version_6_file_migrates_to_what_its_log_replays_to() {
    let db = TempDb::new("payers");
    let today = day(2026, 6, 30);
    let (vault, log, linked_at_creation, moved, kept) = {
        let mut core = Core::open(db.path()).unwrap();
        let vault = create_vault(&mut core, "alice", "Casa");
        run(&mut core, vault, wallet_cmd("Cash", 0));
        let mut fx = Fx {
            unallocated: core.snapshot(vault).unwrap().unallocated_flow_id,
            wallet: Uuid::nil(),
            core,
            vault,
        };
        let t = templates(&mut fx, 4);
        let linked_at_creation = fx.id(Command::CreateLoan {
            name: "Mutuo".to_string(),
            note: None,
            // Due on the templates' own day: the runs count whether they
            // are matched by date or by month.
            terms: twelve_of_1010_20(day(2026, 1, 5)),
            recurring_id: Some(t[0]),
        });
        fx.run(loan_cmd("Senza", one_installment(10_000)));
        let moved = fx.id(loan_cmd(
            "Cucina",
            loan_terms(1_000_000, 29_595, 24, day(2026, 1, 20)),
        ));
        fx.run(link(moved, Some(t[1])));
        fx.run(link(moved, Some(t[2])));
        let unlinked = fx.id(Command::CreateLoan {
            name: "Auto".to_string(),
            note: None,
            terms: one_installment(50_000),
            recurring_id: Some(t[1]),
        });
        fx.run(link(unlinked, None));
        let archived = fx.id(loan_cmd("Vecchio", one_installment(20_000)));
        fx.run(link(archived, Some(t[3])));
        fx.run(Command::ArchiveLoan { loan_id: archived });
        fx.run(event_cmd(
            linked_at_creation,
            prepayment(day(2026, 3, 31), 100_000, PrepaymentMode::Lower),
        ));
        for month in 1..=4 {
            execute(&mut fx, t[0], day(2026, month, 5), Some(22_020));
        }
        skip(&mut fx, t[0], day(2026, 5, 5));
        execute(&mut fx, t[2], day(2026, 2, 5), None);
        (
            vault,
            fx.core.commands_since(vault, 0).unwrap(),
            linked_at_creation,
            moved,
            [t[0], t[2], t[3]],
        )
    };

    // What version 6 left on disk: the link as a column of the loan, no
    // payers, no homes, no owners, no transfer destination.
    {
        let conn = Connection::open(db.path()).unwrap();
        conn.execute_batch(&format!(
            "CREATE TABLE loans_kept AS
                 SELECT l.*, (SELECT p.recurring_id FROM loan_payers p WHERE p.loan_id = l.id)
                     AS recurring_id
                 FROM loans l;
             CREATE TABLE events_kept AS SELECT * FROM loan_events;
             DROP TABLE loan_payers;
             DROP TABLE loan_events;
             DROP TABLE loans;
             DROP TABLE assets;
             {VERSION_6_LOANS}
             INSERT INTO loans
                 (id, vault_id, name, note, principal, annual_rate_ppm, months, first_due,
                  installment, upfront_fees, installment_fee, recurring_id, archived_at,
                  created_by, created_at)
                 SELECT id, vault_id, name, note, principal, annual_rate_ppm, months, first_due,
                        installment, upfront_fees, installment_fee, recurring_id, archived_at,
                        created_by, created_at
                 FROM loans_kept;
             INSERT INTO loan_events (id, loan_id, date, kind, payload, created_by, created_at)
                 SELECT id, loan_id, date, kind, payload, created_by, created_at FROM events_kept;
             DROP TABLE loans_kept;
             DROP TABLE events_kept;
             ALTER TABLE recurring_templates DROP COLUMN to_wallet_id;
             PRAGMA user_version = 6;"
        ))
        .unwrap();
        let links: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM loans WHERE recurring_id IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(links, 3);
    }

    let migrated = Core::open(db.path()).unwrap();
    assert_eq!(migrated.commands_since(vault, 0).unwrap(), log);
    let fresh = replayed(&migrated, vault);
    let loans = migrated.loans(vault).unwrap();
    assert_eq!(loans, fresh.loans(vault).unwrap());
    assert_eq!(
        migrated.linked_installments(vault).unwrap(),
        fresh.linked_installments(vault).unwrap()
    );
    assert_eq!(
        migrated.loan_overview(vault, today).unwrap(),
        fresh.loan_overview(vault, today).unwrap()
    );
    assert_eq!(
        migrated.list_recurring(vault, true).unwrap(),
        fresh.list_recurring(vault, true).unwrap()
    );

    let payers: Vec<(&str, Vec<LoanPayer>)> = loans
        .iter()
        .map(|loan| (loan.name.as_str(), loan.payers.clone()))
        .collect();
    assert_eq!(
        payers,
        vec![
            ("Auto", vec![]),
            ("Cucina", vec![pays(kept[1], REST)]),
            ("Mutuo", vec![pays(kept[0], REST)]),
            ("Senza", vec![]),
            ("Vecchio", vec![pays(kept[2], REST)]),
        ]
    );
    let overviews = migrated.loan_overview(vault, today).unwrap();
    let mutuo = overviews
        .iter()
        .find(|overview| overview.loan_id == linked_at_creation)
        .unwrap();
    assert_eq!(mutuo.payers, vec![recorded(kept[0], 4, 88_080)]);
    let cucina = overviews
        .iter()
        .find(|overview| overview.loan_id == moved)
        .unwrap();
    assert_eq!(cucina.payers, vec![recorded(kept[1], 1, 10_000)]);
}
