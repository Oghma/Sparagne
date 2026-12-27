#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::HashMap;

use jiff::ToSpan;

use super::*;

/// The largest amount the engine accepts, 100 M€.
const MAX_AMOUNT: i64 = 10_000_000_000;

fn date(year: i16, month: i8, day: i8) -> Date {
    Date::new(year, month, day).unwrap()
}

fn terms(principal: i64, annual_rate_ppm: u32, months: u32) -> LoanTerms {
    LoanTerms {
        principal,
        annual_rate_ppm,
        months,
        first_due: date(2026, 1, 31),
        installment: LoanInstallment::Computed,
        upfront_fees: 0,
        installment_fee: 0,
    }
}

fn contract(mut terms: LoanTerms, amount: i64) -> LoanTerms {
    terms.installment = LoanInstallment::Contract { amount };
    terms
}

fn id(n: u128) -> Uuid {
    Uuid::from_u128(n)
}

fn prepayment(n: u128, date: Date, amount: i64, mode: PrepaymentMode) -> LoanEventView {
    LoanEventView {
        id: id(n),
        event: LoanEvent::Prepayment {
            date,
            amount,
            mode,
            fee: 0,
        },
    }
}

fn rate_change(
    n: u128,
    date: Date,
    annual_rate_ppm: u32,
    installment: LoanInstallment,
) -> LoanEventView {
    LoanEventView {
        id: id(n),
        event: LoanEvent::RateChange {
            date,
            annual_rate_ppm,
            installment,
        },
    }
}

/// The due date of installment `number` of `terms`.
fn due(terms: &LoanTerms, number: u32) -> Date {
    *due_dates(terms.first_due, number).last().unwrap()
}

fn plus_days(day: Date, days: i64) -> Date {
    day.checked_add(days.days()).unwrap()
}

fn run(terms: &LoanTerms, events: &[LoanEventView]) -> LoanSchedule {
    let schedule = schedule(terms, events).unwrap();
    assert_invariants(terms, events, &schedule);
    schedule
}

/// What every schedule keeps, whatever its terms and events.
fn assert_invariants(terms: &LoanTerms, events: &[LoanEventView], s: &LoanSchedule) {
    let dates = due_dates(terms.first_due, terms.months);
    assert!(s.rows.len() <= dates.len());
    let by_id: HashMap<Uuid, LoanEvent> = events.iter().map(|e| (e.id, e.event)).collect();

    // Every event is applied once, in its window, or warned after the end.
    let mut seen: Vec<Uuid> = s.event_ids_before_first.clone();
    for event_id in &s.event_ids_before_first {
        assert!(by_id[event_id].date() < dates[0]);
    }
    for (index, row) in s.rows.iter().enumerate() {
        for event_id in &row.event_ids {
            let day = by_id[event_id].date();
            assert!(day >= dates[index]);
            if let Some(next) = dates.get(index + 1) {
                assert!(day < *next);
            }
        }
        let ranks: Vec<(u8, Uuid)> = row
            .event_ids
            .iter()
            .map(|event_id| (rank(&by_id[event_id]), *event_id))
            .collect();
        assert!(ranks.is_sorted(), "repayments first, then by id");
        seen.extend(&row.event_ids);
    }
    for warning in &s.warnings {
        match warning {
            LoanWarning::EventAfterEnd { event_id } => seen.push(*event_id),
            LoanWarning::PrepaymentClipped { event_id } => {
                assert!(matches!(by_id[event_id], LoanEvent::Prepayment { .. }));
                assert!(!s.warnings.contains(&LoanWarning::EventAfterEnd {
                    event_id: *event_id
                }));
            }
            LoanWarning::Balloon { amount } => assert!(*amount > 0),
            LoanWarning::InstallmentBelowInterest { number } => {
                assert!((1..=terms.months).contains(number));
            }
            LoanWarning::FixedPartsAboveInstallment { .. } => {
                panic!("a schedule knows nothing of the payers")
            }
        }
    }
    seen.sort();
    let mut all: Vec<Uuid> = events.iter().map(|e| e.id).collect();
    all.sort();
    assert_eq!(seen, all, "every event applied once or after the end");

    // Each row: due date, split, rate, residual.
    let mut rate = terms.annual_rate_ppm;
    for event_id in &s.event_ids_before_first {
        if let LoanEvent::RateChange {
            annual_rate_ppm, ..
        } = by_id[event_id]
        {
            rate = annual_rate_ppm;
        }
    }
    let mut previous: Option<i64> = s
        .event_ids_before_first
        .is_empty()
        .then_some(terms.principal);
    let mut capital = 0;
    for (index, row) in s.rows.iter().enumerate() {
        assert_eq!(row.number, u32::try_from(index + 1).unwrap());
        assert_eq!(row.due_date, dates[index]);
        assert_eq!(row.annual_rate_ppm, rate);
        assert!(row.interest >= 0 && row.capital >= 0 && row.residual >= 0);
        assert_eq!(row.payment, row.interest + row.capital);
        assert_eq!(row.fee, terms.installment_fee);
        if let Some(before) = previous {
            assert_eq!(row.interest, monthly_interest(before, rate).unwrap());
            assert!(row.capital <= before);
            assert!(row.residual <= before - row.capital);
        }
        previous = Some(row.residual);
        capital += row.capital;
        for event_id in &row.event_ids {
            if let LoanEvent::RateChange {
                annual_rate_ppm, ..
            } = by_id[event_id]
            {
                rate = annual_rate_ppm;
            }
        }
    }
    // The installment holds between events, the last one aside.
    for pair in s.rows.windows(2).take(s.rows.len().saturating_sub(2)) {
        if pair[0].event_ids.is_empty() {
            assert_eq!(pair[0].payment, pair[1].payment, "row {}", pair[1].number);
        }
    }

    // The debt is repaid exactly once.
    assert_eq!(capital + s.total_prepaid, terms.principal);
    match s.rows.last() {
        Some(last) => assert_eq!(last.residual, 0),
        None => assert_eq!(s.total_prepaid, terms.principal),
    }

    // Totals.
    let rows = i64::try_from(s.rows.len()).unwrap();
    assert_eq!(
        s.total_interest,
        s.rows.iter().map(|r| r.interest).sum::<i64>()
    );
    assert_eq!(s.total_fees, terms.installment_fee * rows);
    let payments: i64 = s.rows.iter().map(|r| r.payment).sum();
    assert_eq!(
        s.total_cost,
        payments + terms.upfront_fees + s.total_fees + s.total_prepaid + s.total_penalties
            - terms.principal
    );
    assert_eq!(
        s.total_cost,
        s.total_interest + terms.upfront_fees + s.total_fees + s.total_penalties
    );
}

#[test]
fn monthly_interest_is_rounded_half_up() {
    assert_eq!(monthly_interest(20_000_000, 30_000).unwrap(), 50_000);
    assert_eq!(monthly_interest(1_000_000, 75_000).unwrap(), 6_250);
    // 1 × 6% / 12 = 0.005 € exactly: half a cent goes up.
    assert_eq!(monthly_interest(1, 6_000_000).unwrap(), 1);
    assert_eq!(monthly_interest(1, 5_999_999).unwrap(), 0);
    assert_eq!(monthly_interest(0, 500_000).unwrap(), 0);
    assert_eq!(monthly_interest(12_345, 0).unwrap(), 0);
    assert_eq!(monthly_interest(MAX_AMOUNT, 500_000).unwrap(), 416_666_667);
}

/// principal, TAN, months, upfront fees, installment fee → installment,
/// last payment, rows, total interest, TAEG; worked out with exact
/// rationals (Python `fractions`/`decimal`), not with this module.
#[allow(clippy::type_complexity)]
const REFERENCE: [(i64, u32, u32, i64, i64, i64, i64, usize, i64, Option<u32>); 21] = [
    // 200 000 € at 3% over 25 years, 10 000 € at 7.5% over 5.
    (
        20_000_000,
        30_000,
        300,
        0,
        0,
        94_842,
        94_960,
        300,
        8_452_718,
        Some(30_416),
    ),
    (
        1_000_000,
        75_000,
        60,
        0,
        0,
        20_038,
        20_035,
        60,
        202_277,
        Some(77_633),
    ),
    (1, 1, 1, 0, 0, 1, 1, 1, 0, Some(0)),
    // 0.04 cent rounds to nothing: the debt never goes down.
    (1, 500_000, 600, 0, 0, 0, 1, 600, 0, None),
    (100, 1, 600, 0, 0, 0, 100, 600, 0, None),
    (
        1_000_000_000,
        1,
        1,
        0,
        0,
        1_000_000_083,
        1_000_000_083,
        1,
        83,
        Some(1),
    ),
    // Exactly 500 000 062.500 001 and 500 000 437.500 043 cents: a
    // fixed point on 1 − v^n would round both down.
    (
        1_000_000_000,
        1,
        2,
        0,
        0,
        500_000_063,
        500_000_062,
        2,
        125,
        Some(1),
    ),
    (
        1_000_000_000,
        7,
        2,
        0,
        0,
        500_000_438,
        500_000_437,
        2,
        875,
        Some(7),
    ),
    // At 50% over 50 years the first capital share is under a cent.
    (
        1_000_000_000,
        500_000,
        600,
        0,
        0,
        41_666_667,
        1_041_666_667,
        600,
        25_000_000_200,
        None,
    ),
    (
        999_999_999,
        499_999,
        599,
        0,
        0,
        41_666_583,
        1_041_666_582,
        599,
        24_958_283_217,
        None,
    ),
    (
        1_000_000_000,
        150_000,
        600,
        0,
        0,
        12_507_247,
        12_473_356,
        600,
        6_504_314_309,
        Some(160_755),
    ),
    (12_345, 12_345, 12, 0, 0, 1_036, 1_031, 12, 82, Some(12_313)),
    (
        50_000_000,
        45_000,
        360,
        0,
        0,
        253_343,
        253_093,
        360,
        41_203_230,
        Some(45_940),
    ),
    (
        3_000_000,
        89_900,
        84,
        0,
        0,
        48_252,
        48_251,
        84,
        1_053_167,
        Some(93_698),
    ),
    (
        25_000_000,
        39_000,
        240,
        0,
        0,
        150_181,
        150_186,
        240,
        11_043_445,
        Some(39_705),
    ),
    (
        15_000_000,
        31_250,
        300,
        0,
        0,
        72_111,
        72_000,
        300,
        6_633_189,
        Some(31_702),
    ),
    (
        983_258_730,
        220_502,
        349,
        0,
        0,
        18_099_008,
        18_110_000,
        349,
        5_333_306_054,
        Some(244_210),
    ),
    // A zero rate: ceil(P / n), the last one smaller.
    (1_000, 0, 3, 0, 0, 334, 332, 3, 0, Some(0)),
    (
        999_999_999,
        0,
        600,
        0,
        0,
        1_666_667,
        1_666_466,
        600,
        0,
        Some(0),
    ),
    // Fees in the TAEG.
    (
        1_000_000,
        75_000,
        60,
        30_000,
        200,
        20_038,
        20_035,
        60,
        202_277,
        Some(96_166),
    ),
    (
        20_000_000,
        30_000,
        300,
        350_000,
        150,
        94_842,
        94_960,
        300,
        8_452_718,
        Some(32_227),
    ),
];

#[test]
fn schedules_match_the_exact_reference_table() {
    for (principal, rate, months, upfront, fee, regular, last, rows, interest, taeg) in REFERENCE {
        let case = (principal, rate, months);
        assert_eq!(
            installment(principal, rate, months).unwrap(),
            regular,
            "{case:?}"
        );
        let mut loan = terms(principal, rate, months);
        loan.upfront_fees = upfront;
        loan.installment_fee = fee;
        let s = run(&loan, &[]);
        assert_eq!(s.rows.len(), rows, "{case:?}");
        assert_eq!(s.rows.last().unwrap().payment, last, "{case:?}");
        assert_eq!(s.total_interest, interest, "{case:?}");
        assert_eq!(s.taeg_ppm, taeg, "{case:?}");
    }
}

#[test]
fn a_mortgage_and_a_personal_loan_match_the_bank() {
    let mortgage = run(&terms(20_000_000, 30_000, 300), &[]);
    assert_eq!(mortgage.rows[0].payment, 94_842);
    assert_eq!(mortgage.rows[0].interest, 50_000);
    assert_eq!(mortgage.rows[0].capital, 44_842);
    assert_eq!(mortgage.rows[299].payment, 94_960);
    assert_eq!(mortgage.total_interest, 8_452_718);
    assert!(mortgage.warnings.is_empty());

    let personal = run(&terms(1_000_000, 75_000, 60), &[]);
    assert_eq!(personal.rows.len(), 60);
    assert!(personal.rows[..59].iter().all(|r| r.payment == 20_038));
    assert_eq!(personal.rows[59].payment, 20_035);
    assert_eq!(personal.total_interest, 202_277);
    assert_eq!(personal.total_cost, 202_277);
    // TAEG without fees 7.763%, and back to the 7.5% TAN.
    assert_eq!(personal.taeg_ppm, Some(77_633));
    assert_eq!(tan_from_taeg(77_633).unwrap(), 75_000);
}

#[test]
fn installment_at_a_zero_rate_is_the_ceiling() {
    assert_eq!(installment(1_000, 0, 3).unwrap(), 334);
    assert_eq!(installment(900, 0, 3).unwrap(), 300);
    assert_eq!(installment(1, 0, 600).unwrap(), 1);
    let s = run(&terms(1_000, 0, 3), &[]);
    let payments: Vec<i64> = s.rows.iter().map(|r| r.payment).collect();
    assert_eq!(payments, [334, 334, 332]);
    // The ceiling can repay before the last month: 10 cents in 6.
    assert_eq!(run(&terms(10, 0, 6), &[]).rows.len(), 5);
}

#[test]
fn installment_refuses_out_of_bounds() {
    for (principal, rate, months, code) in [
        (0, 30_000, 12, "invalid_amount"),
        (-1, 30_000, 12, "invalid_amount"),
        (1_000, 30_000, 0, "invalid_command"),
        (1_000, 30_000, 601, "invalid_command"),
        (1_000, 500_001, 12, "invalid_amount"),
    ] {
        let err = installment(principal, rate, months).unwrap_err();
        assert_eq!(err.code(), code, "{err}");
    }
}

#[test]
fn the_largest_amounts_never_overflow() {
    for rate in [0, 1, 30_000, 499_999, 500_000] {
        for months in [1, 2, 299, 600] {
            let r = installment(MAX_AMOUNT, rate, months).unwrap();
            assert!(i128::from(r) * i128::from(months) >= i128::from(MAX_AMOUNT));
            let mut loan = terms(MAX_AMOUNT, rate, months);
            loan.upfront_fees = MAX_AMOUNT;
            loan.installment_fee = MAX_AMOUNT;
            let events = [
                LoanEventView {
                    id: id(1),
                    event: LoanEvent::Prepayment {
                        date: loan.first_due,
                        amount: MAX_AMOUNT,
                        mode: PrepaymentMode::Lower,
                        fee: MAX_AMOUNT,
                    },
                },
                rate_change(2, date(2025, 1, 1), 500_000, LoanInstallment::Computed),
                rate_change(
                    3,
                    loan.first_due,
                    1,
                    LoanInstallment::Contract { amount: MAX_AMOUNT },
                ),
            ];
            run(&loan, &events);
            run(&loan, &events[1..]);
            run(&contract(loan, 1), &events[1..]);
            run(&contract(loan, 1), &[]);
            run(&contract(loan, MAX_AMOUNT), &[]);
            // The upfront fees take the whole principal: no TAEG.
            assert_eq!(run(&loan, &[]).taeg_ppm, None);
        }
    }
}

#[test]
fn due_dates_keep_the_day_and_clamp_to_the_month_end() {
    assert_eq!(
        due_dates(date(2026, 1, 31), 5),
        [
            date(2026, 1, 31),
            date(2026, 2, 28),
            date(2026, 3, 31),
            date(2026, 4, 30),
            date(2026, 5, 31)
        ]
    );
    assert_eq!(
        due_dates(date(2027, 12, 30), 4),
        [
            date(2027, 12, 30),
            date(2028, 1, 30),
            date(2028, 2, 29),
            date(2028, 3, 30)
        ]
    );
    assert_eq!(
        due_dates(date(2026, 11, 15), 3),
        [date(2026, 11, 15), date(2026, 12, 15), date(2027, 1, 15)]
    );
    let all = due_dates(date(2026, 1, 31), 600);
    assert_eq!(all.len(), 600);
    assert_eq!(all[599], date(2075, 12, 31));
    assert!(due_dates(date(2026, 1, 31), 0).is_empty());
}

#[test]
fn a_loan_running_past_the_calendar_ends_on_its_last_date() {
    let first_due = Date::MAX.checked_sub(3.months()).unwrap();
    let dates = due_dates(first_due, 12);
    assert!((1..12).contains(&dates.len()));
    let mut loan = terms(1_000_000, 75_000, 12);
    loan.first_due = first_due;
    let s = run(&loan, &[]);
    assert_eq!(s.rows.len(), dates.len());
    assert_eq!(s.rows.last().unwrap().residual, 0);
}

#[test]
fn a_contract_installment_above_the_formula_ends_early() {
    let s = run(&contract(terms(1_000_000, 75_000, 60), 25_000), &[]);
    assert!(s.rows.len() < 60);
    let (last, rest) = s.rows.split_last().unwrap();
    assert!(rest.iter().all(|r| r.payment == 25_000));
    assert!(last.payment <= 25_000);
    assert!(s.warnings.is_empty());
}

#[test]
fn a_contract_installment_below_the_formula_leaves_a_balloon() {
    let s = run(&contract(terms(1_000_000, 75_000, 60), 15_000), &[]);
    assert_eq!(s.rows.len(), 60);
    let last = s.rows[59].payment;
    assert!(last > 15_000);
    assert_eq!(
        s.warnings,
        [LoanWarning::Balloon {
            amount: last - 15_000
        }]
    );
}

#[test]
fn a_contract_installment_equal_to_the_formula_has_no_balloon() {
    // The last installment is 1.18 € above the others, from the
    // rounding: not a balloon.
    let computed = run(&terms(20_000_000, 30_000, 300), &[]);
    let same = run(&contract(terms(20_000_000, 30_000, 300), 94_842), &[]);
    assert_eq!(same.rows, computed.rows);
    assert!(same.warnings.is_empty());
}

#[test]
fn an_installment_below_the_interest_warns_and_still_ends() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[rate_change(
            1,
            due(&loan, 6),
            500_000,
            LoanInstallment::Contract { amount: 1_000 },
        )],
    );
    assert_eq!(s.rows.len(), 60);
    let stuck = s.rows[5].residual;
    assert!(
        s.rows[6..59]
            .iter()
            .all(|r| r.capital == 0 && r.residual == stuck && r.payment == r.interest)
    );
    assert_eq!(s.rows[59].capital, stuck);
    assert_eq!(
        s.warnings[0],
        LoanWarning::InstallmentBelowInterest { number: 7 }
    );
    assert_eq!(
        s.warnings[1],
        LoanWarning::Balloon {
            amount: s.rows[59].payment - 1_000
        }
    );
    assert_eq!(s.warnings.len(), 2);
}

#[test]
fn terms_that_never_cover_the_interest_have_no_taeg() {
    let s = run(&contract(terms(1_000_000, 75_000, 60), 6_000), &[]);
    assert_eq!(
        s.warnings[0],
        LoanWarning::InstallmentBelowInterest { number: 1 }
    );
    assert_eq!(s.rows.len(), 60);
    assert_eq!(s.taeg_ppm, None);
}

#[test]
fn the_taeg_counts_the_fees_and_ignores_the_events() {
    let mut loan = terms(1_000_000, 75_000, 60);
    loan.upfront_fees = 30_000;
    loan.installment_fee = 200;
    let alone = run(&loan, &[]);
    assert_eq!(alone.taeg_ppm, Some(96_166));
    let events = [
        prepayment(1, due(&loan, 12), 300_000, PrepaymentMode::Shorten),
        rate_change(2, due(&loan, 24), 120_000, LoanInstallment::Computed),
    ];
    assert_eq!(run(&loan, &events).taeg_ppm, Some(96_166));
    loan.upfront_fees = loan.principal;
    assert_eq!(run(&loan, &[]).taeg_ppm, None);
}

#[test]
fn a_prepayment_before_the_first_installment_lowers_the_amount_borrowed() {
    let loan = terms(20_000_000, 30_000, 300);
    let before = date(2026, 1, 10);
    let shorten = run(
        &loan,
        &[prepayment(1, before, 5_000_000, PrepaymentMode::Shorten)],
    );
    assert_eq!(shorten.event_ids_before_first, [id(1)]);
    assert_eq!(
        shorten.rows[0].interest,
        monthly_interest(15_000_000, 30_000).unwrap()
    );
    assert_eq!(shorten.rows[0].payment, 94_842);
    assert!(shorten.rows.len() < 300);

    let lower = run(
        &loan,
        &[prepayment(1, before, 5_000_000, PrepaymentMode::Lower)],
    );
    assert_eq!(lower.event_ids_before_first, [id(1)]);
    assert_eq!(
        lower.rows[0].payment,
        installment(15_000_000, 30_000, 300).unwrap()
    );
    assert_eq!(lower.rows.len(), 300);
}

#[test]
fn a_prepayment_of_the_whole_debt_before_the_first_installment_leaves_no_rows() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[
            prepayment(1, date(2026, 1, 1), 1_000_000, PrepaymentMode::Shorten),
            rate_change(2, date(2026, 1, 2), 60_000, LoanInstallment::Computed),
            prepayment(3, due(&loan, 3), 1_000, PrepaymentMode::Lower),
        ],
    );
    assert!(s.rows.is_empty());
    assert_eq!(s.event_ids_before_first, [id(1)]);
    assert_eq!(s.total_prepaid, 1_000_000);
    assert_eq!(s.total_cost, 0);
    assert_eq!(
        s.warnings,
        [
            LoanWarning::EventAfterEnd { event_id: id(2) },
            LoanWarning::EventAfterEnd { event_id: id(3) },
        ]
    );
    // The TAEG is the terms', events aside.
    assert_eq!(s.taeg_ppm, Some(77_633));
}

#[test]
fn shorten_keeps_the_installment_and_ends_earlier() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[prepayment(
            1,
            due(&loan, 12),
            300_000,
            PrepaymentMode::Shorten,
        )],
    );
    assert_eq!(s.rows[11].event_ids, [id(1)]);
    assert_eq!(s.total_prepaid, 300_000);
    assert!(s.rows.len() < 60);
    let (last, rest) = s.rows.split_last().unwrap();
    assert!(rest.iter().all(|r| r.payment == 20_038));
    assert!(last.payment <= 20_038);
    assert!(s.warnings.is_empty());
}

#[test]
fn lower_keeps_the_end_and_lowers_the_installment() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[prepayment(
            1,
            due(&loan, 12),
            300_000,
            PrepaymentMode::Lower,
        )],
    );
    assert_eq!(s.rows.len(), 60);
    let lowered = installment(s.rows[11].residual, 75_000, 48).unwrap();
    assert!(lowered < 20_038);
    assert!(s.rows[12..59].iter().all(|r| r.payment == lowered));
    assert!(s.warnings.is_empty());
}

#[test]
fn a_rate_change_applies_to_the_installments_due_after_its_date() {
    let loan = terms(20_000_000, 30_000, 300);
    let on = run(
        &loan,
        &[rate_change(
            1,
            due(&loan, 24),
            45_000,
            LoanInstallment::Computed,
        )],
    );
    assert_eq!(on.rows[23].annual_rate_ppm, 30_000);
    assert_eq!(on.rows[23].event_ids, [id(1)]);
    assert_eq!(on.rows[24].annual_rate_ppm, 45_000);
    assert_eq!(
        on.rows[24].payment,
        installment(on.rows[23].residual, 45_000, 276).unwrap()
    );
    // The number of installments stays.
    assert_eq!(on.rows.len(), 300);

    let day_before = plus_days(due(&loan, 24), -1);
    let before = run(
        &loan,
        &[rate_change(
            1,
            day_before,
            45_000,
            LoanInstallment::Computed,
        )],
    );
    assert_eq!(before.rows[22].event_ids, [id(1)]);
    assert_eq!(before.rows[23].annual_rate_ppm, 45_000);
    assert_eq!(
        before.rows[23].payment,
        installment(before.rows[22].residual, 45_000, 277).unwrap()
    );
    assert_eq!(before.rows.len(), 300);
}

#[test]
fn a_rate_change_with_the_banks_amount_takes_it() {
    let loan = terms(20_000_000, 30_000, 300);
    let s = run(
        &loan,
        &[rate_change(
            1,
            due(&loan, 24),
            45_000,
            LoanInstallment::Contract { amount: 120_000 },
        )],
    );
    assert_eq!(s.rows[24].payment, 120_000);
    assert!(s.rows.len() < 300);
    assert!(s.warnings.is_empty());
}

#[test]
fn prepayments_apply_before_rate_changes_and_then_by_id() {
    let loan = terms(1_000_000, 75_000, 60);
    let window = due(&loan, 12);
    let s = run(
        &loan,
        &[
            rate_change(1, window, 60_000, LoanInstallment::Computed),
            prepayment(3, plus_days(window, 10), 100_000, PrepaymentMode::Lower),
            prepayment(2, plus_days(window, 20), 50_000, PrepaymentMode::Shorten),
        ],
    );
    assert_eq!(s.rows[11].event_ids, [id(2), id(3), id(1)]);
    let base = run(&loan, &[]);
    assert_eq!(s.rows[11].residual, base.rows[11].residual - 150_000);
    assert_eq!(
        s.rows[12].payment,
        installment(s.rows[11].residual, 60_000, 48).unwrap()
    );
    assert_eq!(s.rows.len(), 60);
}

#[test]
fn a_banks_amount_wins_over_a_lower_prepayment_in_the_same_window() {
    let loan = terms(20_000_000, 30_000, 300);
    let s = run(
        &loan,
        &[
            rate_change(
                1,
                due(&loan, 24),
                45_000,
                LoanInstallment::Contract { amount: 90_000 },
            ),
            prepayment(2, due(&loan, 24), 1_000_000, PrepaymentMode::Lower),
        ],
    );
    assert_eq!(s.rows[23].event_ids, [id(2), id(1)]);
    assert_eq!(s.rows[24].payment, 90_000);
}

#[test]
fn a_prepayment_larger_than_the_debt_is_clipped_and_ends_the_loan() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[
            LoanEventView {
                id: id(1),
                event: LoanEvent::Prepayment {
                    date: due(&loan, 10),
                    amount: 2_000_000,
                    mode: PrepaymentMode::Shorten,
                    fee: 5_000,
                },
            },
            rate_change(
                2,
                plus_days(due(&loan, 10), 1),
                60_000,
                LoanInstallment::Computed,
            ),
            prepayment(3, due(&loan, 20), 1_000, PrepaymentMode::Lower),
        ],
    );
    let base = run(&loan, &[]);
    assert_eq!(s.rows.len(), 10);
    assert_eq!(s.rows[9].event_ids, [id(1)]);
    assert_eq!(s.total_prepaid, base.rows[9].residual);
    assert_eq!(s.total_penalties, 5_000);
    assert_eq!(
        s.warnings,
        [
            LoanWarning::PrepaymentClipped { event_id: id(1) },
            LoanWarning::EventAfterEnd { event_id: id(2) },
            LoanWarning::EventAfterEnd { event_id: id(3) },
        ]
    );
}

#[test]
fn a_prepayment_of_exactly_the_residual_is_not_clipped() {
    let loan = terms(1_000_000, 75_000, 60);
    let left = run(&loan, &[]).rows[9].residual;
    let s = run(
        &loan,
        &[prepayment(1, due(&loan, 10), left, PrepaymentMode::Lower)],
    );
    assert_eq!(s.rows.len(), 10);
    assert_eq!(s.total_prepaid, left);
    assert!(s.warnings.is_empty());
}

#[test]
fn events_after_the_last_installment_warn() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[
            prepayment(1, due(&loan, 60), 1_000, PrepaymentMode::Shorten),
            rate_change(2, date(2040, 1, 1), 60_000, LoanInstallment::Computed),
        ],
    );
    assert_eq!(s.rows, run(&loan, &[]).rows);
    assert_eq!(s.total_prepaid, 0);
    assert_eq!(
        s.warnings,
        [
            LoanWarning::EventAfterEnd { event_id: id(1) },
            LoanWarning::EventAfterEnd { event_id: id(2) },
        ]
    );
}

#[test]
fn an_event_after_a_shortened_end_warns() {
    let loan = terms(1_000_000, 75_000, 60);
    let s = run(
        &loan,
        &[
            prepayment(1, due(&loan, 12), 500_000, PrepaymentMode::Shorten),
            rate_change(2, due(&loan, 50), 60_000, LoanInstallment::Computed),
        ],
    );
    assert!(s.rows.len() < 50);
    assert_eq!(s.warnings, [LoanWarning::EventAfterEnd { event_id: id(2) }]);
}

#[test]
fn a_rate_change_after_a_shortening_keeps_the_shortened_end() {
    let loan = terms(20_000_000, 30_000, 300);
    let shortened = prepayment(1, due(&loan, 12), 5_000_000, PrepaymentMode::Shorten);
    let end = run(&loan, &[shortened]).rows.len();
    assert!(end < 300);
    let s = run(
        &loan,
        &[
            shortened,
            rate_change(2, due(&loan, 36), 45_000, LoanInstallment::Computed),
        ],
    );
    assert_eq!(s.rows.len(), end);
    let s = run(
        &loan,
        &[
            shortened,
            prepayment(2, due(&loan, 36), 1_000_000, PrepaymentMode::Lower),
        ],
    );
    assert_eq!(s.rows.len(), end);
}

#[test]
fn the_totals_add_up() {
    let mut loan = terms(20_000_000, 30_000, 300);
    loan.upfront_fees = 350_000;
    loan.installment_fee = 150;
    let s = run(
        &loan,
        &[LoanEventView {
            id: id(1),
            event: LoanEvent::Prepayment {
                date: due(&loan, 60),
                amount: 2_000_000,
                mode: PrepaymentMode::Shorten,
                fee: 20_000,
            },
        }],
    );
    let rows = i64::try_from(s.rows.len()).unwrap();
    assert_eq!(s.total_fees, 150 * rows);
    assert_eq!(s.total_prepaid, 2_000_000);
    assert_eq!(s.total_penalties, 20_000);
    assert_eq!(
        s.total_cost,
        s.total_interest + 350_000 + 150 * rows + 20_000
    );
}

#[test]
fn schedule_refuses_terms_and_events_out_of_bounds() {
    let good = terms(1_000_000, 75_000, 60);
    let mut bad_terms = Vec::new();
    for change in 0..8 {
        let mut loan = good;
        match change {
            0 => loan.principal = 0,
            1 => loan.annual_rate_ppm = 500_001,
            2 => loan.months = 0,
            3 => loan.months = 601,
            4 => loan.installment = LoanInstallment::Contract { amount: 0 },
            5 => loan.upfront_fees = -1,
            6 => loan.principal = MAX_AMOUNT + 1,
            _ => loan.installment_fee = -1,
        }
        bad_terms.push(loan);
    }
    for loan in bad_terms {
        // Only the length is no amount.
        let code = if loan.months == good.months {
            "invalid_amount"
        } else {
            "invalid_command"
        };
        assert_eq!(schedule(&loan, &[]).unwrap_err().code(), code, "{loan:?}");
    }
    let day = due(&good, 3);
    for event in [
        LoanEvent::Prepayment {
            date: day,
            amount: 0,
            mode: PrepaymentMode::Shorten,
            fee: 0,
        },
        LoanEvent::Prepayment {
            date: day,
            amount: 1,
            mode: PrepaymentMode::Shorten,
            fee: -1,
        },
        LoanEvent::RateChange {
            date: day,
            annual_rate_ppm: 500_001,
            installment: LoanInstallment::Computed,
        },
        LoanEvent::RateChange {
            date: day,
            annual_rate_ppm: 30_000,
            installment: LoanInstallment::Contract { amount: -5 },
        },
    ] {
        let events = [LoanEventView { id: id(1), event }];
        assert!(matches!(
            schedule(&good, &events),
            Err(DomainError::InvalidAmount(_))
        ));
    }
}

#[test]
fn solve_rate_finds_the_rate_of_an_installment() {
    // Exact references, the IRR of the constant installments.
    assert_eq!(solve_rate(20_000_000, 94_842, 300).unwrap(), 30_000);
    assert_eq!(solve_rate(1_000_000, 20_038, 60).unwrap(), 75_001);
    assert_eq!(solve_rate(1_000_000, 20_000, 60).unwrap(), 74_201);
    assert_eq!(solve_rate(25_000_000, 150_000, 240).unwrap(), 38_862);
    assert_eq!(solve_rate(100_000, 100_001, 1).unwrap(), 120);
    assert_eq!(solve_rate(MAX_AMOUNT, 60_000_000, 600).unwrap(), 69_779);
    // Installments that add up to the principal: no interest.
    assert_eq!(solve_rate(1_200, 100, 12).unwrap(), 0);
}

#[test]
fn solve_rate_refuses_what_no_rate_explains() {
    for (principal, installment, months, code) in [
        (1_200, 99, 12, "invalid_command"),
        (0, 100, 12, "invalid_amount"),
        (1_200, 0, 12, "invalid_amount"),
        (1_200, 100, 0, "invalid_command"),
        (1_200, 100, 601, "invalid_command"),
        // Twice the principal in two months: far above 50%.
        (100_000, 100_000, 2, "invalid_command"),
    ] {
        let err = solve_rate(principal, installment, months).unwrap_err();
        assert_eq!(err.code(), code, "{err}");
    }
}

#[test]
fn tan_from_taeg_undoes_the_monthly_compounding() {
    // Exact references, 12 × ((1 + TAEG)^(1/12) − 1).
    for (taeg, tan) in [
        (0, 0),
        (1, 1),
        (30_416, 30_000),
        (77_633, 75_000),
        (100_000, 95_690),
        (632_000, 499_940),
    ] {
        assert_eq!(tan_from_taeg(taeg).unwrap(), tan, "{taeg}");
    }
    assert!(matches!(
        tan_from_taeg(632_100),
        Err(DomainError::InvalidCommand(_))
    ));
    assert!(tan_from_taeg(u32::MAX).is_err());
}

/// A seeded linear congruential generator: the generated cases are the
/// same at every run.
struct Lcg(u64);

impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        self.0 >> 11
    }

    fn between(&mut self, low: i64, high: i64) -> i64 {
        let span = u64::try_from(high - low + 1).unwrap();
        low + i64::try_from(self.next() % span).unwrap()
    }

    fn rate(&mut self) -> u32 {
        let ppm = match self.between(0, 4) {
            0 => 0,
            1 => 500_000,
            2 => self.between(5_000, 100_000),
            _ => self.between(1, 500_000),
        };
        u32::try_from(ppm).unwrap()
    }

    fn amount(&mut self, around: i64) -> i64 {
        match self.between(0, 9) {
            0 => MAX_AMOUNT,
            1 => 1,
            2..=4 => self.between(1, around / 10 + 1),
            _ => self.between(around / 2, around * 2).clamp(1, MAX_AMOUNT),
        }
    }
}

#[test]
fn generated_schedules_keep_their_invariants() {
    let mut rng = Lcg(20_261_109);
    for case in 0..400 {
        let principal = match case % 5 {
            0 => MAX_AMOUNT,
            1 => rng.between(1, 1_000),
            2 => rng.between(1, 1_000_000),
            3 => rng.between(1, 1_000_000_000),
            _ => rng.between(1_000_000_000, MAX_AMOUNT),
        };
        let annual_rate_ppm = rng.rate();
        let months = u32::try_from(match rng.between(0, 2) {
            0 => rng.between(1, 12),
            1 => 600,
            _ => rng.between(1, 600),
        })
        .unwrap();
        let year = i16::try_from(rng.between(2000, 2040)).unwrap();
        let month = i8::try_from(rng.between(1, 12)).unwrap();
        let day = i8::try_from(rng.between(1, 31)).unwrap();
        let first_due = Date::new(year, month, day).unwrap_or_else(|_| date(year, month, 28));
        let formula = installment(principal, annual_rate_ppm, months).unwrap();
        let installment = if rng.between(0, 2) == 0 {
            LoanInstallment::Contract {
                amount: (formula * rng.between(50, 150) / 100).clamp(1, MAX_AMOUNT),
            }
        } else {
            LoanInstallment::Computed
        };
        let fees = |rng: &mut Lcg, around: i64| match rng.between(0, 5) {
            0 => rng.amount(around),
            _ => 0,
        };
        let loan = LoanTerms {
            principal,
            annual_rate_ppm,
            months,
            first_due,
            installment,
            upfront_fees: fees(&mut rng, principal / 50 + 1),
            installment_fee: fees(&mut rng, 500),
        };

        let span = i64::from(months) * 31 + 100;
        let events: Vec<LoanEventView> = (0..rng.between(0, 8))
            .map(|_| {
                let date = plus_days(first_due, rng.between(-100, span));
                let id = Uuid::from_u128((u128::from(rng.next()) << 64) | u128::from(rng.next()));
                let event = if rng.between(0, 1) == 0 {
                    LoanEvent::Prepayment {
                        date,
                        amount: rng.amount(principal),
                        mode: if rng.between(0, 1) == 0 {
                            PrepaymentMode::Shorten
                        } else {
                            PrepaymentMode::Lower
                        },
                        fee: fees(&mut rng, 10_000),
                    }
                } else {
                    LoanEvent::RateChange {
                        date,
                        annual_rate_ppm: rng.rate(),
                        installment: if rng.between(0, 2) == 0 {
                            LoanInstallment::Contract {
                                amount: rng.amount(formula),
                            }
                        } else {
                            LoanInstallment::Computed
                        },
                    }
                };
                LoanEventView { id, event }
            })
            .collect();

        let s = schedule(&loan, &events)
            .unwrap_or_else(|e| panic!("case {case}: {e} for {loan:?} {events:?}"));
        assert_invariants(&loan, &events, &s);
        // The order the events come in does not matter, and the TAEG
        // is the terms' alone.
        let reversed: Vec<LoanEventView> = events.iter().rev().copied().collect();
        assert_eq!(schedule(&loan, &reversed).unwrap(), s, "case {case}");
        assert_eq!(
            schedule(&loan, &[]).unwrap().taeg_ppm,
            s.taeg_ppm,
            "case {case}"
        );
    }
}
