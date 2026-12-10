//! Acceptance tests for loans: the seven commands, what each refuses (a
//! refusal leaves the loans and the log as they were), the link to a
//! recurring template, archiving, events, the log replayed, a deleted vault,
//! an installment recorded with its own amount, and the queries the
//! Patrimonio tab reads, worked out from the schedule.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use common::{sync::other_vault, *};
use jiff::civil::Date;
use rusqlite::Connection;
use sparagne_core::{
    AssetKind, AssetPatch, Command, CommandEnvelope, Core, DomainError, OwnerShare, RunOutcome,
    TransactionKind,
    loan::{
        LinkedInstallment, LoanEvent, LoanEventView, LoanInstallment, LoanOverview, LoanPatch,
        LoanPayer, LoanTerms, LoanView, LoanWarning, MAX_LOAN_AMOUNT, MAX_MONTHS, MAX_RATE_PPM,
        PayerOverview, PayerPart, PrepaymentMode,
    },
};
use uuid::Uuid;

/// 200,000.00 at 3% in 300 months from 2026-01-15, the last due on
/// 2050-12-15.
fn mortgage() -> LoanTerms {
    loan_terms(20_000_000, 30_000, 300, day(2026, 1, 15))
}

fn linked_loan_cmd(name: &str, terms: LoanTerms, recurring_id: Uuid) -> Command {
    Command::CreateLoan {
        name: name.to_string(),
        note: None,
        terms,
        recurring_id: Some(recurring_id),
    }
}

fn update(loan_id: Uuid, patch: LoanPatch) -> Command {
    Command::UpdateLoan { loan_id, patch }
}

fn link(loan_id: Uuid, recurring_id: Option<Uuid>) -> Command {
    Command::SetLoanRecurring {
        loan_id,
        recurring_id,
    }
}

fn remove(loan_id: Uuid, event_id: Uuid) -> Command {
    Command::RemoveLoanEvent { loan_id, event_id }
}

/// A monthly expense template of `amount` on `day_of_month` from `start`.
fn expense_template(amount: i64, day_of_month: u8, start: Date) -> Command {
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

fn salary_template() -> Command {
    Command::CreateRecurring {
        transaction_kind: TransactionKind::Income,
        amount: 200_000,
        wallet_id: None,
        flow_id: None,
        category: None,
        note: None,
        schedule: monthly_from(27, day(2026, 1, 1)),
        owner: None,
        to_wallet_id: None,
    }
}

/// Runs `cmd`, expecting `err`, and checks that the loans and the log are
/// as they were.
fn refused(fx: &mut Fx, cmd: Command, err: &DomainError) {
    let loans = loans_of(fx);
    let seq = fx.core.last_seq(fx.vault).unwrap();
    assert_eq!(&fx.try_run(cmd).unwrap_err(), err);
    assert_eq!(loans_of(fx), loans);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
}

fn invalid(message: &str) -> DomainError {
    DomainError::InvalidCommand(message.to_string())
}

fn invalid_amount(message: &str) -> DomainError {
    DomainError::InvalidAmount(message.to_string())
}

fn not_found(what: &str) -> DomainError {
    DomainError::NotFound(what.to_string())
}

fn overview_on(fx: &Fx, today: Date) -> Vec<LoanOverview> {
    fx.core.loan_overview(fx.vault, today).unwrap()
}

// ---------------------------------------------------------------------------
// CreateLoan
// ---------------------------------------------------------------------------

#[test]
fn create_keeps_what_the_command_said_and_lists_loans_by_name() {
    let mut fx = setup();
    let terms = LoanTerms {
        upfront_fees: 150_000,
        installment_fee: 250,
        ..mortgage()
    };
    let receipt = fx.run(Command::CreateLoan {
        name: "  Mutuo casa ".to_string(),
        note: Some("  Banca del territorio ".to_string()),
        terms,
        recurring_id: None,
    });
    assert_eq!(receipt.result_id, Some(receipt.command_id));
    assert_eq!(
        loans_of(&fx),
        vec![LoanView {
            id: receipt.command_id,
            name: "Mutuo casa".to_string(),
            note: Some("Banca del territorio".to_string()),
            terms,
            events: Vec::new(),
            payers: Vec::new(),
            archived: false,
            created_by: "alice".to_string(),
            asset_id: None,
            owners: vec![OwnerShare {
                person: "alice".to_string(),
                share_bp: 10_000,
            }],
            owners_set: false,
        }]
    );

    // A blank note is no note; names sort case aside, then by id.
    let auto = fx.id(Command::CreateLoan {
        name: "auto".to_string(),
        note: Some("   ".to_string()),
        terms: mortgage(),
        recurring_id: None,
    });
    let cucina = fx.id(loan_cmd("Cucina", mortgage()));
    let auto_too = fx.id(loan_cmd("Auto", mortgage()));
    let loans = loans_of(&fx);
    assert_eq!(loans[0].id, auto);
    assert_eq!(loans[0].note, None);
    assert_eq!(
        loans.iter().map(|l| l.id).collect::<Vec<_>>(),
        vec![auto, auto_too, cucina, receipt.command_id]
    );
}

#[test]
fn create_refuses_terms_out_of_range_and_leaves_nothing() {
    let mut fx = setup();
    let good = mortgage();
    let contract = |amount| LoanInstallment::Contract { amount };
    let cases = [
        (
            LoanTerms {
                principal: 0,
                ..good
            },
            invalid_amount("principal must be > 0"),
        ),
        (
            LoanTerms {
                principal: -1,
                ..good
            },
            invalid_amount("principal must be > 0"),
        ),
        (
            LoanTerms {
                annual_rate_ppm: MAX_RATE_PPM + 1,
                ..good
            },
            invalid_amount("annual rate must be at most 500000 ppm"),
        ),
        (
            LoanTerms { months: 0, ..good },
            invalid("months must be 1..=600"),
        ),
        (
            LoanTerms {
                months: MAX_MONTHS + 1,
                ..good
            },
            invalid("months must be 1..=600"),
        ),
        (
            LoanTerms {
                upfront_fees: -1,
                ..good
            },
            invalid_amount("upfront fees must be >= 0"),
        ),
        (
            LoanTerms {
                installment_fee: -1,
                ..good
            },
            invalid_amount("installment fee must be >= 0"),
        ),
        (
            LoanTerms {
                installment: contract(0),
                ..good
            },
            invalid_amount("amount must be > 0"),
        ),
        (
            LoanTerms {
                installment: contract(-100),
                ..good
            },
            invalid_amount("amount must be > 0"),
        ),
        (
            LoanTerms {
                first_due: Date::MAX,
                months: 2,
                ..good
            },
            invalid("the loan ends past the last date"),
        ),
        (
            LoanTerms {
                principal: MAX_LOAN_AMOUNT + 1,
                ..good
            },
            invalid_amount("principal must be at most 10000000000"),
        ),
        (
            LoanTerms {
                upfront_fees: MAX_LOAN_AMOUNT + 1,
                ..good
            },
            invalid_amount("upfront fees must be at most 10000000000"),
        ),
        (
            LoanTerms {
                installment_fee: MAX_LOAN_AMOUNT + 1,
                ..good
            },
            invalid_amount("installment fee must be at most 10000000000"),
        ),
        (
            LoanTerms {
                installment: contract(MAX_LOAN_AMOUNT + 1),
                ..good
            },
            invalid_amount("amount must be at most 10000000000"),
        ),
    ];
    for (terms, err) in cases {
        refused(&mut fx, loan_cmd("Mutuo", terms), &err);
    }
    refused(
        &mut fx,
        loan_cmd("   ", good),
        &DomainError::InvalidName("loan name must not be empty".to_string()),
    );
    assert!(loans_of(&fx).is_empty());

    // The bounds themselves are fine.
    for terms in [
        LoanTerms {
            annual_rate_ppm: 0,
            ..good
        },
        LoanTerms {
            annual_rate_ppm: MAX_RATE_PPM,
            ..good
        },
        LoanTerms { months: 1, ..good },
        LoanTerms {
            months: MAX_MONTHS,
            ..good
        },
        LoanTerms {
            first_due: day(9_900, 1, 31),
            months: MAX_MONTHS,
            ..good
        },
        LoanTerms {
            principal: MAX_LOAN_AMOUNT,
            upfront_fees: MAX_LOAN_AMOUNT,
            installment_fee: MAX_LOAN_AMOUNT,
            ..good
        },
    ] {
        fx.run(loan_cmd("Mutuo", terms));
    }
    assert_eq!(loans_of(&fx).len(), 6);

    // No vault, no loan.
    assert_eq!(
        fx.core
            .execute(CommandEnvelope::new(
                Uuid::now_v7(),
                "alice",
                loan_cmd("Mutuo", good)
            ))
            .unwrap_err(),
        not_found("vault")
    );
}

/// 100,000.00 at 6%: the first month's interest is 500.00.
#[test]
fn a_contract_installment_must_pay_more_than_the_first_months_interest() {
    let mut fx = setup();
    let terms = loan_terms(10_000_000, 60_000, 120, day(2026, 1, 15));
    let contract = |amount| LoanInstallment::Contract { amount };
    let below = invalid_amount("the installment must be above the first month's interest");
    refused(
        &mut fx,
        loan_cmd(
            "Mutuo",
            LoanTerms {
                installment: contract(50_000),
                ..terms
            },
        ),
        &below,
    );
    let id = fx.id(loan_cmd(
        "Mutuo",
        LoanTerms {
            installment: contract(50_001),
            ..terms
        },
    ));
    // At a zero rate any installment pays more than the interest.
    fx.run(loan_cmd(
        "Zero",
        LoanTerms {
            annual_rate_ppm: 0,
            installment: contract(1),
            ..terms
        },
    ));

    // An update that touches the principal, the rate or the installment is
    // checked again.
    for patch in [
        LoanPatch {
            principal: Some(20_000_000),
            ..LoanPatch::default()
        },
        LoanPatch {
            annual_rate_ppm: Some(70_000),
            ..LoanPatch::default()
        },
        LoanPatch {
            installment: Some(contract(40_000)),
            ..LoanPatch::default()
        },
    ] {
        refused(&mut fx, update(id, patch), &below);
    }
    fx.run(update(
        id,
        LoanPatch {
            months: Some(240),
            upfront_fees: Some(10_000),
            ..LoanPatch::default()
        },
    ));
    fx.run(update(
        id,
        LoanPatch {
            installment: Some(LoanInstallment::Computed),
            ..LoanPatch::default()
        },
    ));
}

// ---------------------------------------------------------------------------
// The link to a recurring template
// ---------------------------------------------------------------------------

#[test]
fn create_links_only_an_active_expense_template_of_the_vault_no_loan_has() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let id = fx.id(linked_loan_cmd("Mutuo", mortgage(), rent));
    assert_eq!(loans_of(&fx)[0].id, id);
    assert_eq!(
        loans_of(&fx)[0].payers.first().map(|p| p.recurring_id),
        Some(rent)
    );

    let salary = fx.id(salary_template());
    let archived = fx.id(rent_cmd());
    fx.run(Command::ArchiveRecurring {
        recurring_id: archived,
    });
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let elsewhere = run(&mut fx.core, elsewhere_vault, rent_cmd())
        .result_id
        .unwrap();
    for (recurring_id, err) in [
        (Uuid::now_v7(), not_found("recurring")),
        (elsewhere, not_found("recurring")),
        (salary, invalid("a loan links an expense recurring")),
        (archived, invalid("recurring is archived")),
        // Checked before the row is written: never a storage error.
        (rent, invalid("recurring is linked to another loan")),
    ] {
        refused(
            &mut fx,
            linked_loan_cmd("Cucina", mortgage(), recurring_id),
            &err,
        );
    }
}

#[test]
fn set_loan_recurring_links_moves_and_unlinks() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let other = fx.id(rent_cmd());
    let a = fx.id(loan_cmd("A", mortgage()));
    let b = fx.id(loan_cmd("B", mortgage()));
    let linked = |fx: &Fx| -> Vec<Option<Uuid>> {
        loans_of(fx)
            .iter()
            .map(|l| l.payers.first().map(|p| p.recurring_id))
            .collect()
    };

    assert_eq!(fx.run(link(a, Some(rent))).result_id, None);
    assert_eq!(linked(&fx), vec![Some(rent), None]);
    // The template it already has: nothing changes.
    fx.run(link(a, Some(rent)));
    assert_eq!(linked(&fx), vec![Some(rent), None]);
    refused(
        &mut fx,
        link(b, Some(rent)),
        &invalid("recurring is linked to another loan"),
    );

    // Moving to another template frees the first one.
    fx.run(link(a, Some(other)));
    fx.run(link(b, Some(rent)));
    assert_eq!(linked(&fx), vec![Some(other), Some(rent)]);

    // Unlinking, twice: the second changes nothing.
    fx.run(link(a, None));
    fx.run(link(a, None));
    assert_eq!(linked(&fx), vec![None, Some(rent)]);
    fx.run(link(b, Some(other)));
    fx.run(link(a, Some(rent)));
    assert_eq!(linked(&fx), vec![Some(rent), Some(other)]);

    let salary = fx.id(salary_template());
    let archived = fx.id(rent_cmd());
    fx.run(Command::ArchiveRecurring {
        recurring_id: archived,
    });
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign = run(&mut fx.core, elsewhere_vault, loan_cmd("Altro", mortgage()))
        .result_id
        .unwrap();
    let free = fx.id(rent_cmd());
    for (cmd, err) in [
        (link(Uuid::now_v7(), Some(free)), not_found("loan")),
        (link(foreign, Some(free)), not_found("loan")),
        (link(a, Some(Uuid::now_v7())), not_found("recurring")),
        (
            link(a, Some(salary)),
            invalid("a loan links an expense recurring"),
        ),
        (link(a, Some(archived)), invalid("recurring is archived")),
    ] {
        refused(&mut fx, cmd, &err);
    }
    assert_eq!(linked(&fx), vec![Some(rent), Some(other)]);
}

// ---------------------------------------------------------------------------
// UpdateLoan
// ---------------------------------------------------------------------------

#[test]
fn update_changes_only_the_fields_the_patch_carries() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let id = fx.id(Command::CreateLoan {
        name: "Mutuo".to_string(),
        note: Some("Banca".to_string()),
        terms: mortgage(),
        recurring_id: Some(rent),
    });
    let event = fx.id(event_cmd(id, rate_change(day(2027, 1, 15), 40_000)));

    assert_eq!(
        fx.run(update(
            id,
            LoanPatch {
                name: Some(" Mutuo casa ".to_string()),
                principal: Some(19_000_000),
                months: Some(240),
                first_due: Some(day(2026, 2, 28)),
                upfront_fees: Some(100),
                installment_fee: Some(200),
                ..LoanPatch::default()
            },
        ))
        .result_id,
        None
    );
    let loan = loans_of(&fx).remove(0);
    assert_eq!(loan.name, "Mutuo casa");
    assert_eq!(loan.note.as_deref(), Some("Banca"));
    assert_eq!(
        loan.terms,
        LoanTerms {
            principal: 19_000_000,
            annual_rate_ppm: 30_000,
            months: 240,
            first_due: day(2026, 2, 28),
            installment: LoanInstallment::Computed,
            upfront_fees: 100,
            installment_fee: 200,
        }
    );
    assert_eq!(loan.payers.first().map(|p| p.recurring_id), Some(rent));
    assert_eq!(
        loan.events.iter().map(|e| e.id).collect::<Vec<_>>(),
        vec![event]
    );

    // A blank note clears it.
    fx.run(update(
        id,
        LoanPatch {
            note: Some("  ".to_string()),
            annual_rate_ppm: Some(0),
            ..LoanPatch::default()
        },
    ));
    let loan = loans_of(&fx).remove(0);
    assert_eq!(loan.note, None);
    assert_eq!(loan.terms.annual_rate_ppm, 0);

    // Terms that leave an event outside the loan are kept, the event too:
    // the schedule warns.
    fx.run(update(
        id,
        LoanPatch {
            months: Some(2),
            ..LoanPatch::default()
        },
    ));
    assert_eq!(loans_of(&fx)[0].events.len(), 1);

    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign = run(&mut fx.core, elsewhere_vault, loan_cmd("Altro", mortgage()))
        .result_id
        .unwrap();
    let name = |name: &str| LoanPatch {
        name: Some(name.to_string()),
        ..LoanPatch::default()
    };
    for (cmd, err) in [
        (
            update(id, LoanPatch::default()),
            invalid("nothing to update"),
        ),
        (
            update(id, name("  ")),
            DomainError::InvalidName("loan name must not be empty".to_string()),
        ),
        (
            update(
                id,
                LoanPatch {
                    principal: Some(0),
                    ..LoanPatch::default()
                },
            ),
            invalid_amount("principal must be > 0"),
        ),
        (
            update(
                id,
                LoanPatch {
                    upfront_fees: Some(MAX_LOAN_AMOUNT + 1),
                    ..LoanPatch::default()
                },
            ),
            invalid_amount("upfront fees must be at most 10000000000"),
        ),
        (
            update(
                id,
                LoanPatch {
                    annual_rate_ppm: Some(MAX_RATE_PPM + 1),
                    ..LoanPatch::default()
                },
            ),
            invalid_amount("annual rate must be at most 500000 ppm"),
        ),
        (
            update(
                id,
                LoanPatch {
                    months: Some(0),
                    ..LoanPatch::default()
                },
            ),
            invalid("months must be 1..=600"),
        ),
        (
            update(
                id,
                LoanPatch {
                    installment_fee: Some(-1),
                    ..LoanPatch::default()
                },
            ),
            invalid_amount("installment fee must be >= 0"),
        ),
        (
            update(
                id,
                LoanPatch {
                    installment: Some(LoanInstallment::Contract { amount: 0 }),
                    ..LoanPatch::default()
                },
            ),
            invalid_amount("amount must be > 0"),
        ),
        (update(Uuid::now_v7(), name("Altro")), not_found("loan")),
        (update(foreign, name("Altro")), not_found("loan")),
    ] {
        refused(&mut fx, cmd, &err);
    }
}

// ---------------------------------------------------------------------------
// ArchiveLoan, RestoreLoan
// ---------------------------------------------------------------------------

#[test]
fn an_archived_loan_keeps_its_template_and_takes_nothing_but_a_restore() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let id = fx.id(linked_loan_cmd("Mutuo", mortgage(), rent));
    let event = fx.id(event_cmd(
        id,
        prepayment(day(2027, 3, 1), 100_000, PrepaymentMode::Shorten),
    ));

    assert_eq!(fx.run(Command::ArchiveLoan { loan_id: id }).result_id, None);
    let loan = loans_of(&fx).remove(0);
    assert!(loan.archived);
    assert_eq!(loan.payers.first().map(|p| p.recurring_id), Some(rent));
    assert_eq!(loan.events.len(), 1);

    refused(
        &mut fx,
        Command::ArchiveLoan { loan_id: id },
        &invalid("loan is already archived"),
    );
    for cmd in [
        update(
            id,
            LoanPatch {
                name: Some("Casa".to_string()),
                ..LoanPatch::default()
            },
        ),
        link(id, None),
        event_cmd(id, rate_change(day(2027, 1, 15), 40_000)),
        remove(id, event),
    ] {
        refused(&mut fx, cmd, &invalid("loan is archived"));
    }
    // Its template is still its own.
    let other = fx.id(loan_cmd("Altro", mortgage()));
    refused(
        &mut fx,
        link(other, Some(rent)),
        &invalid("recurring is linked to another loan"),
    );

    assert_eq!(fx.run(Command::RestoreLoan { loan_id: id }).result_id, None);
    let loan = loans_of(&fx).into_iter().find(|l| l.id == id).unwrap();
    assert!(!loan.archived);
    assert_eq!(loan.payers.first().map(|p| p.recurring_id), Some(rent));
    refused(
        &mut fx,
        Command::RestoreLoan { loan_id: id },
        &invalid("loan is already active"),
    );
    for cmd in [
        Command::ArchiveLoan {
            loan_id: Uuid::now_v7(),
        },
        Command::RestoreLoan {
            loan_id: Uuid::now_v7(),
        },
    ] {
        refused(&mut fx, cmd, &not_found("loan"));
    }
}

// ---------------------------------------------------------------------------
// AddLoanEvent, RemoveLoanEvent
// ---------------------------------------------------------------------------

#[test]
fn events_are_kept_by_date_then_id_and_removed_one_by_one() {
    let mut fx = setup();
    let id = fx.id(loan_cmd("Mutuo", mortgage()));

    let receipt = fx.run(event_cmd(id, rate_change(day(2027, 1, 15), 40_000)));
    assert_eq!(receipt.result_id, Some(receipt.command_id));
    let rate = receipt.command_id;
    let june = prepayment(day(2026, 6, 1), 1_000_000, PrepaymentMode::Shorten);
    let also_june = LoanEvent::Prepayment {
        date: day(2026, 6, 1),
        amount: 500_000,
        mode: PrepaymentMode::Lower,
        fee: 5_000,
    };
    let before_first = prepayment(day(2025, 12, 1), 100, PrepaymentMode::Shorten);
    let later = fx.id(event_cmd(id, june));
    let same_day = fx.id(event_cmd(id, also_june));
    let early = fx.id(event_cmd(id, before_first));
    let view = |id, event| LoanEventView { id, event };
    assert_eq!(
        loans_of(&fx)[0].events,
        vec![
            view(early, before_first),
            view(later, june),
            view(same_day, also_june),
            view(rate, rate_change(day(2027, 1, 15), 40_000)),
        ]
    );

    assert_eq!(fx.run(remove(id, later)).result_id, None);
    assert_eq!(
        loans_of(&fx)[0]
            .events
            .iter()
            .map(|e| e.id)
            .collect::<Vec<_>>(),
        vec![early, same_day, rate]
    );

    let other = fx.id(loan_cmd("Altro", mortgage()));
    for (cmd, err) in [
        (remove(id, later), not_found("loan event")),
        (remove(other, same_day), not_found("loan event")),
        (remove(Uuid::now_v7(), same_day), not_found("loan")),
        (
            event_cmd(Uuid::now_v7(), rate_change(day(2027, 1, 15), 1)),
            not_found("loan"),
        ),
    ] {
        refused(&mut fx, cmd, &err);
    }
}

/// 10,000.00 in two installments from 2026-01-31: the second is due on
/// 2026-02-28, the month's last day.
#[test]
fn an_event_is_refused_on_its_own_values_and_outside_the_loan() {
    let mut fx = setup();
    let id = fx.id(loan_cmd(
        "Cucina",
        loan_terms(1_000_000, 75_000, 2, day(2026, 1, 31)),
    ));
    let contract = |amount| LoanInstallment::Contract { amount };
    let shorten = PrepaymentMode::Shorten;
    for event in [
        rate_change(day(2026, 1, 31), 0),
        rate_change(day(2026, 2, 28), MAX_RATE_PPM),
        LoanEvent::RateChange {
            date: day(2026, 2, 1),
            annual_rate_ppm: 80_000,
            installment: contract(1),
        },
        prepayment(day(2026, 2, 28), 1, shorten),
        // An early repayment may come before the first installment, any day.
        prepayment(day(2020, 1, 1), 50_000, shorten),
        prepayment(day(2026, 1, 30), 50_000, PrepaymentMode::Lower),
        LoanEvent::Prepayment {
            date: day(2026, 2, 1),
            amount: MAX_LOAN_AMOUNT,
            mode: shorten,
            fee: MAX_LOAN_AMOUNT,
        },
    ] {
        fx.run(event_cmd(id, event));
    }
    assert_eq!(loans_of(&fx)[0].events.len(), 7);

    let outside = invalid("the event's date is outside the loan");
    let penalty = |fee| LoanEvent::Prepayment {
        date: day(2026, 2, 1),
        amount: 100,
        mode: shorten,
        fee,
    };
    for (event, err) in [
        (rate_change(day(2026, 1, 30), 30_000), outside.clone()),
        (rate_change(day(2026, 3, 1), 30_000), outside.clone()),
        (prepayment(day(2026, 3, 1), 100, shorten), outside.clone()),
        (
            prepayment(day(2026, 2, 1), 0, shorten),
            invalid_amount("amount must be > 0"),
        ),
        (
            prepayment(day(2026, 2, 1), -5, shorten),
            invalid_amount("amount must be > 0"),
        ),
        (penalty(-1), invalid_amount("penalty must be >= 0")),
        (
            penalty(MAX_LOAN_AMOUNT + 1),
            invalid_amount("penalty must be at most 10000000000"),
        ),
        (
            prepayment(day(2026, 2, 1), MAX_LOAN_AMOUNT + 1, shorten),
            invalid_amount("amount must be at most 10000000000"),
        ),
        (
            LoanEvent::RateChange {
                date: day(2026, 2, 1),
                annual_rate_ppm: 30_000,
                installment: contract(MAX_LOAN_AMOUNT + 1),
            },
            invalid_amount("amount must be at most 10000000000"),
        ),
        (
            rate_change(day(2026, 2, 1), MAX_RATE_PPM + 1),
            invalid_amount("annual rate must be at most 500000 ppm"),
        ),
        (
            LoanEvent::RateChange {
                date: day(2026, 2, 1),
                annual_rate_ppm: 30_000,
                installment: contract(0),
            },
            invalid_amount("amount must be > 0"),
        ),
    ] {
        refused(&mut fx, event_cmd(id, event), &err);
    }
    fx.run(event_cmd(id, penalty(0)));

    // The window follows the terms as they are now.
    fx.run(update(
        id,
        LoanPatch {
            months: Some(3),
            ..LoanPatch::default()
        },
    ));
    fx.run(event_cmd(id, rate_change(day(2026, 3, 31), 30_000)));
    refused(
        &mut fx,
        event_cmd(id, rate_change(day(2026, 4, 1), 30_000)),
        &outside,
    );
}

// ---------------------------------------------------------------------------
// Replay and deletion
// ---------------------------------------------------------------------------

#[test]
fn a_replayed_log_gives_the_same_loans() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let other = fx.id(rent_cmd());
    let mutuo = fx.id(Command::CreateLoan {
        name: "Mutuo".to_string(),
        note: Some("Banca".to_string()),
        terms: LoanTerms {
            upfront_fees: 120_000,
            installment_fee: 150,
            ..mortgage()
        },
        recurring_id: Some(rent),
    });
    let cucina = fx.id(loan_cmd(
        "Cucina",
        loan_terms(500_000, 0, 24, day(2026, 3, 10)),
    ));
    fx.run(event_cmd(mutuo, rate_change(day(2028, 1, 15), 35_000)));
    let gone = fx.id(event_cmd(
        mutuo,
        prepayment(day(2027, 1, 20), 2_000_000, PrepaymentMode::Lower),
    ));
    fx.run(event_cmd(
        mutuo,
        prepayment(day(2029, 5, 2), 1_000_000, PrepaymentMode::Shorten),
    ));
    fx.run(remove(mutuo, gone));
    fx.run(update(
        cucina,
        LoanPatch {
            name: Some("Rata cucina".to_string()),
            months: Some(20),
            ..LoanPatch::default()
        },
    ));
    fx.run(link(cucina, Some(other)));
    fx.run(Command::ArchiveLoan { loan_id: cucina });
    fx.run(link(mutuo, None));
    fx.run(link(mutuo, Some(rent)));

    let fresh = replayed(&fx.core, fx.vault);
    let loans = loans_of(&fx);
    assert_eq!(loans.len(), 2);
    assert_eq!(loans[0].events.len(), 2);
    assert_eq!(fresh.loans(fx.vault).unwrap(), loans);
}

#[test]
fn deleting_the_vault_deletes_its_loans_and_their_events() {
    let db = TempDb::new("loans");
    let mut core = Core::open(db.path()).unwrap();
    let casa = create_vault(&mut core, "alice", "Casa");
    let altro = create_vault(&mut core, "alice", "Altro");
    for vault in [casa, altro] {
        let id = run(&mut core, vault, loan_cmd("Mutuo", mortgage()))
            .result_id
            .unwrap();
        run(
            &mut core,
            vault,
            event_cmd(id, rate_change(day(2027, 1, 15), 40_000)),
        );
    }

    run(&mut core, casa, Command::DeleteVault);
    assert!(core.loans(casa).unwrap().is_empty());
    assert_eq!(core.loans(altro).unwrap().len(), 1);
    let conn = Connection::open(db.path()).unwrap();
    let count = |table: &str| -> i64 {
        conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    };
    assert_eq!(count("loans"), 1);
    assert_eq!(count("loan_events"), 1);
}

// ---------------------------------------------------------------------------
// ExecuteRecurring with an amount
// ---------------------------------------------------------------------------

#[test]
fn an_execution_records_the_amount_it_carries_or_the_templates() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let january = fx.run(execute_recurring_cmd(rent, day(2026, 1, 1), Some(94_842)));
    let february = fx.run(execute_recurring_cmd(rent, day(2026, 2, 1), None));
    let amount = |fx: &Fx, id: Uuid| fx.core.transaction(fx.vault, id).unwrap().amount;
    assert_eq!(amount(&fx, january.result_id.unwrap()), 94_842);
    assert_eq!(amount(&fx, february.result_id.unwrap()), 2_500);
    assert_eq!(wallet_balance(&fx.core, fx.vault, fx.wallet), -97_342);

    // Zero or less is refused like any entry's amount, and nothing is
    // recorded: the period is still due.
    let transactions = list(&fx.core, fx.vault, &all());
    let seq = fx.core.last_seq(fx.vault).unwrap();
    for refused_amount in [0, -1] {
        assert_eq!(
            fx.try_run(execute_recurring_cmd(
                rent,
                day(2026, 3, 1),
                Some(refused_amount)
            ))
            .unwrap_err(),
            invalid_amount("amount must be > 0")
        );
    }
    assert_eq!(list(&fx.core, fx.vault, &all()), transactions);
    assert_eq!(fx.core.last_seq(fx.vault).unwrap(), seq);
    assert_eq!(fx.core.recurring_runs(fx.vault, rent).unwrap().len(), 2);
    let pending = fx
        .core
        .pending_recurring(fx.vault, day(2026, 3, 1))
        .unwrap();
    assert_eq!(pending[0].due, vec![day(2026, 3, 1)]);

    // The amount travels in the log, and only when there is one; a replay
    // records it again.
    let payloads: Vec<String> = fx
        .core
        .commands_since(fx.vault, 0)
        .unwrap()
        .iter()
        .filter(|record| matches!(record.envelope.command, Command::ExecuteRecurring { .. }))
        .map(|record| serde_json::to_string(&record.envelope.command).unwrap())
        .collect();
    assert_eq!(payloads.len(), 2);
    assert!(payloads[0].contains("\"amount\":94842"), "{}", payloads[0]);
    assert!(!payloads[1].contains("amount"), "{}", payloads[1]);
    let fresh = replayed(&fx.core, fx.vault);
    assert_eq!(
        fresh
            .transaction(fx.vault, january.result_id.unwrap())
            .unwrap()
            .amount,
        94_842
    );
}

// ---------------------------------------------------------------------------
// Queries
// ---------------------------------------------------------------------------

#[test]
fn the_queries_skip_archived_loans_and_read_only_their_vault() {
    let mut fx = setup();
    let rent = fx.id(rent_cmd());
    let id = fx.id(linked_loan_cmd("Mutuo", mortgage(), rent));
    fx.run(Command::ArchiveLoan { loan_id: id });
    assert!(overview_on(&fx, day(2027, 1, 1)).is_empty());
    assert!(fx.core.linked_installments(fx.vault).unwrap().is_empty());

    let (elsewhere, _) = other_vault(&mut fx.core);
    for (vault, loan) in [(fx.vault, Uuid::now_v7()), (elsewhere, id)] {
        assert_eq!(
            fx.core.loan_schedule(vault, loan).unwrap_err(),
            not_found("loan")
        );
    }
    assert!(fx.core.loans(elsewhere).unwrap().is_empty());
    assert!(fx.core.loans(Uuid::now_v7()).unwrap().is_empty());
}

#[test]
fn preview_refuses_what_the_commands_refuse() {
    let fx = setup();
    let good = mortgage();
    let event = |event| {
        vec![LoanEventView {
            id: Uuid::now_v7(),
            event,
        }]
    };
    for (terms, events, err) in [
        (
            LoanTerms { months: 0, ..good },
            Vec::new(),
            invalid("months must be 1..=600"),
        ),
        (
            LoanTerms {
                principal: 0,
                ..good
            },
            Vec::new(),
            invalid_amount("principal must be > 0"),
        ),
        (
            LoanTerms {
                principal: MAX_LOAN_AMOUNT + 1,
                ..good
            },
            Vec::new(),
            invalid_amount("principal must be at most 10000000000"),
        ),
        (
            good,
            event(LoanEvent::Prepayment {
                date: day(2027, 1, 1),
                amount: 100,
                mode: PrepaymentMode::Lower,
                fee: MAX_LOAN_AMOUNT + 1,
            }),
            invalid_amount("penalty must be at most 10000000000"),
        ),
        (
            good,
            event(prepayment(day(2027, 1, 1), 0, PrepaymentMode::Shorten)),
            invalid_amount("amount must be > 0"),
        ),
        (
            good,
            event(rate_change(day(2027, 1, 15), MAX_RATE_PPM + 1)),
            invalid_amount("annual rate must be at most 500000 ppm"),
        ),
    ] {
        assert_eq!(fx.core.preview_loan(&terms, &events).unwrap_err(), err);
    }
}

/// The plan's mortgage: 948.42 a month, the last 949.60, 84,527.18 of
/// interest. The first month's interest is 500.00, so the first installment
/// repays 448.42.
#[test]
fn a_schedule_is_the_previews_of_the_same_terms_and_events() {
    let mut fx = setup();
    let id = fx.id(loan_cmd("Mutuo", mortgage()));
    let schedule = fx.core.loan_schedule(fx.vault, id).unwrap();
    assert_eq!(schedule.rows.len(), 300);
    let first = &schedule.rows[0];
    assert_eq!(
        (first.due_date, first.payment, first.interest, first.capital),
        (day(2026, 1, 15), 94_842, 50_000, 44_842)
    );
    assert_eq!(first.residual, 19_955_158);
    let last = schedule.rows.last().unwrap();
    assert_eq!((last.due_date, last.payment), (day(2050, 12, 15), 94_960));
    assert_eq!(schedule.total_interest, 8_452_718);
    assert_eq!(fx.core.preview_loan(&mortgage(), &[]).unwrap(), schedule);

    fx.run(event_cmd(id, rate_change(day(2027, 1, 15), 40_000)));
    fx.run(event_cmd(
        id,
        prepayment(day(2028, 2, 1), 1_000_000, PrepaymentMode::Lower),
    ));
    let loan = loans_of(&fx).remove(0);
    assert_eq!(
        fx.core.loan_schedule(fx.vault, id).unwrap(),
        fx.core.preview_loan(&loan.terms, &loan.events).unwrap()
    );
    // An archived loan still has its schedule.
    fx.run(Command::ArchiveLoan { loan_id: id });
    assert_eq!(
        fx.core.loan_schedule(fx.vault, id).unwrap(),
        fx.core.preview_loan(&loan.terms, &loan.events).unwrap()
    );
}

#[test]
fn the_overview_counts_the_installments_due_by_the_day() {
    let mut fx = setup();
    let terms = LoanTerms {
        installment_fee: 250,
        upfront_fees: 100_000,
        ..mortgage()
    };
    let id = fx.id(loan_cmd("Mutuo", terms));
    let schedule = fx.core.loan_schedule(fx.vault, id).unwrap();
    let total_interest = schedule.total_interest;

    // Before the first installment: nothing is paid.
    assert_eq!(
        overview_on(&fx, day(2026, 1, 14)),
        vec![LoanOverview {
            loan_id: id,
            residual: 20_000_000,
            paid_count: 0,
            total_count: 300,
            next_due: Some(day(2026, 1, 15)),
            next_payment: Some(94_842 + 250),
            capital_repaid: 0,
            interest_paid: 0,
            interest_left: total_interest,
            end_date: Some(day(2050, 12, 15)),
            taeg_ppm: schedule.taeg_ppm,
            total_cost: schedule.total_cost,
            payers: Vec::new(),
            registered_months: None,
            registered_amount: 0,
            due_amount: 0,
            warnings: schedule.warnings.clone(),
        }]
    );

    // On the third due date, three are.
    let third = overview_on(&fx, day(2026, 3, 15)).remove(0);
    let paid = &schedule.rows[..3];
    let interest_paid: i64 = paid.iter().map(|r| r.interest).sum();
    assert_eq!(third.paid_count, 3);
    assert_eq!(third.residual, paid[2].residual);
    assert_eq!(third.capital_repaid, 20_000_000 - paid[2].residual);
    assert_eq!(
        third.capital_repaid,
        paid.iter().map(|r| r.capital).sum::<i64>()
    );
    assert_eq!(third.interest_paid, interest_paid);
    assert_eq!(third.interest_left, total_interest - interest_paid);
    assert_eq!(third.next_due, Some(day(2026, 4, 15)));
    assert_eq!(
        third.next_payment,
        Some(schedule.rows[3].payment + schedule.rows[3].fee)
    );

    // After the end, all of them, and no next one.
    let end = overview_on(&fx, day(2051, 1, 1)).remove(0);
    assert_eq!(
        (end.residual, end.paid_count, end.next_due, end.next_payment),
        (0, 300, None, None)
    );
    assert_eq!(
        (end.capital_repaid, end.interest_paid, end.interest_left),
        (20_000_000, total_interest, 0)
    );
}

/// 10,000.00 at 7.5% in 60 months from 2026-01-10, with early repayments
/// before the first installment and between the first two.
#[test]
fn the_overview_counts_only_the_repayments_dated_by_the_day() {
    let mut fx = setup();
    let id = fx.id(loan_cmd(
        "Auto",
        loan_terms(1_000_000, 75_000, 60, day(2026, 1, 10)),
    ));
    let before = fx.id(event_cmd(
        id,
        prepayment(day(2026, 1, 1), 50_000, PrepaymentMode::Shorten),
    ));
    let between = fx.id(event_cmd(
        id,
        prepayment(day(2026, 1, 20), 100_000, PrepaymentMode::Shorten),
    ));
    let schedule = fx.core.loan_schedule(fx.vault, id).unwrap();
    assert_eq!(schedule.event_ids_before_first, vec![before]);
    assert_eq!(schedule.rows[0].event_ids, vec![between]);
    let residual = |fx: &Fx, today| overview_on(fx, today)[0].residual;

    assert_eq!(residual(&fx, day(2025, 12, 31)), 1_000_000);
    assert_eq!(residual(&fx, day(2026, 1, 5)), 950_000);
    assert_eq!(
        residual(&fx, day(2026, 1, 15)),
        950_000 - schedule.rows[0].capital
    );
    assert_eq!(residual(&fx, day(2026, 1, 20)), schedule.rows[0].residual);
    assert_eq!(
        schedule.rows[0].residual,
        950_000 - schedule.rows[0].capital - 100_000
    );

    // A repayment beyond the residual pays it off, as the schedule clips it.
    fx.run(remove(id, between));
    let all_of_it = fx.id(event_cmd(
        id,
        prepayment(day(2026, 1, 20), 5_000_000, PrepaymentMode::Shorten),
    ));
    let schedule = fx.core.loan_schedule(fx.vault, id).unwrap();
    assert_eq!(schedule.rows.len(), 1);
    assert_eq!(schedule.rows[0].event_ids, vec![all_of_it]);
    assert_eq!(
        residual(&fx, day(2026, 1, 15)),
        950_000 - schedule.rows[0].capital
    );
    let paid_off = overview_on(&fx, day(2026, 1, 20)).remove(0);
    assert_eq!(
        (
            paid_off.residual,
            paid_off.capital_repaid,
            paid_off.next_due
        ),
        (0, 1_000_000, None)
    );
    assert_eq!(paid_off.end_date, Some(day(2026, 1, 10)));
}

/// The template starts a month before the loan: its run of 2025-12-15 is
/// not one of the loan's.
#[test]
fn registered_counts_the_live_executions_from_the_first_due_date_to_the_day() {
    let mut fx = setup();
    let template = fx.id(expense_template(94_842, 15, day(2025, 12, 1)));
    let id = fx.id(linked_loan_cmd("Mutuo", mortgage(), template));
    let execute = |fx: &mut Fx, period: Date| -> Uuid {
        fx.run(execute_recurring_cmd(template, period, Some(94_842)))
            .result_id
            .unwrap()
    };
    execute(&mut fx, day(2025, 12, 15));
    execute(&mut fx, day(2026, 1, 15));
    let february = execute(&mut fx, day(2026, 2, 15));
    execute(&mut fx, day(2026, 3, 15));
    fx.run(Command::SkipRecurring {
        recurring_id: template,
        period_date: day(2026, 4, 15),
    });
    execute(&mut fx, day(2026, 5, 15));
    fx.run(Command::VoidTransaction {
        transaction_id: february,
    });
    let runs = fx.core.recurring_runs(fx.vault, template).unwrap();
    assert_eq!(
        runs.iter()
            .filter(|r| r.outcome == RunOutcome::Executed)
            .count(),
        5
    );

    let registered = |fx: &Fx, today| overview_on(fx, today)[0].registered_months;
    // January and March: February is voided, April skipped, May not due.
    assert_eq!(registered(&fx, day(2026, 4, 20)), Some(2));
    assert_eq!(registered(&fx, day(2026, 5, 15)), Some(3));
    assert_eq!(registered(&fx, day(2026, 1, 14)), Some(0));
    let overview = overview_on(&fx, day(2026, 4, 20)).remove(0);
    assert_eq!(overview.loan_id, id);
    assert_eq!(overview.paid_count, 4);

    // Unlinked, nothing is counted.
    fx.run(link(id, None));
    assert_eq!(registered(&fx, day(2026, 4, 20)), None);
}

#[test]
fn linked_installments_list_every_due_date_of_the_active_linked_loans() {
    let mut fx = setup();
    let mutuo_template = fx.id(expense_template(95_092, 15, day(2026, 1, 1)));
    let cucina_template = fx.id(expense_template(25_000, 10, day(2026, 3, 1)));
    let old_template = fx.id(expense_template(10_000, 5, day(2026, 1, 1)));
    let mutuo = fx.id(linked_loan_cmd(
        "Mutuo",
        LoanTerms {
            installment_fee: 250,
            ..mortgage()
        },
        mutuo_template,
    ));
    let cucina = fx.id(linked_loan_cmd(
        "Cucina",
        loan_terms(500_000, 0, 20, day(2026, 3, 10)),
        cucina_template,
    ));
    // Unlinked, archived: neither is listed.
    fx.run(loan_cmd(
        "Auto",
        loan_terms(1_000_000, 75_000, 60, day(2026, 1, 10)),
    ));
    let old = fx.id(linked_loan_cmd(
        "Vecchio",
        loan_terms(100_000, 50_000, 12, day(2026, 1, 5)),
        old_template,
    ));
    fx.run(Command::ArchiveLoan { loan_id: old });
    fx.run(event_cmd(mutuo, rate_change(day(2027, 1, 15), 40_000)));

    let expected: Vec<LinkedInstallment> = [(cucina, cucina_template), (mutuo, mutuo_template)]
        .into_iter()
        .flat_map(|(loan, recurring_id)| {
            fx.core
                .loan_schedule(fx.vault, loan)
                .unwrap()
                .rows
                .into_iter()
                .map(move |row| LinkedInstallment {
                    recurring_id,
                    due_date: row.due_date,
                    amount: row.payment + row.fee,
                })
        })
        .collect();
    let linked = fx.core.linked_installments(fx.vault).unwrap();
    assert_eq!(linked, expected);
    assert_eq!(linked.len(), 20 + 300);
    assert_eq!(linked[0].amount, 25_000);
    assert_eq!(linked[20].amount, 94_842 + 250);
}

// ---------------------------------------------------------------------------
// Payers
// ---------------------------------------------------------------------------

fn set_payers(loan_id: Uuid, payers: Vec<LoanPayer>) -> Command {
    Command::SetLoanPayers { loan_id, payers }
}

fn fixed_payer(recurring_id: Uuid, amount: i64) -> LoanPayer {
    LoanPayer {
        recurring_id,
        part: PayerPart::Fixed { amount },
    }
}

fn share_payer(recurring_id: Uuid, bp: u32) -> LoanPayer {
    LoanPayer {
        recurring_id,
        part: PayerPart::Share { bp },
    }
}

fn rest_payer(recurring_id: Uuid) -> LoanPayer {
    LoanPayer {
        recurring_id,
        part: PayerPart::Rest,
    }
}

/// The real mortgage's terms: an installment of 1.007,70 plus a 2,50 fee,
/// 1.010,20 in all, from 2025-08-31.
fn real_mortgage() -> LoanTerms {
    LoanTerms {
        installment: LoanInstallment::Contract { amount: 100_770 },
        installment_fee: 250,
        ..loan_terms(24_800_000, 27_000, 360, day(2025, 8, 31))
    }
}

#[test]
fn set_loan_payers_replaces_the_whole_list() {
    let mut fx = setup();
    let matteo = fx.id(expense_template(79_000, 16, day(2026, 1, 1)));
    let elisa = fx.id(expense_template(101_020, 5, day(2026, 1, 1)));
    let loan = fx.id(linked_loan_cmd("Mutuo", real_mortgage(), elisa));
    let payers_of = |fx: &Fx| loans_of(fx)[0].payers.clone();
    assert_eq!(payers_of(&fx), vec![rest_payer(elisa)]);

    let list = vec![fixed_payer(matteo, 79_000), rest_payer(elisa)];
    assert_eq!(fx.run(set_payers(loan, list.clone())).result_id, None);
    assert_eq!(payers_of(&fx), list);
    // The same list again changes nothing.
    fx.run(set_payers(loan, list.clone()));
    assert_eq!(payers_of(&fx), list);

    // Shares only, in another order.
    let halves = vec![share_payer(elisa, 5_000), share_payer(matteo, 5_000)];
    fx.run(set_payers(loan, halves.clone()));
    assert_eq!(payers_of(&fx), halves);

    // The old link replaces a longer list with one payer taking the rest.
    fx.run(link(loan, Some(matteo)));
    assert_eq!(payers_of(&fx), vec![rest_payer(matteo)]);

    // Empty: nobody, and the templates are free for another loan.
    fx.run(set_payers(loan, list));
    fx.run(set_payers(loan, Vec::new()));
    assert!(payers_of(&fx).is_empty());
    let other = fx.id(loan_cmd("Cucina", mortgage()));
    fx.run(set_payers(other, vec![rest_payer(matteo)]));
}

#[test]
fn set_loan_payers_refuses_bad_lists_and_templates() {
    let mut fx = setup();
    let matteo = fx.id(expense_template(79_000, 16, day(2026, 1, 1)));
    let elisa = fx.id(expense_template(101_020, 5, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo", real_mortgage()));
    let taken_template = fx.id(rent_cmd());
    let other = fx.id(linked_loan_cmd("Cucina", mortgage(), taken_template));
    let held_by_archived = fx.id(rent_cmd());
    let archived_loan = fx.id(linked_loan_cmd("Vecchio", mortgage(), held_by_archived));
    fx.run(Command::ArchiveLoan {
        loan_id: archived_loan,
    });
    let salary = fx.id(salary_template());
    let archived = fx.id(rent_cmd());
    fx.run(Command::ArchiveRecurring {
        recurring_id: archived,
    });
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let elsewhere = run(&mut fx.core, elsewhere_vault, rent_cmd())
        .result_id
        .unwrap();
    let foreign_loan = run(&mut fx.core, elsewhere_vault, loan_cmd("Altro", mortgage()))
        .result_id
        .unwrap();
    let nine: Vec<LoanPayer> = (0..9).map(|_| share_payer(Uuid::now_v7(), 1)).collect();

    let cases = vec![
        (
            set_payers(Uuid::now_v7(), vec![rest_payer(elisa)]),
            not_found("loan"),
        ),
        (
            set_payers(foreign_loan, vec![rest_payer(elisa)]),
            not_found("loan"),
        ),
        (
            set_payers(archived_loan, vec![rest_payer(elisa)]),
            invalid("loan is archived"),
        ),
        (
            set_payers(loan, nine),
            invalid("a loan has at most 8 payers"),
        ),
        (
            set_payers(
                loan,
                vec![share_payer(elisa, 5_000), share_payer(elisa, 5_000)],
            ),
            invalid("a recurring pays a loan once"),
        ),
        (
            set_payers(loan, vec![share_payer(elisa, 9_999)]),
            invalid("the shares must sum to 10000 without a payer taking the rest"),
        ),
        (
            set_payers(
                loan,
                vec![share_payer(elisa, 5_000), share_payer(matteo, 5_001)],
            ),
            invalid("the shares must sum to 10000 without a payer taking the rest"),
        ),
        (
            set_payers(loan, vec![fixed_payer(matteo, 79_000)]),
            invalid("fixed parts need a payer taking the rest"),
        ),
        (
            set_payers(loan, vec![rest_payer(matteo), rest_payer(elisa)]),
            invalid("only one payer takes the rest"),
        ),
        (
            set_payers(loan, vec![share_payer(matteo, 10_000), rest_payer(elisa)]),
            invalid("with a payer taking the rest the shares must sum to less than 10000"),
        ),
        (
            set_payers(loan, vec![share_payer(matteo, 0), rest_payer(elisa)]),
            invalid("a share must be 1..=10000"),
        ),
        (
            set_payers(loan, vec![fixed_payer(matteo, 0), rest_payer(elisa)]),
            invalid_amount(&format!("a fixed part must be 1..={MAX_LOAN_AMOUNT}")),
        ),
        (
            set_payers(loan, vec![fixed_payer(matteo, -1), rest_payer(elisa)]),
            invalid_amount(&format!("a fixed part must be 1..={MAX_LOAN_AMOUNT}")),
        ),
        (
            set_payers(
                loan,
                vec![fixed_payer(matteo, MAX_LOAN_AMOUNT + 1), rest_payer(elisa)],
            ),
            invalid_amount(&format!("a fixed part must be 1..={MAX_LOAN_AMOUNT}")),
        ),
        (
            set_payers(
                loan,
                vec![fixed_payer(matteo, 79_000), rest_payer(Uuid::now_v7())],
            ),
            not_found("recurring"),
        ),
        (
            set_payers(loan, vec![rest_payer(elsewhere)]),
            not_found("recurring"),
        ),
        (
            set_payers(
                loan,
                vec![share_payer(matteo, 5_000), share_payer(salary, 5_000)],
            ),
            invalid("a loan links an expense recurring"),
        ),
        (
            set_payers(loan, vec![rest_payer(archived)]),
            invalid("recurring is archived"),
        ),
        (
            set_payers(
                loan,
                vec![fixed_payer(matteo, 100), rest_payer(taken_template)],
            ),
            invalid("recurring is linked to another loan"),
        ),
        (
            set_payers(loan, vec![rest_payer(held_by_archived)]),
            invalid("recurring is linked to another loan"),
        ),
    ];
    for (cmd, err) in cases {
        refused(&mut fx, cmd, &err);
    }
    assert!(
        loans_of(&fx)
            .iter()
            .find(|l| l.id == loan)
            .unwrap()
            .payers
            .is_empty()
    );
    assert_eq!(
        loans_of(&fx).iter().find(|l| l.id == other).unwrap().payers,
        vec![rest_payer(taken_template)]
    );
}

#[test]
fn linked_installments_give_each_payer_its_part_and_a_rate_change_moves_only_the_rest() {
    let mut fx = setup();
    let matteo = fx.id(expense_template(79_000, 16, day(2026, 1, 1)));
    let elisa = fx.id(expense_template(101_020, 5, day(2026, 1, 1)));
    let loan = fx.id(loan_cmd("Mutuo", real_mortgage()));
    fx.run(set_payers(
        loan,
        vec![fixed_payer(matteo, 79_000), rest_payer(elisa)],
    ));
    fx.run(event_cmd(loan, rate_change(day(2027, 8, 31), 35_000)));

    let rows = fx.core.loan_schedule(fx.vault, loan).unwrap().rows;
    let linked = fx.core.linked_installments(fx.vault).unwrap();
    assert_eq!(linked.len(), 2 * rows.len());
    for (row, pair) in rows.iter().zip(linked.chunks(2)) {
        let due = row.payment + row.fee;
        let first = due.min(79_000);
        assert_eq!(
            pair,
            [
                LinkedInstallment {
                    recurring_id: matteo,
                    due_date: row.due_date,
                    amount: first,
                },
                LinkedInstallment {
                    recurring_id: elisa,
                    due_date: row.due_date,
                    amount: due - first,
                },
            ]
        );
    }
    assert_eq!((linked[0].amount, linked[1].amount), (79_000, 22_020));
    // After the rate change Matteo still pays 790,00; Elisa takes the rest.
    let after = rows
        .iter()
        .position(|row| row.due_date > day(2027, 8, 31))
        .unwrap();
    let due_after = rows[after].payment + rows[after].fee;
    assert_ne!(due_after, 101_020);
    assert_eq!(linked[2 * after].amount, 79_000);
    assert_eq!(linked[2 * after + 1].amount, due_after - 79_000);
}

/// Three equal shares: the cent the rounding leaves goes to the earliest
/// payer with the largest remainder.
#[test]
fn shares_split_by_largest_remainder() {
    let mut fx = setup();
    let templates: Vec<Uuid> = (0..3).map(|_| fx.id(rent_cmd())).collect();
    // 1.000,00 in 10 installments, no interest: 100,00 + 0,01 fee each.
    let loan = fx.id(loan_cmd(
        "Divano",
        LoanTerms {
            installment_fee: 1,
            ..loan_terms(100_000, 0, 10, day(2026, 1, 10))
        },
    ));
    fx.run(set_payers(
        loan,
        templates
            .iter()
            .map(|&t| share_payer(t, 3_333))
            .take(2)
            .chain(std::iter::once(share_payer(templates[2], 3_334)))
            .collect(),
    ));
    let linked = fx.core.linked_installments(fx.vault).unwrap();
    // 100,01 × 33,33% = 33,333333, × 33,34% = 33,343334: 33,33 + 33,33 +
    // 33,34 leave one cent, to the largest remainder, the third.
    let first: Vec<i64> = linked[..3].iter().map(|l| l.amount).collect();
    assert_eq!(first, vec![3_333, 3_333, 3_335]);
    assert_eq!(first.iter().sum::<i64>(), 10_001);
}

#[test]
fn fixed_parts_above_the_installment_are_cut_and_warned() {
    let mut fx = setup();
    let a = fx.id(rent_cmd());
    let b = fx.id(rent_cmd());
    // 1.000,00 in 10 installments of 100,00, no interest.
    let loan = fx.id(loan_cmd(
        "Divano",
        loan_terms(100_000, 0, 10, day(2026, 1, 10)),
    ));
    fx.run(set_payers(
        loan,
        vec![fixed_payer(a, 12_000), rest_payer(b)],
    ));
    let linked = fx.core.linked_installments(fx.vault).unwrap();
    assert_eq!((linked[0].amount, linked[1].amount), (10_000, 0));
    let overview = overview_on(&fx, day(2026, 1, 1)).remove(0);
    assert_eq!(
        overview.warnings,
        vec![LoanWarning::FixedPartsAboveInstallment { number: 1 }]
    );
    // Below the installment: no warning.
    fx.run(set_payers(loan, vec![fixed_payer(a, 9_000), rest_payer(b)]));
    assert!(overview_on(&fx, day(2026, 1, 1))[0].warnings.is_empty());
    // The schedule itself never carries it.
    fx.run(set_payers(
        loan,
        vec![fixed_payer(a, 12_000), rest_payer(b)],
    ));
    assert!(
        fx.core
            .loan_schedule(fx.vault, loan)
            .unwrap()
            .warnings
            .is_empty()
    );
}

/// The real vault's story: Matteo's template recorded Jan-Aug on the 5th,
/// then moved to the 16th; Elisa's rows were edited to her part. Counted by
/// month, both have 11 months; each sums its rows' own amounts.
#[test]
fn the_overview_counts_each_payers_runs_by_month_and_sums_their_amounts() {
    let mut fx = setup();
    let matteo = fx.id(expense_template(79_000, 5, day(2026, 1, 1)));
    let elisa = fx.id(expense_template(101_020, 5, day(2025, 7, 1)));
    let loan = fx.id(linked_loan_cmd("Mutuo casa", real_mortgage(), elisa));
    fx.run(set_payers(
        loan,
        vec![fixed_payer(matteo, 79_000), rest_payer(elisa)],
    ));
    for month in 1..=8 {
        fx.run(execute_recurring_cmd(matteo, day(2026, month, 5), None));
    }
    fx.run(Command::UpdateRecurring {
        recurring_id: matteo,
        patch: sparagne_core::RecurringPatch {
            schedule: Some(monthly_from(16, day(2026, 1, 1))),
            ..sparagne_core::RecurringPatch::default()
        },
    });
    // The day-16 period of a month already recorded on the 5th: skipped.
    fx.run(Command::SkipRecurring {
        recurring_id: matteo,
        period_date: day(2026, 8, 16),
    });
    for month in 9..=11 {
        fx.run(execute_recurring_cmd(matteo, day(2026, month, 16), None));
    }
    // Before the first due date's month: not the loan's.
    fx.run(execute_recurring_cmd(elisa, day(2025, 7, 5), Some(22_020)));
    // Voided: not counted.
    let voided = fx.id(execute_recurring_cmd(elisa, day(2025, 8, 5), Some(22_020)));
    fx.run(Command::VoidTransaction {
        transaction_id: voided,
    });
    for month in 1..=12 {
        fx.run(execute_recurring_cmd(
            elisa,
            day(2026, month, 5),
            Some(22_020),
        ));
    }

    let today = day(2026, 12, 10);
    let overview = overview_on(&fx, today).remove(0);
    assert_eq!(
        overview.payers,
        vec![
            PayerOverview {
                recurring_id: matteo,
                registered_count: 11,
                registered_amount: 11 * 79_000,
            },
            // December's run is in today's month: counted, although its
            // installment is not due yet.
            PayerOverview {
                recurring_id: elisa,
                registered_count: 12,
                registered_amount: 12 * 22_020,
            },
        ]
    );
    // August 2025 to November 2026 are due; both recorded January to
    // November 2026.
    assert_eq!(overview.paid_count, 16);
    assert_eq!(overview.registered_months, Some(11));
    // The amount is over the months due, like `due_amount`: December's
    // run waits for its installment.
    assert_eq!(overview.registered_amount, 11 * 79_000 + 11 * 22_020);
    assert_eq!(overview.due_amount, 16 * 101_020);
    // The contract installment ends the loan early with a smaller last
    // one, below Matteo's 790,00: the only warning.
    let last = fx
        .core
        .loan_schedule(fx.vault, loan)
        .unwrap()
        .rows
        .pop()
        .unwrap();
    assert!(last.payment + last.fee < 79_000);
    assert_eq!(
        overview.warnings,
        vec![LoanWarning::FixedPartsAboveInstallment {
            number: last.number
        }]
    );

    // A month only one payer recorded does not count for the loan.
    let june = fx
        .core
        .recurring_runs(fx.vault, matteo)
        .unwrap()
        .into_iter()
        .find(|run| run.period_date == day(2026, 6, 5))
        .unwrap()
        .transaction_id
        .unwrap();
    fx.run(Command::VoidTransaction {
        transaction_id: june,
    });
    let overview = overview_on(&fx, today).remove(0);
    assert_eq!(overview.registered_months, Some(10));
    assert_eq!(overview.payers[0].registered_count, 10);
    assert_eq!(overview.payers[1].registered_count, 12);
}

// ---------------------------------------------------------------------------
// Owners and homes
// ---------------------------------------------------------------------------

fn owners(list: &[(&str, u32)]) -> Vec<OwnerShare> {
    list.iter()
        .map(|&(person, share_bp)| OwnerShare {
            person: person.to_string(),
            share_bp,
        })
        .collect()
}

fn home_cmd(name: &str, owners: Vec<OwnerShare>) -> Command {
    Command::CreateAsset {
        asset_kind: AssetKind::Home,
        name: name.to_string(),
        note: None,
        value: 30_000_000,
        acquired_on: day(2025, 7, 15),
        owners,
    }
}

fn set_owners(loan_id: Uuid, owners: Vec<OwnerShare>) -> Command {
    Command::SetLoanOwners { loan_id, owners }
}

fn set_asset(loan_id: Uuid, asset_id: Option<Uuid>) -> Command {
    Command::SetLoanAsset { loan_id, asset_id }
}

#[test]
fn set_loan_owners_keeps_a_valid_list_and_refuses_the_others() {
    let mut fx = setup();
    let loan = fx.id(loan_cmd("Auto", mortgage()));
    let first = |fx: &Fx| {
        let loan = loans_of(fx).remove(0);
        (loan.owners, loan.owners_set)
    };
    assert_eq!(first(&fx), (owners(&[("alice", 10_000)]), false));

    fx.run(set_owners(
        loan,
        owners(&[(" matteo ", 7_000), ("elisa", 3_000)]),
    ));
    assert_eq!(
        first(&fx),
        (owners(&[("matteo", 7_000), ("elisa", 3_000)]), true)
    );
    fx.run(set_owners(
        loan,
        owners(&[("a", 3_333), ("b", 3_333), ("c", 3_334)]),
    ));

    let nine: Vec<(String, u32)> = (0..9).map(|n| (format!("p{n}"), 1_111)).collect();
    let nine: Vec<OwnerShare> = nine
        .iter()
        .map(|(person, share_bp)| OwnerShare {
            person: person.clone(),
            share_bp: *share_bp,
        })
        .collect();
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign = run(&mut fx.core, elsewhere_vault, loan_cmd("Altro", mortgage()))
        .result_id
        .unwrap();
    let archived = fx.id(loan_cmd("Vecchio", mortgage()));
    fx.run(Command::ArchiveLoan { loan_id: archived });
    for (cmd, err) in [
        (
            set_owners(loan, Vec::new()),
            invalid("owners must be 1..=8"),
        ),
        (set_owners(loan, nine), invalid("owners must be 1..=8")),
        (
            set_owners(loan, owners(&[("  ", 10_000)])),
            invalid("an owner must have a name"),
        ),
        (
            set_owners(loan, owners(&[("bob", 5_000), (" bob", 5_000)])),
            invalid("bob is named twice among the owners"),
        ),
        (
            set_owners(loan, owners(&[("bob", 0), ("carl", 10_000)])),
            invalid("a share must be 1..=10000"),
        ),
        (
            set_owners(loan, owners(&[("bob", 5_000), ("carl", 4_999)])),
            invalid("the shares must sum to 10000"),
        ),
        (
            set_owners(loan, owners(&[("bob", 5_000), ("carl", 5_001)])),
            invalid("the shares must sum to 10000"),
        ),
        (
            set_owners(archived, owners(&[("bob", 10_000)])),
            invalid("loan is archived"),
        ),
        (
            set_owners(foreign, owners(&[("bob", 10_000)])),
            not_found("loan"),
        ),
    ] {
        refused(&mut fx, cmd, &err);
    }
}

#[test]
fn a_loan_on_an_active_home_takes_the_homes_owners() {
    let mut fx = setup();
    let casa = fx.id(home_cmd(
        "Casa",
        owners(&[("matteo", 5_000), ("elisa", 5_000)]),
    ));
    let mutuo = fx.id(loan_cmd("Mutuo", mortgage()));
    let lavori = fx.id(loan_cmd("Lavori", mortgage()));
    let by_id = |fx: &Fx, id: Uuid| loans_of(fx).into_iter().find(|l| l.id == id).unwrap();

    // Many loans on one home; the loan's own owners are kept but ignored.
    fx.run(set_owners(mutuo, owners(&[("matteo", 10_000)])));
    assert_eq!(fx.run(set_asset(mutuo, Some(casa))).result_id, None);
    fx.run(set_asset(lavori, Some(casa)));
    fx.run(set_asset(lavori, Some(casa)));
    for id in [mutuo, lavori] {
        let loan = by_id(&fx, id);
        assert_eq!(loan.asset_id, Some(casa));
        assert_eq!(loan.owners, owners(&[("matteo", 5_000), ("elisa", 5_000)]));
        assert!(loan.owners_set);
    }
    // Owners set while on the home: stored, the home still decides.
    fx.run(set_owners(lavori, owners(&[("elisa", 10_000)])));
    assert_eq!(
        by_id(&fx, lavori).owners,
        owners(&[("matteo", 5_000), ("elisa", 5_000)])
    );

    // The home's owners change: so do its loans'.
    fx.run(Command::UpdateAsset {
        asset_id: casa,
        patch: AssetPatch {
            owners: Some(owners(&[("matteo", 7_000), ("elisa", 3_000)])),
            ..AssetPatch::default()
        },
    });
    assert_eq!(
        by_id(&fx, mutuo).owners,
        owners(&[("matteo", 7_000), ("elisa", 3_000)])
    );

    // An archived home: its loans stay on it and fall back to their own
    // owners, or their author.
    fx.run(Command::ArchiveAsset { asset_id: casa });
    let lonely = fx.id(loan_cmd("Senza", mortgage()));
    fx.run(set_asset(lonely, None));
    assert_eq!(by_id(&fx, mutuo).asset_id, Some(casa));
    assert_eq!(by_id(&fx, mutuo).owners, owners(&[("matteo", 10_000)]));
    assert_eq!(by_id(&fx, lavori).owners, owners(&[("elisa", 10_000)]));
    let lonely = by_id(&fx, lonely);
    assert_eq!(
        (lonely.asset_id, lonely.owners, lonely.owners_set),
        (None, owners(&[("alice", 10_000)]), false)
    );
    // Archived: nothing new goes on it; taking a loan off still works.
    refused(
        &mut fx,
        set_asset(lonely.id, Some(casa)),
        &invalid("asset is archived"),
    );
    fx.run(Command::RestoreAsset { asset_id: casa });
    fx.run(set_asset(mutuo, None));
    assert_eq!(by_id(&fx, mutuo).asset_id, None);
    assert_eq!(by_id(&fx, mutuo).owners, owners(&[("matteo", 10_000)]));
}

#[test]
fn set_loan_asset_refuses_what_is_not_the_vaults() {
    let mut fx = setup();
    let casa = fx.id(home_cmd("Casa", owners(&[("alice", 10_000)])));
    let loan = fx.id(loan_cmd("Mutuo", mortgage()));
    let archived = fx.id(loan_cmd("Vecchio", mortgage()));
    fx.run(Command::ArchiveLoan { loan_id: archived });
    let (elsewhere_vault, _) = other_vault(&mut fx.core);
    let foreign_home = run(
        &mut fx.core,
        elsewhere_vault,
        home_cmd("Altra", owners(&[("alice", 10_000)])),
    )
    .result_id
    .unwrap();
    let foreign_loan = run(&mut fx.core, elsewhere_vault, loan_cmd("Altro", mortgage()))
        .result_id
        .unwrap();
    for (cmd, err) in [
        (set_asset(loan, Some(Uuid::now_v7())), not_found("asset")),
        (set_asset(loan, Some(foreign_home)), not_found("asset")),
        (set_asset(foreign_loan, Some(casa)), not_found("loan")),
        (set_asset(Uuid::now_v7(), Some(casa)), not_found("loan")),
        (set_asset(archived, Some(casa)), invalid("loan is archived")),
        (set_asset(archived, None), invalid("loan is archived")),
    ] {
        refused(&mut fx, cmd, &err);
    }
}

#[test]
fn a_replayed_log_gives_the_same_payers_owners_and_homes() {
    let mut fx = setup();
    let matteo = fx.id(expense_template(79_000, 16, day(2026, 1, 1)));
    let elisa = fx.id(expense_template(101_020, 5, day(2026, 1, 1)));
    let casa = fx.id(home_cmd(
        "Casa",
        owners(&[("matteo", 5_000), ("elisa", 5_000)]),
    ));
    let mutuo = fx.id(linked_loan_cmd("Mutuo", real_mortgage(), elisa));
    let auto = fx.id(loan_cmd("Auto", mortgage()));
    fx.run(set_payers(
        mutuo,
        vec![fixed_payer(matteo, 79_000), rest_payer(elisa)],
    ));
    fx.run(set_asset(mutuo, Some(casa)));
    fx.run(set_owners(auto, owners(&[("matteo", 10_000)])));
    fx.run(execute_recurring_cmd(elisa, day(2026, 1, 5), Some(22_020)));
    fx.run(Command::ArchiveAsset { asset_id: casa });
    fx.run(Command::RestoreAsset { asset_id: casa });

    let fresh = replayed(&fx.core, fx.vault);
    assert_eq!(fresh.loans(fx.vault).unwrap(), loans_of(&fx));
    assert_eq!(
        fresh.assets(fx.vault).unwrap(),
        fx.core.assets(fx.vault).unwrap()
    );
    let today = day(2026, 12, 10);
    assert_eq!(
        fresh.loan_overview(fx.vault, today).unwrap(),
        overview_on(&fx, today)
    );
    assert_eq!(
        fresh.linked_installments(fx.vault).unwrap(),
        fx.core.linked_installments(fx.vault).unwrap()
    );
}

/// What replaying a version 6 link writes on version 7 is what the
/// migration writes for it (`store.rs`): one payer, ordinal 0, both part
/// columns NULL.
#[test]
fn the_old_link_replayed_writes_the_row_the_migration_writes() {
    let db = TempDb::new("loan-payers");
    let mut core = Core::open(db.path()).unwrap();
    let vault = create_vault(&mut core, "alice", "Casa");
    run(&mut core, vault, wallet_cmd("Cash", 0));
    let template = run(&mut core, vault, rent_cmd()).result_id.unwrap();
    let linked = run(
        &mut core,
        vault,
        linked_loan_cmd("Mutuo", mortgage(), template),
    )
    .result_id
    .unwrap();
    let other_template = run(&mut core, vault, rent_cmd()).result_id.unwrap();
    let relinked = run(&mut core, vault, loan_cmd("Cucina", mortgage()))
        .result_id
        .unwrap();
    run(&mut core, vault, link(relinked, Some(other_template)));
    run(&mut core, vault, loan_cmd("Auto", mortgage()));
    drop(core);

    let conn = Connection::open(db.path()).unwrap();
    let mut stmt = conn
        .prepare(
            "SELECT loan_id, ordinal, recurring_id, share_bp, fixed_amount
             FROM loan_payers ORDER BY recurring_id",
        )
        .unwrap();
    type PayerRow = (Uuid, i64, Uuid, Option<i64>, Option<i64>);
    let rows: Vec<PayerRow> = stmt
        .query_map([], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(
        rows,
        vec![
            (linked, 0, template, None, None),
            (relinked, 0, other_template, None, None),
        ]
    );
}
