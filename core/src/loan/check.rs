//! What a loan's terms and events must be on their own, wherever they are
//! checked: the commands and the preview (`engine::loan`) and the schedule's
//! arithmetic ([`super::math`]). What needs the calendar or the first
//! month's interest is the engine's.

use super::{LoanEvent, LoanInstallment, LoanTerms, MAX_LOAN_AMOUNT, MAX_MONTHS, MAX_RATE_PPM};
use crate::{DomainError, Result};

/// The terms' values: a principal, a rate and a length in range, fees never
/// negative, a contract installment above zero, every amount at most
/// [`MAX_LOAN_AMOUNT`].
pub(crate) fn terms(terms: &LoanTerms) -> Result<()> {
    amount(terms.principal, "principal")?;
    rate(terms.annual_rate_ppm)?;
    months(terms.months)?;
    fee(terms.upfront_fees, "upfront fees")?;
    fee(terms.installment_fee, "installment fee")?;
    installment(terms.installment)
}

/// An event's own values: an amount above zero, a penalty never negative,
/// both at most [`MAX_LOAN_AMOUNT`], a rate in range.
pub(crate) fn event(event: &LoanEvent) -> Result<()> {
    match *event {
        LoanEvent::RateChange {
            annual_rate_ppm,
            installment: new_installment,
            ..
        } => {
            rate(annual_rate_ppm)?;
            installment(new_installment)
        }
        LoanEvent::Prepayment {
            amount: repaid,
            fee: penalty,
            ..
        } => {
            amount(repaid, "amount")?;
            fee(penalty, "penalty")
        }
    }
}

/// `annual_rate_ppm <= MAX_RATE_PPM`.
pub(crate) fn rate(annual_rate_ppm: u32) -> Result<()> {
    if annual_rate_ppm > MAX_RATE_PPM {
        return Err(DomainError::InvalidAmount(format!(
            "annual rate must be at most {MAX_RATE_PPM} ppm"
        )));
    }
    Ok(())
}

/// `1 <= months <= MAX_MONTHS`.
pub(crate) fn months(months: u32) -> Result<()> {
    if !(1..=MAX_MONTHS).contains(&months) {
        return Err(DomainError::invalid_command(format!(
            "months must be 1..={MAX_MONTHS}"
        )));
    }
    Ok(())
}

/// `0 < amount`, with no ceiling: what the calculators ask of an amount that
/// is no loan's yet.
pub(crate) fn above_zero(amount: i64, label: &str) -> Result<()> {
    if amount <= 0 {
        return Err(DomainError::InvalidAmount(format!("{label} must be > 0")));
    }
    Ok(())
}

/// `0 < amount <= MAX_LOAN_AMOUNT`.
fn amount(amount: i64, label: &str) -> Result<()> {
    above_zero(amount, label)?;
    ceiling(amount, label)
}

/// `0 <= fee <= MAX_LOAN_AMOUNT`.
fn fee(fee: i64, label: &str) -> Result<()> {
    if fee < 0 {
        return Err(DomainError::InvalidAmount(format!("{label} must be >= 0")));
    }
    ceiling(fee, label)
}

fn ceiling(amount: i64, label: &str) -> Result<()> {
    if amount > MAX_LOAN_AMOUNT {
        return Err(DomainError::InvalidAmount(format!(
            "{label} must be at most {MAX_LOAN_AMOUNT}"
        )));
    }
    Ok(())
}

fn installment(installment: LoanInstallment) -> Result<()> {
    match installment {
        LoanInstallment::Computed => Ok(()),
        LoanInstallment::Contract { amount: agreed } => amount(agreed, "amount"),
    }
}
