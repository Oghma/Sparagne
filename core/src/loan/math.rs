//! The arithmetic of a loan, integers only: amounts are minor units in `i64`,
//! intermediate values `i128`, powers taken on the discount factor
//! `1 / (1 + i)` in fixed point so they never overflow, and every operation
//! checked. Nothing here reads the database.
//!
//! The fixed point is [`SCALE`], 10^18. A discount factor and its powers lie
//! in `[0, 1]`, an annuity factor `v + … + v^n` in `[0, 600]`; a product
//! takes the larger factor's integer part and fraction apart, so nothing
//! above 10^36 is ever formed, and an amount (at most 100 M€, 10^10 cents)
//! times a factor stays below 10^32: far inside `i128`. Each product is
//! rounded half up: the annuity factor, taken by square-and-multiply in
//! about 20 products, comes out within a few parts in 10^17, so an
//! installment of up to 100 M€ over up to 600 months at up to 50% is within
//! 10^-8 of a cent of the exact `P·i / (1 − v^n)` before its rounding to the
//! cent (6.4·10^-9 at worst against exact rationals over 4,320 cases, none
//! rounded the other way).

use std::cmp::Ordering;

use jiff::civil::Date;
use uuid::Uuid;

use super::{
    LoanEvent, LoanEventView, LoanInstallment, LoanSchedule, LoanScheduleRow, LoanTerms,
    LoanWarning, MAX_RATE_PPM, PrepaymentMode, check,
};
use crate::{
    DomainError, Result,
    recurring::{Frequency, Schedule},
};

/// One in fixed point: discount factors and their powers are multiples of
/// 10^-18.
const SCALE: i128 = 1_000_000_000_000_000_000;
/// A yearly rate in millionths over twelve months: the monthly rate is
/// `annual_rate_ppm / MONTHLY_RATE_DENOMINATOR`.
const MONTHLY_RATE_DENOMINATOR: i128 = 12_000_000;
/// A rate in millionths.
const PPM: i128 = 1_000_000;

fn too_large() -> DomainError {
    DomainError::invalid_command("the loan's amounts are too large to work out")
}

/// `numerator / denominator` rounded half up (towards +∞ on a tie), for a
/// positive `denominator`.
fn div_round(numerator: i128, denominator: i128) -> Result<i128> {
    if denominator <= 0 {
        return Err(too_large());
    }
    numerator
        .checked_mul(2)
        .and_then(|n| n.checked_add(denominator))
        .zip(denominator.checked_mul(2))
        .and_then(|(n, d)| n.checked_div_euclid(d))
        .ok_or_else(too_large)
}

/// The product of two non-negative fixed-point numbers, rounded half up;
/// `b` is at most a few units, `a` may be large: its integer part multiplies
/// `b` exactly and only its fraction goes through the rounding, so `a × b`
/// is never formed.
fn mul_fixed(a: i128, b: i128) -> Result<i128> {
    let whole = (a / SCALE).checked_mul(b).ok_or_else(too_large)?;
    let fraction = (a % SCALE).checked_mul(b).ok_or_else(too_large)?;
    whole
        .checked_add(div_round(fraction, SCALE)?)
        .ok_or_else(too_large)
}

/// `base^exp` in fixed point by square-and-multiply: about `2·log2(exp)`
/// products, each rounded half up.
fn pow_fixed(base: i128, exp: u32) -> Result<i128> {
    let mut result = SCALE;
    let mut square = base;
    let mut exp = exp;
    while exp > 0 {
        if exp & 1 == 1 {
            result = mul_fixed(result, square)?;
        }
        exp >>= 1;
        if exp > 0 {
            square = mul_fixed(square, square)?;
        }
    }
    Ok(result)
}

fn to_i64(value: i128) -> Result<i64> {
    i64::try_from(value).map_err(|_| too_large())
}

fn add(a: i64, b: i64) -> Result<i64> {
    a.checked_add(b).ok_or_else(too_large)
}

fn sub(a: i64, b: i64) -> Result<i64> {
    a.checked_sub(b).ok_or_else(too_large)
}

/// The interest one month accrues on `residual` at the yearly
/// `annual_rate_ppm`: `residual × rate / 12`, rounded half up to the cent.
pub(crate) fn monthly_interest(residual: i64, annual_rate_ppm: u32) -> Result<i64> {
    let accrued = i128::from(residual)
        .checked_mul(i128::from(annual_rate_ppm))
        .ok_or_else(too_large)?;
    to_i64(div_round(accrued, MONTHLY_RATE_DENOMINATOR)?)
}

/// The French installment that repays `principal` in `months` at
/// `annual_rate_ppm`, rounded half up to the cent; `ceil(principal /
/// months)` at a zero rate.
pub(crate) fn installment(principal: i64, annual_rate_ppm: u32, months: u32) -> Result<i64> {
    check::above_zero(principal, "principal")?;
    check::rate(annual_rate_ppm)?;
    check::months(months)?;
    if annual_rate_ppm == 0 {
        // `principal > 0`, so this is `ceil(principal / months)`.
        return principal
            .checked_sub(1)
            .and_then(|less| less.checked_div(i64::from(months)))
            .and_then(|whole| whole.checked_add(1))
            .ok_or_else(too_large);
    }
    let (factor, _) = annuity(monthly_discount(annual_rate_ppm)?, months)?;
    let scaled = i128::from(principal)
        .checked_mul(SCALE)
        .ok_or_else(too_large)?;
    to_i64(div_round(scaled, factor)?)
}

/// `v = 1 / (1 + i) = 12 000 000 / (12 000 000 + ppm)`, in fixed point.
fn monthly_discount(annual_rate_ppm: u32) -> Result<i128> {
    div_round(
        SCALE
            .checked_mul(MONTHLY_RATE_DENOMINATOR)
            .ok_or_else(too_large)?,
        MONTHLY_RATE_DENOMINATOR
            .checked_add(i128::from(annual_rate_ppm))
            .ok_or_else(too_large)?,
    )
}

/// The annuity factor `a_n = v + v² + … + v^n` and `v^n`, in fixed point:
/// what one a month for `months` months is worth today, and what one in
/// `months` months is. `P·i / (1 − v^n)` is `P / a_n`, since `a_n = (1 −
/// v^n) / i`; the sum keeps every digit where `1 − v^n` would lose them to
/// cancellation at a small rate. Worked out by square-and-multiply on the
/// pair `(a_m, v^m)`, from the top bit of `months`: `a_2m = a_m + v^m ·
/// a_m`, `v^2m = v^m · v^m`, then for a set bit `a_(m+1) = v · (1 + a_m)`,
/// `v^(m+1) = v^m · v`.
fn annuity(discount: i128, months: u32) -> Result<(i128, i128)> {
    let mut factor: i128 = 0;
    let mut power = SCALE;
    for bit in (0..u32::BITS - months.leading_zeros()).rev() {
        factor = factor
            .checked_add(mul_fixed(factor, power)?)
            .ok_or_else(too_large)?;
        power = mul_fixed(power, power)?;
        if (months >> bit) & 1 == 1 {
            factor = mul_fixed(factor.checked_add(SCALE).ok_or_else(too_large)?, discount)?;
            power = mul_fixed(power, discount)?;
        }
    }
    Ok((factor, power))
}

/// The due dates of `months` installments from `first_due`, monthly on the
/// same day, the month's last day when it is shorter (as
/// `recurring::Schedule` with `Monthly { day }`).
pub(crate) fn due_dates(first_due: Date, months: u32) -> Vec<Date> {
    let Ok(day) = u8::try_from(first_due.day()) else {
        return Vec::new();
    };
    let monthly = Schedule {
        frequency: Frequency::Monthly { day },
        interval: 1,
        start_date: first_due,
        end_date: None,
    };
    monthly
        .occurrences()
        .take(usize::try_from(months).unwrap_or(usize::MAX))
        .collect()
}

/// Where the schedule stands between two installments.
#[derive(Clone, Copy)]
struct Plan {
    residual: i64,
    annual_rate_ppm: u32,
    installment: i64,
    /// `installment` is a contract amount below the formula: the last
    /// installment carries what it leaves.
    balloon: bool,
    /// The number of the plan's last installment, which pays what is left:
    /// the loan's last one, or where the installment last worked out again
    /// put it.
    end: u32,
}

/// What one installment pays.
struct Payment {
    payment: i64,
    interest: i64,
    capital: i64,
    /// The installment does not cover the interest: only the interest is
    /// paid, the debt stays.
    below_interest: bool,
}

impl Plan {
    /// Installment `number`: the plan's last one, or one the installment
    /// would overpay, pays the whole residual with its interest; one that
    /// does not cover the interest pays the interest alone.
    fn pay(&self, number: u32) -> Result<Payment> {
        let interest = monthly_interest(self.residual, self.annual_rate_ppm)?;
        let owed = add(self.residual, interest)?;
        Ok(if number >= self.end || self.installment >= owed {
            Payment {
                payment: owed,
                interest,
                capital: self.residual,
                below_interest: false,
            }
        } else if self.installment <= interest {
            Payment {
                payment: interest,
                interest,
                capital: 0,
                below_interest: true,
            }
        } else {
            Payment {
                payment: self.installment,
                interest,
                capital: sub(self.installment, interest)?,
                below_interest: false,
            }
        })
    }

    /// How many installments the plan has left after installment `paid`:
    /// the ones its installment and rate take to repay the residual, up to
    /// its last one.
    fn installments_left(&self, paid: u32) -> Result<u32> {
        let mut plan = *self;
        for number in paid.saturating_add(1)..=self.end {
            let payment = plan.pay(number)?;
            if payment.below_interest {
                break;
            }
            plan.residual = sub(plan.residual, payment.capital)?;
            if plan.residual == 0 {
                return Ok(number - paid);
            }
        }
        Ok(self.end.saturating_sub(paid))
    }
}

/// An event with the window it applies in: `0` before the first
/// installment, `k` right after installment `k`.
struct Ordered<'a> {
    window: usize,
    id: Uuid,
    event: &'a LoanEvent,
}

/// Prepayments come before rate changes in the same window.
const fn rank(event: &LoanEvent) -> u8 {
    match event {
        LoanEvent::Prepayment { .. } => 0,
        LoanEvent::RateChange { .. } => 1,
    }
}

/// The schedule without its totals.
#[derive(Default)]
struct Run {
    rows: Vec<LoanScheduleRow>,
    event_ids_before_first: Vec<Uuid>,
    total_prepaid: i64,
    total_penalties: i64,
    warnings: Vec<LoanWarning>,
}

impl Run {
    /// Applies the events of one window, in order, after installment `paid`
    /// (`0` before the first), then works the installment out again once if
    /// one of them asks for it, over the installments the plan had left: a
    /// rate change keeps their number, a lower installment keeps the end.
    /// Returns the ids applied; the events that find no debt left warn that
    /// they come after the end.
    fn apply(&mut self, plan: &mut Plan, window: &[Ordered<'_>], paid: u32) -> Result<Vec<Uuid>> {
        let before = *plan;
        let mut asked: Option<LoanInstallment> = None;
        let mut applied = Vec::new();
        for ordered in window {
            if plan.residual == 0 {
                self.warnings.push(LoanWarning::EventAfterEnd {
                    event_id: ordered.id,
                });
                continue;
            }
            match *ordered.event {
                LoanEvent::Prepayment {
                    amount, mode, fee, ..
                } => {
                    let repaid = amount.min(plan.residual);
                    if amount > plan.residual {
                        self.warnings.push(LoanWarning::PrepaymentClipped {
                            event_id: ordered.id,
                        });
                    }
                    plan.residual = sub(plan.residual, repaid)?;
                    self.total_prepaid = add(self.total_prepaid, repaid)?;
                    self.total_penalties = add(self.total_penalties, fee)?;
                    if mode == PrepaymentMode::Lower {
                        asked = Some(LoanInstallment::Computed);
                    }
                }
                LoanEvent::RateChange {
                    annual_rate_ppm,
                    installment,
                    ..
                } => {
                    plan.annual_rate_ppm = annual_rate_ppm;
                    asked = Some(installment);
                }
            }
            applied.push(ordered.id);
        }
        if let Some(asked) = asked
            && plan.residual > 0
        {
            let remaining = before.installments_left(paid)?;
            let formula = installment(plan.residual, plan.annual_rate_ppm, remaining)?;
            (plan.installment, plan.balloon) = match asked {
                LoanInstallment::Computed => (formula, false),
                LoanInstallment::Contract { amount } => (amount, amount < formula),
            };
            plan.end = paid.checked_add(remaining).ok_or_else(too_large)?;
        }
        Ok(applied)
    }

    /// The schedule of `terms` over `dates`, one installment each, with
    /// `events` applied.
    fn generate(terms: &LoanTerms, dates: &[Date], events: &[LoanEventView]) -> Result<Self> {
        let months = u32::try_from(dates.len()).map_err(|_| too_large())?;
        let mut ordered: Vec<Ordered<'_>> = events
            .iter()
            .map(|view| Ordered {
                window: dates.partition_point(|due| *due <= view.event.date()),
                id: view.id,
                event: &view.event,
            })
            .collect();
        ordered.sort_by_key(|o| (o.window, rank(o.event), o.id));
        let windows = |window: usize| {
            let start = ordered.partition_point(|o| o.window < window);
            let end = ordered.partition_point(|o| o.window <= window);
            &ordered[start..end]
        };

        let formula = installment(terms.principal, terms.annual_rate_ppm, months)?;
        let (first, balloon) = match terms.installment {
            LoanInstallment::Computed => (formula, false),
            LoanInstallment::Contract { amount } => (amount, amount < formula),
        };
        let mut plan = Plan {
            residual: terms.principal,
            annual_rate_ppm: terms.annual_rate_ppm,
            installment: first,
            balloon,
            end: months,
        };
        let mut run = Self::default();
        run.event_ids_before_first = run.apply(&mut plan, windows(0), 0)?;

        let mut below = false;
        let mut last_window = 0;
        for (number, due_date) in (1..=months).zip(dates.iter().copied()) {
            if plan.residual == 0 {
                break;
            }
            let paid = plan.pay(number)?;
            if paid.below_interest && !below {
                run.warnings
                    .push(LoanWarning::InstallmentBelowInterest { number });
            }
            below = paid.below_interest;
            if number >= plan.end && plan.balloon && paid.payment > plan.installment {
                run.warnings.push(LoanWarning::Balloon {
                    amount: sub(paid.payment, plan.installment)?,
                });
            }
            let annual_rate_ppm = plan.annual_rate_ppm;
            plan.residual = sub(plan.residual, paid.capital)?;
            last_window = usize::try_from(number).map_err(|_| too_large())?;
            let event_ids = run.apply(&mut plan, windows(last_window), number)?;
            run.rows.push(LoanScheduleRow {
                number,
                due_date,
                payment: paid.payment,
                interest: paid.interest,
                capital: paid.capital,
                fee: terms.installment_fee,
                residual: plan.residual,
                annual_rate_ppm,
                event_ids,
            });
        }
        let after = ordered.partition_point(|o| o.window <= last_window);
        run.warnings.extend(
            ordered[after..]
                .iter()
                .map(|o| LoanWarning::EventAfterEnd { event_id: o.id }),
        );
        Ok(run)
    }
}

/// The whole schedule of `terms` with `events` applied: for each due date,
/// the installment is paid, then the events dated in `[due, next due)` apply
/// (repayments before rate changes, then by id), then the installment is
/// worked out again once if one of them asks for it. Stops at a zero
/// residual or after `terms.months` rows; never fails on what the events
/// do, it warns. Refuses only terms or events out of their bounds; amounts
/// up to 100 M€ never overflow. A loan whose due dates would run past the
/// calendar's last year ends on the last date it has.
pub(crate) fn schedule(terms: &LoanTerms, events: &[LoanEventView]) -> Result<LoanSchedule> {
    check::terms(terms)?;
    for view in events {
        check::event(&view.event)?;
    }
    let dates = due_dates(terms.first_due, terms.months);
    let run = Run::generate(terms, &dates, events)?;
    let taeg_ppm = if events.is_empty() {
        taeg(terms, &run)
    } else {
        taeg(terms, &Run::generate(terms, &dates, &[])?)
    };

    let mut payments: i64 = 0;
    let mut total_interest: i64 = 0;
    for row in &run.rows {
        payments = add(payments, row.payment)?;
        total_interest = add(total_interest, row.interest)?;
    }
    let total_fees = i64::try_from(run.rows.len())
        .ok()
        .and_then(|rows| terms.installment_fee.checked_mul(rows))
        .ok_or_else(too_large)?;
    let total_cost = [
        terms.upfront_fees,
        total_fees,
        run.total_prepaid,
        run.total_penalties,
    ]
    .into_iter()
    .try_fold(payments, add)
    .and_then(|paid| sub(paid, terms.principal))?;

    Ok(LoanSchedule {
        rows: run.rows,
        event_ids_before_first: run.event_ids_before_first,
        total_interest,
        total_fees,
        total_prepaid: run.total_prepaid,
        total_penalties: run.total_penalties,
        total_cost,
        taeg_ppm,
        warnings: run.warnings,
    })
}

/// The TAEG of the terms alone, `run` being their schedule without events:
/// the monthly `j` at which the installments with their fee, one a month
/// from a month after the signing, are worth the principal less the upfront
/// fees, as `(1 + j)^12 − 1`. `None` when the installment never covers the
/// interest (the terms never amortize), when no such `j` exists (fees that
/// take the whole principal), or when the TAEG does not fit a `u32`.
fn taeg(terms: &LoanTerms, run: &Run) -> Option<u32> {
    if run
        .warnings
        .iter()
        .any(|w| matches!(w, LoanWarning::InstallmentBelowInterest { .. }))
    {
        return None;
    }
    let received = terms.principal.checked_sub(terms.upfront_fees)?;
    let flows = run
        .rows
        .iter()
        .map(|row| row.payment.checked_add(terms.installment_fee))
        .collect::<Option<Vec<i64>>>()?;
    let discount = discount_solving(&flows, received).ok()?;
    let yearly = pow_fixed(discount, 12).ok().filter(|w| *w > 0)?;
    let ppm = SCALE
        .checked_sub(yearly)
        .and_then(|gap| gap.checked_mul(PPM))
        .and_then(|n| div_round(n, yearly).ok())?;
    u32::try_from(ppm).ok()
}

/// `Σ flows[k] · w^(k+1)`, `w` in fixed point, the result in minor units
/// times [`SCALE`]. A run of equal flows is one annuity, deferred by the
/// flows before it: a schedule's flows, all equal but the last, take two.
fn present_value(flows: &[i64], discount: i128) -> Result<i128> {
    let mut deferral = SCALE;
    let mut total: i128 = 0;
    for run in flows.chunk_by(|a, b| a == b) {
        let Some(&flow) = run.first() else {
            continue;
        };
        let length = u32::try_from(run.len()).map_err(|_| too_large())?;
        let (factor, power) = annuity(discount, length)?;
        total = i128::from(flow)
            .checked_mul(mul_fixed(factor, deferral)?)
            .and_then(|value| total.checked_add(value))
            .ok_or_else(too_large)?;
        deferral = mul_fixed(deferral, power)?;
    }
    Ok(total)
}

/// The discount factor `w = 1 / (1 + j)`, in fixed point, at which `flows`,
/// one a month from a month on, are worth `amount`: bisection on `w` in
/// `[0, 1]`, where the present value grows with `w` (a bisection on `j`
/// would need an upper bound). Refused when the flows do not add up to
/// `amount` or `amount` is not positive.
fn discount_solving(flows: &[i64], amount: i64) -> Result<i128> {
    if amount <= 0 {
        return Err(DomainError::invalid_command(
            "the amount must be greater than zero",
        ));
    }
    let goal = i128::from(amount)
        .checked_mul(SCALE)
        .ok_or_else(too_large)?;
    let undiscounted = present_value(flows, SCALE)?;
    if undiscounted < goal {
        return Err(DomainError::invalid_command(
            "the payments do not repay the amount",
        ));
    }
    if undiscounted == goal {
        return Ok(SCALE);
    }
    // present_value(low) <= goal < present_value(high)
    let (mut low, mut high) = (0, SCALE);
    while high - low > 1 {
        let middle = low + (high - low) / 2;
        if present_value(flows, middle)? <= goal {
            low = middle;
        } else {
            high = middle;
        }
    }
    Ok(low)
}

/// The yearly rate in millionths, `12 × j`, of the discount factor `w =
/// 1 / (1 + j)`: `12 000 000 × (1 − w) / w`, refused above 50%.
fn yearly_rate(discount: i128) -> Result<u32> {
    let above = || DomainError::invalid_command("the yearly rate would be above 50%");
    if discount <= 0 {
        return Err(above());
    }
    let ppm = SCALE
        .checked_sub(discount)
        .and_then(|gap| gap.checked_mul(MONTHLY_RATE_DENOMINATOR))
        .ok_or_else(too_large)
        .and_then(|n| div_round(n, discount))?;
    u32::try_from(ppm)
        .ok()
        .filter(|ppm| *ppm <= MAX_RATE_PPM)
        .ok_or_else(above)
}

/// The yearly TAN, in millionths, at which `installment` repays `principal`
/// in `months`: bisection on the monthly rate. Refused when `installment ×
/// months < principal`, and when the rate would be above `MAX_RATE_PPM`.
pub(crate) fn solve_rate(principal: i64, installment: i64, months: u32) -> Result<u32> {
    check::above_zero(principal, "principal")?;
    check::above_zero(installment, "installment")?;
    check::months(months)?;
    let paid = i128::from(installment)
        .checked_mul(i128::from(months))
        .ok_or_else(too_large)?;
    match paid.cmp(&i128::from(principal)) {
        Ordering::Less => Err(DomainError::invalid_command(
            "the installments add up to less than the amount borrowed",
        )),
        Ordering::Equal => Ok(0),
        Ordering::Greater => {
            // installment × a_n(w) = principal: bisection on w in [0, 1]
            // for the annuity factor principal / installment, which grows
            // with w.
            let goal = div_round(
                i128::from(principal)
                    .checked_mul(SCALE)
                    .ok_or_else(too_large)?,
                i128::from(installment),
            )?;
            // annuity(low).0 <= goal < annuity(high).0
            let (mut low, mut high) = (0, SCALE);
            while high - low > 1 {
                let middle = low + (high - low) / 2;
                if annuity(middle, months)?.0 <= goal {
                    low = middle;
                } else {
                    high = middle;
                }
            }
            yearly_rate(low)
        }
    }
}

/// The TAN of a loan whose TAEG is `taeg_ppm` and that has no fees:
/// `12 × ((1 + TAEG)^(1/12) − 1)`. Refused when it would be above
/// `MAX_RATE_PPM` (a TAEG above about 63.2%).
pub(crate) fn tan_from_taeg(taeg_ppm: u32) -> Result<u32> {
    // w^12 = 1 / (1 + TAEG), w = 1 / (1 + j): bisection on w in [0, 1],
    // where w^12 grows with w.
    let goal = div_round(
        SCALE.checked_mul(PPM).ok_or_else(too_large)?,
        PPM.checked_add(i128::from(taeg_ppm))
            .ok_or_else(too_large)?,
    )?;
    if goal == SCALE {
        return Ok(0);
    }
    // pow_fixed(low, 12) <= goal < pow_fixed(high, 12)
    let (mut low, mut high) = (0, SCALE);
    while high - low > 1 {
        let middle = low + (high - low) / 2;
        if pow_fixed(middle, 12)? <= goal {
            low = middle;
        } else {
            high = middle;
        }
    }
    yearly_rate(low)
}

#[cfg(test)]
mod tests;
